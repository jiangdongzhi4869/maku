// Maku native renderer (ZeroFG frame interpolation + independent subtitle layer).
//
// Pipeline (all on one dedicated render thread):
//
//   libmpv (gpu-context=android)  --->  ImageReader Surface  --->  AHardwareBuffer
//        |                                                              |
//        |  (readable SurfaceView surface)                              v
//        |                                                   import as VkImage + copy
//        |                                                              |
//        |                                                              v
//        |                                            prev / cur  (RGBA8, sampled)
//        |                                                              |
//        |                                    ZeroFG::Interpolate(prev, cur, 0.5)
//        |                                                              |
//        |                                                              v
//        |                                                         generated (A2B10G10R10)
//        |                                                              |
//        v                                                              v
//   Vulkan swapchain on the SurfaceView  <---  fullscreen sampling pass  <---
//
// Interpolation off: every real frame is sampled straight to the swapchain.
// Either way every presented image and every acquired real frame is counted,
// so the FPS shown in the UI is a measurement, not an estimate.

#include <jni.h>
#include <android/log.h>
#include <android/native_window.h>
#include <android/native_window_jni.h>
#include <android/hardware_buffer.h>
#include <android/hardware_buffer_jni.h>
#include <vulkan/vulkan.h>
#include <vulkan/vulkan_android.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstring>
#include <string>
#include <deque>
#include <dlfcn.h>
#include <memory>
#include <mutex>
#include <thread>
#include <utility>
#include <vector>

#include "present_shaders_spv.h"
#include "subtitle_shaders_spv.h"
#include "subtitle_layer.h"
#include "zerofg/zerofg.h"
#include "native_log.h"

#define LOG_TAG "MakuRenderer"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define LOGW(...) maku_log::write(ANDROID_LOG_WARN, LOG_TAG, __VA_ARGS__)
#define LOGE(...) maku_log::write(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

namespace {

constexpr VkFormat kInputFormat = VK_FORMAT_R8G8B8A8_UNORM;
constexpr VkFormat kOutputFormat = VK_FORMAT_A2B10G10R10_UNORM_PACK32;
constexpr VkImageUsageFlags kInputUsage =
    VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT;
constexpr VkImageUsageFlags kOutputUsage =
    VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_STORAGE_BIT |
    VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
constexpr VkImageUsageFlags kExternalUsage =
    VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_SAMPLED_BIT;

constexpr int kInputSlots = 4;           // rotating real-frame images
constexpr int kGenDescSetFull = kInputSlots;      // descriptor set binding full-size generated frame
constexpr int kGenDescSetHalf = kInputSlots + 1;  // descriptor set binding half-size generated frame
constexpr int kSubDesc = kGenDescSetHalf + 1;     // descriptor set binding independent subtitle RGBA
constexpr int kAhbDesc = kSubDesc + 1;            // descriptor set dynamically bound to the sampled AHB
constexpr int kDescSetCount = kAhbDesc + 1;

// Android's libvulkan stub only exports Vulkan 1.0 entry points; everything
// newer (or extension) has to be resolved through the loader at runtime.
static PFN_vkGetPhysicalDeviceFeatures2 pGetPhysicalDeviceFeatures2 = nullptr;
static PFN_vkCmdBeginRendering pCmdBeginRendering = nullptr;
static PFN_vkCmdEndRendering pCmdEndRendering = nullptr;
static PFN_vkGetAndroidHardwareBufferPropertiesANDROID pGetAndroidHardwareBufferProperties = nullptr;

struct Frame {
  int slot = -1;
  int64_t tsNs = 0;
  int64_t arriveNs = 0;  // steady clock: mpv delivered the AHB to onFrame()
  int64_t uploadNs = 0;  // steady clock: synchronous AHB->VkImage upload finished, frame queued
  bool workUploaded = false;  // half-size interpolation input was also uploaded for this frame
  bool zeroCopy = false;      // half mode: real frame is presented straight from the imported AHB
  bool fullCopied = false;    // full-size inputs_[slot] holds a copy of this frame (full-size mode)
  VkImage extImage = VK_NULL_HANDLE;    // imported AHB image used directly by true zero-copy frames
  VkImageView extView = VK_NULL_HANDLE; // sampled view of extImage
  jobject jImage = nullptr;   // global ref to android.media.Image; closed by the render thread
  double mediaTimeSec = -1.0; // media time reported by mpv for this frame (for subtitle layer)
};

static inline int64_t steadyNowNs() {
  return std::chrono::duration_cast<std::chrono::nanoseconds>(
             std::chrono::steady_clock::now().time_since_epoch())
      .count();
}

struct ImageBundle {
  VkImage image = VK_NULL_HANDLE;
  VkDeviceMemory mem = VK_NULL_HANDLE;
  VkImageView view = VK_NULL_HANDLE;
  VkFormat format = VK_FORMAT_UNDEFINED;
  uint32_t width = 0;
  uint32_t height = 0;
  VkImageUsageFlags usage = 0;
};

static uint32_t findMemoryType(VkPhysicalDevice pd, uint32_t typeBits,
                               VkMemoryPropertyFlags want) {
  VkPhysicalDeviceMemoryProperties mp;
  vkGetPhysicalDeviceMemoryProperties(pd, &mp);
  for (uint32_t i = 0; i < mp.memoryTypeCount; ++i) {
    if ((typeBits & (1u << i)) && (mp.memoryTypes[i].propertyFlags & want) == want) {
      return i;
    }
  }
  return UINT32_MAX;
}

static void cmdImageBarrier(VkCommandBuffer cb, VkImage image, VkImageLayout oldLayout,
                            VkImageLayout newLayout, VkAccessFlags srcAccess,
                            VkAccessFlags dstAccess, VkPipelineStageFlags srcStage,
                            VkPipelineStageFlags dstStage) {
  VkImageMemoryBarrier b{VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER};
  b.oldLayout = oldLayout;
  b.newLayout = newLayout;
  b.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
  b.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
  b.image = image;
  b.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1};
  b.srcAccessMask = srcAccess;
  b.dstAccessMask = dstAccess;
  vkCmdPipelineBarrier(cb, srcStage, dstStage, 0, 0, nullptr, 0, nullptr, 1, &b);
}

class VulkanRenderer {
 public:
  VulkanRenderer() = default;
  ~VulkanRenderer() { destroy(); }

  bool init(ANativeWindow* window, int width, int height);
  void setJavaCallbacks(JavaVM* vm, jmethodID imageCloseMid) {
    javaVm_ = vm;
    imageCloseMid_ = imageCloseMid;
  }
  bool onFrame(AHardwareBuffer* buffer, int64_t tsNs, jobject imageGlobalRef, JNIEnv* env);
  bool setInterpolation(bool enabled);
  bool setInterpolationSize(bool fullSize);
  bool setSubtitleSource(const char* videoPath, const char* externalPath,
                         const char* trackTitle, const char* trackLang,
                         const char* codec, int assIndex, const char* fontsDir);
  void setMediaTime(double seconds) {
    mediaTimeSec_.store(seconds, std::memory_order_relaxed);
  }
  void getStats(float out[4]) const;
  void destroy();

 private:
  // ---- setup ----
  bool createInstance();
  bool createSurface(ANativeWindow* window);
  bool pickPhysicalDevice();
  bool createDevice();
  bool createCommandResources();
  bool createSwapchainResources();
  bool createPipeline();
  bool createFrameImages();
  bool createPresentResources();
  bool initZeroFG();
  bool recreateSwapchain();

  // ---- per frame ----
  bool uploadFrame(AHardwareBuffer* buffer, int slot, bool* workUploaded);
  bool prepareAhbFrame(const Frame& f, int slot, bool needWork);
  bool ensureZeroFgMode(bool fullMode);
  bool generateMidpoint(int prevSlot, int curSlot, bool fullMode);
  bool updateSubtitle(double mediaTimeSec);
  bool presentImage(int descSetIndex, VkImage sourceImage, VkImageLayout sourceLayout,
                    VkImageView overrideView = VK_NULL_HANDLE);
  bool submitAndWait(VkCommandBuffer cb, VkFence fence);
  void processFrame(const Frame& f);
  void closeFrameImage(const Frame& f);
  void threadMain();
  void resetChain();
  void sleepInterruptible(double ns);
  void maybeUpdateStats();
  // Latency instrumentation (1.0.8): steady_clock timestamps from mpv frame
  // delivery to vkQueuePresentKHR return, printed every 120 emitted frames.
  struct LatStat {
    double sumMs = 0.0;
    double maxMs = 0.0;
    uint64_t n = 0;
    void add(double ms) {
      sumMs += ms;
      if (ms > maxMs) maxMs = ms;
      ++n;
    }
    double avg() const { return n ? sumMs / (double)n : 0.0; }
    void reset() {
      sumMs = 0.0;
      maxMs = 0.0;
      n = 0;
    }
  };
  void noteLatencyFrame(bool interp);
  void flushLatency(bool interp);
  LatStat latUpload_, latQueue_, latGen_, latPresGen_, latPresReal_, latSleep_, latLatGen_,
      latLatReal_;
  uint64_t latRealN_ = 0;  // emitted real frames in current window
  bool latModeSet_ = false;
  bool latMode_ = false;

  // ---- teardown ----
  void destroySwapchainResources();
  void destroyFrameImages();

  // ---- Vulkan objects ----
  VkInstance instance_ = VK_NULL_HANDLE;
  VkSurfaceKHR surface_ = VK_NULL_HANDLE;
  VkPhysicalDevice physical_ = VK_NULL_HANDLE;
  VkDevice device_ = VK_NULL_HANDLE;
  VkQueue queue_ = VK_NULL_HANDLE;
  uint32_t queueFamily_ = 0;
  ANativeWindow* window_ = nullptr;
  bool shaderFloat16Enabled_ = false;

  VkSwapchainKHR swapchain_ = VK_NULL_HANDLE;
  VkFormat swapFormat_ = VK_FORMAT_UNDEFINED;
  VkExtent2D swapExtent_{0, 0};
  std::vector<VkImage> swapImages_;
  std::vector<VkImageView> swapViews_;

  VkCommandPool cmdPool_ = VK_NULL_HANDLE;
  VkCommandBuffer cmd_ = VK_NULL_HANDLE;        // render thread: generate/present
  VkCommandBuffer cmdUpload_ = VK_NULL_HANDLE;  // producer thread: AHB -> input slot
  VkFence fence_ = VK_NULL_HANDLE;
  VkFence fenceUpload_ = VK_NULL_HANDLE;
  VkCommandBuffer cmdWork_ = VK_NULL_HANDLE;  // render-thread AHB -> half work downsample
  VkFence fenceWork_ = VK_NULL_HANDLE;
  // 1.0.12: every host-side driver call (recording, descriptor updates,
  // resource create/destroy, submit, acquire/present) runs under this one
  // recursive mutex, so the producer thread's AHB import/upload can never be
  // inside the Adreno driver at the same time as the render thread's
  // ZeroFG record (vkCmdDispatch) or present. The fence waits stay outside the
  // mutex, so GPU work still overlaps the other thread's recording.
  std::recursive_mutex submitMu_;
  VkSemaphore semAvailable_ = VK_NULL_HANDLE;
  std::vector<VkSemaphore> semFinished_;

  VkShaderModule vertModule_ = VK_NULL_HANDLE;
  VkShaderModule fragModule_ = VK_NULL_HANDLE;
  VkShaderModule subVertModule_ = VK_NULL_HANDLE;
  VkShaderModule subFragModule_ = VK_NULL_HANDLE;
  VkDescriptorSetLayout descLayout_ = VK_NULL_HANDLE;
  VkPipelineLayout pipelineLayout_ = VK_NULL_HANDLE;
  VkPipeline pipeline_ = VK_NULL_HANDLE;
  VkPipeline subPipeline_ = VK_NULL_HANDLE;
  VkDescriptorPool descPool_ = VK_NULL_HANDLE;
  VkDescriptorSet descSets_[kDescSetCount] = {};
  VkSampler sampler_ = VK_NULL_HANDLE;

  // Independent subtitle layer: RGBA texture + host-visible staging buffer.
  // Rendered by libass at the source-frame clock and composited over both real
  // and ZeroFG-generated frames, so subtitle glyphs never enter interpolation.
  ImageBundle subImage_;
  VkImageLayout subImageLayout_ = VK_IMAGE_LAYOUT_UNDEFINED;
  VkBuffer subStaging_ = VK_NULL_HANDLE;
  VkDeviceMemory subStagingMem_ = VK_NULL_HANDLE;
  void* subStagingMapped_ = nullptr;
  std::unique_ptr<SubtitleRenderer> subtitle_;
  std::vector<uint8_t> subtitleBuffer_;
  bool subtitleLayerActive_ = false;
  bool subtitleUploaded_ = false;
  std::atomic<double> mediaTimeSec_{-1.0};

  ImageBundle inputs_[kInputSlots];
  VkImageLayout inputLayouts_[kInputSlots] = {};
  ImageBundle workInputs_[kInputSlots];
  VkImageLayout workLayouts_[kInputSlots] = {};
  std::atomic<bool> slotBusy_[kInputSlots];
  ImageBundle genFull_;
  ImageBundle genHalf_;
  bool linearFilter_ = false;

  std::unique_ptr<zerofg::Interpolator> zeroFg_;
  std::atomic<bool> zfgReady_{false};
  std::atomic<bool> fullSize_{false};  // false = default half-size interpolation work canvas
  bool zfgFull_ = false;               // render-thread-only: current ZeroFG Resize size mode
  uint32_t zfgCtx_ = 0;
  uint64_t seqCounter_ = 1;

  uint32_t inputW_ = 0;
  uint32_t inputH_ = 0;
  uint32_t workW_ = 0;
  uint32_t workH_ = 0;

  // ---- render thread ----
  std::thread thread_;
  std::atomic<bool> stop_{false};

  // ---- frame queue (JNI thread -> render thread) ----
  std::mutex mu_;
  std::condition_variable cv_;
  std::deque<Frame> pending_;

  // ---- stats (accessed atomically) ----
  std::atomic<uint64_t> arrivals_{0};
  std::atomic<uint64_t> presents_{0};
  std::atomic<float> srcFps_{0.f};
  std::atomic<float> outFps_{0.f};
  // Live arrive->present(ret) latency of real frames (EMA, ms) for the UI badge.
  std::atomic<float> liveLatMs_{0.f};
  std::atomic<bool> interpEnabled_{false};
  std::atomic<bool> producerDropped_{false};

  // 1.0.12: cache of imported AHardwareBuffer images (keyed by
  // AHardwareBuffer_getId when the platform provides it) so steady-state
  // uploads no longer create/destroy a VkImage + VkDeviceMemory per frame.
  // Only touched on the producer thread under submitMu_.
  struct ImportedAhb {
    uint64_t id = 0;
    VkImage image = VK_NULL_HANDLE;
    VkImageView view = VK_NULL_HANDLE;
    VkDeviceMemory mem = VK_NULL_HANDLE;
    VkFormat format = VK_FORMAT_UNDEFINED;
    uint32_t width = 0;
    uint32_t height = 0;
    uint64_t lastUse = 0;
  };
  static constexpr int kImportCacheSize = 8;
  ImportedAhb importCache_[kImportCacheSize];
  uint64_t importTick_ = 0;
  void destroyImportCache();

  // ---- zero-copy AHB support ----
  JavaVM* javaVm_ = nullptr;
  jmethodID imageCloseMid_ = nullptr;
  JNIEnv* renderEnv_ = nullptr;
  bool loggedZeroCopy_ = false;
  struct AhbImport {
    VkImage image = VK_NULL_HANDLE;
    VkImageView view = VK_NULL_HANDLE;
    VkDeviceMemory mem = VK_NULL_HANDLE;
    VkFormat format = VK_FORMAT_UNDEFINED;
    bool cached = false;
    int cacheIdx = -1;
  };
  bool importAhb(AHardwareBuffer* buffer, const AHardwareBuffer_Desc& desc, AhbImport* out);
  void destroyAhbImport(const AhbImport& imp);
  static uint64_t ahbBufferId(AHardwareBuffer* buffer);
  void closeAhbImage(JNIEnv* env, jobject globalRef);

  // ---- render-thread-only state ----
  std::chrono::steady_clock::time_point statsWindowStart_;
  int prevSlot_ = -1;
  uint64_t prevSeq_ = 0;
  bool prevWorkReady_ = false;
  bool prevFullReady_ = false;
  int64_t lastTsNs_ = 0;
  double intervalNs_ = 41666666.0;  // 24 fps until measured
  bool lastInterpOn_ = false;
  bool warnedFormat_ = false;
  bool warnedZfg_ = false;
  bool zfgModeFailed_ = false;
  bool zfgFailedWanted_ = false;
  // 1.0.13: adaptive stage estimates (ms) for the deadline scheduler.
  double upEstMs_ = 12.0;   // arrive -> upload done (producer thread)
  double genEstMs_ = 15.0;  // generateMidpoint cost
  uint64_t latSkipN_ = 0;   // interpolated frames skipped to protect real-frame latency
  bool loggedUpload_ = false;
  bool loggedPresent_ = false;
  bool readbackTried_ = false;
  VkBuffer readbackBuf_ = VK_NULL_HANDLE;
  VkDeviceMemory readbackMem_ = VK_NULL_HANDLE;
};

bool VulkanRenderer::init(ANativeWindow* window, int width, int height) {
  window_ = window;  // ownership transferred from ANativeWindow_fromSurface
  if (!window || width <= 0 || height <= 0) return false;
  inputW_ = static_cast<uint32_t>(width);
  inputH_ = static_cast<uint32_t>(height);
  workW_ = std::max<uint32_t>(2, inputW_ / 2);
  workH_ = std::max<uint32_t>(2, inputH_ / 2);
  for (int i = 0; i < kInputSlots; ++i) slotBusy_[i].store(false);

  if (!createInstance()) return false;
  pGetPhysicalDeviceFeatures2 = reinterpret_cast<PFN_vkGetPhysicalDeviceFeatures2>(
      vkGetInstanceProcAddr(instance_, "vkGetPhysicalDeviceFeatures2"));
  if (!pGetPhysicalDeviceFeatures2) {
    LOGE("failed to resolve vkGetPhysicalDeviceFeatures2");
    return false;
  }
  if (!createSurface(window_)) return false;
  if (!pickPhysicalDevice()) return false;
  if (!createDevice()) return false;
  if (!createCommandResources()) return false;
  if (!createSwapchainResources()) return false;
  if (!createFrameImages()) return false;
  if (!createPresentResources()) return false;
  {
    // One-shot readback buffer to verify uploaded pixels are real video data.
    VkBufferCreateInfo bci{VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO};
    bci.size = 16 * 4;  // 4x4 RGBA8
    bci.usage = VK_BUFFER_USAGE_TRANSFER_DST_BIT;
    bci.sharingMode = VK_SHARING_MODE_EXCLUSIVE;
    if (vkCreateBuffer(device_, &bci, nullptr, &readbackBuf_) != VK_SUCCESS) return false;
    VkMemoryRequirements breq{};
    vkGetBufferMemoryRequirements(device_, readbackBuf_, &breq);
    uint32_t btype = findMemoryType(physical_, breq.memoryTypeBits,
                                    VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT |
                                        VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
    if (btype == UINT32_MAX) return false;
    VkMemoryAllocateInfo bai{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
    bai.allocationSize = breq.size;
    bai.memoryTypeIndex = btype;
    if (vkAllocateMemory(device_, &bai, nullptr, &readbackMem_) != VK_SUCCESS) return false;
    vkBindBufferMemory(device_, readbackBuf_, readbackMem_, 0);
  }
  if (!initZeroFG()) {
    // Keep going without interpolation: the app still plays video and still
    // measures FPS on this path.
    zfgReady_.store(false);
  } else {
    zfgReady_.store(true);
  }

  statsWindowStart_ = std::chrono::steady_clock::now();
  thread_ = std::thread(&VulkanRenderer::threadMain, this);
  LOGI("Vulkan renderer ready: %ux%u, work=%ux%u (default half), zeroFG=%d, swapchain format=%d",
       inputW_, inputH_, workW_, workH_, (int)zfgReady_.load(), (int)swapFormat_);
  return true;
}

bool VulkanRenderer::createInstance() {
  const char* extensions[] = {VK_KHR_SURFACE_EXTENSION_NAME,
                              VK_KHR_ANDROID_SURFACE_EXTENSION_NAME};
  VkApplicationInfo app{VK_STRUCTURE_TYPE_APPLICATION_INFO};
  app.pApplicationName = "MakuLite";
  app.applicationVersion = 1;
  app.pEngineName = "MakuLite";
  app.engineVersion = 1;
  app.apiVersion = VK_API_VERSION_1_3;
  VkInstanceCreateInfo ci{VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
  ci.pApplicationInfo = &app;
  ci.enabledExtensionCount = 2;
  ci.ppEnabledExtensionNames = extensions;
  VkResult r = vkCreateInstance(&ci, nullptr, &instance_);
  if (r != VK_SUCCESS) {
    LOGE("vkCreateInstance failed: %d", (int)r);
    return false;
  }
  return true;
}

bool VulkanRenderer::createSurface(ANativeWindow* window) {
  VkAndroidSurfaceCreateInfoKHR ci{VK_STRUCTURE_TYPE_ANDROID_SURFACE_CREATE_INFO_KHR};
  ci.window = window;
  VkResult r = vkCreateAndroidSurfaceKHR(instance_, &ci, nullptr, &surface_);
  if (r != VK_SUCCESS) {
    LOGE("vkCreateAndroidSurfaceKHR failed: %d", (int)r);
    return false;
  }
  return true;
}

static bool hasExtension(VkPhysicalDevice pd, const char* name) {
  uint32_t count = 0;
  vkEnumerateDeviceExtensionProperties(pd, nullptr, &count, nullptr);
  std::vector<VkExtensionProperties> props(count);
  vkEnumerateDeviceExtensionProperties(pd, nullptr, &count, props.data());
  for (const auto& p : props) {
    if (std::strcmp(p.extensionName, name) == 0) return true;
  }
  return false;
}

bool VulkanRenderer::pickPhysicalDevice() {
  uint32_t count = 0;
  if (vkEnumeratePhysicalDevices(instance_, &count, nullptr) != VK_SUCCESS || count == 0) {
    LOGE("no Vulkan physical devices");
    return false;
  }
  std::vector<VkPhysicalDevice> devices(count);
  vkEnumeratePhysicalDevices(instance_, &count, devices.data());

  for (auto pd : devices) {
    VkPhysicalDeviceProperties props;
    vkGetPhysicalDeviceProperties(pd, &props);
    if (props.apiVersion < VK_API_VERSION_1_3) continue;

    uint32_t qfCount = 0;
    vkGetPhysicalDeviceQueueFamilyProperties(pd, &qfCount, nullptr);
    std::vector<VkQueueFamilyProperties> qfs(qfCount);
    vkGetPhysicalDeviceQueueFamilyProperties(pd, &qfCount, qfs.data());
    int chosen = -1;
    for (uint32_t i = 0; i < qfCount; ++i) {
      if (!(qfs[i].queueFlags & VK_QUEUE_GRAPHICS_BIT)) continue;
      if (!(qfs[i].queueFlags & VK_QUEUE_COMPUTE_BIT)) continue;
      VkBool32 present = VK_FALSE;
      vkGetPhysicalDeviceSurfaceSupportKHR(pd, i, surface_, &present);
      if (!present) continue;
      chosen = (int)i;
      break;
    }
    if (chosen < 0) continue;

    if (!hasExtension(pd, VK_KHR_SWAPCHAIN_EXTENSION_NAME)) continue;
    if (!hasExtension(pd, VK_ANDROID_EXTERNAL_MEMORY_ANDROID_HARDWARE_BUFFER_EXTENSION_NAME))
      continue;

    VkPhysicalDeviceVulkan13Features f13{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES};
    VkPhysicalDeviceVulkan12Features f12{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES};
    VkPhysicalDeviceFeatures2 f2{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2};
    f2.pNext = &f12;
    f12.pNext = &f13;
    pGetPhysicalDeviceFeatures2(pd, &f2);
    if (!f13.synchronization2 || !f13.dynamicRendering) continue;
    if (!f2.features.shaderStorageImageExtendedFormats) continue;

    VkFormatProperties outProps{};
    vkGetPhysicalDeviceFormatProperties(pd, kOutputFormat, &outProps);
    const auto needed = VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT | VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT;
    if ((outProps.optimalTilingFeatures & needed) != needed) {
      LOGW("device %s lacks storage/sampled support for A2B10G10R10", props.deviceName);
      continue;
    }

    physical_ = pd;
    queueFamily_ = (uint32_t)chosen;
    LOGI("selected GPU: %s (api %u.%u)", props.deviceName,
         VK_API_VERSION_MAJOR(props.apiVersion), VK_API_VERSION_MINOR(props.apiVersion));
    return true;
  }
  LOGE("no suitable Vulkan 1.3 device (needs sync2 + dynamicRendering + SSIEF)");
  return false;
}

bool VulkanRenderer::createDevice() {
  float prio = 1.0f;
  VkDeviceQueueCreateInfo qci{VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO};
  qci.queueFamilyIndex = queueFamily_;
  qci.queueCount = 1;
  qci.pQueuePriorities = &prio;

  VkPhysicalDeviceVulkan13Features avail13{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES};
  VkPhysicalDeviceVulkan12Features avail12{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES};
  VkPhysicalDeviceFeatures2 avail2{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2};
  avail2.pNext = &avail12;
  avail12.pNext = &avail13;
  pGetPhysicalDeviceFeatures2(physical_, &avail2);

  VkPhysicalDeviceFeatures feats{};
  feats.shaderStorageImageExtendedFormats = VK_TRUE;
  VkPhysicalDeviceVulkan12Features f12{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES};
  shaderFloat16Enabled_ = avail12.shaderFloat16 == VK_TRUE;
  f12.shaderFloat16 = shaderFloat16Enabled_ ? VK_TRUE : VK_FALSE;
  VkPhysicalDeviceVulkan13Features f13{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES};
  f13.synchronization2 = VK_TRUE;
  f13.dynamicRendering = VK_TRUE;
  VkPhysicalDeviceFeatures2 f2{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2};
  f2.features = feats;
  f2.pNext = &f12;
  f12.pNext = &f13;

  const char* extensions[] = {VK_KHR_SWAPCHAIN_EXTENSION_NAME,
                              VK_ANDROID_EXTERNAL_MEMORY_ANDROID_HARDWARE_BUFFER_EXTENSION_NAME};
  VkDeviceCreateInfo dci{VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO};
  dci.pNext = &f2;
  dci.queueCreateInfoCount = 1;
  dci.pQueueCreateInfos = &qci;
  dci.enabledExtensionCount = 2;
  dci.ppEnabledExtensionNames = extensions;
  VkResult r = vkCreateDevice(physical_, &dci, nullptr, &device_);
  if (r != VK_SUCCESS) {
    LOGE("vkCreateDevice failed: %d", (int)r);
    return false;
  }
  vkGetDeviceQueue(device_, queueFamily_, 0, &queue_);

  auto resolve = [&](const char* name) -> PFN_vkVoidFunction {
    PFN_vkVoidFunction f = vkGetDeviceProcAddr(device_, name);
    if (!f) f = vkGetInstanceProcAddr(instance_, name);
    return f;
  };
  pCmdBeginRendering =
      reinterpret_cast<PFN_vkCmdBeginRendering>(resolve("vkCmdBeginRendering"));
  pCmdEndRendering =
      reinterpret_cast<PFN_vkCmdEndRendering>(resolve("vkCmdEndRendering"));
  pGetAndroidHardwareBufferProperties =
      reinterpret_cast<PFN_vkGetAndroidHardwareBufferPropertiesANDROID>(
          resolve("vkGetAndroidHardwareBufferPropertiesANDROID"));
  if (!pCmdBeginRendering || !pCmdEndRendering || !pGetAndroidHardwareBufferProperties) {
    LOGE("failed to resolve Vulkan 1.3 / AHardwareBuffer entry points");
    return false;
  }
  return true;
}

bool VulkanRenderer::createCommandResources() {
  VkCommandPoolCreateInfo pci{VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO};
  pci.flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT;
  pci.queueFamilyIndex = queueFamily_;
  if (vkCreateCommandPool(device_, &pci, nullptr, &cmdPool_) != VK_SUCCESS) return false;
  VkCommandBufferAllocateInfo ai{VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO};
  ai.commandPool = cmdPool_;
  ai.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
  ai.commandBufferCount = 3;
  VkCommandBuffer cbs[3] = {VK_NULL_HANDLE, VK_NULL_HANDLE, VK_NULL_HANDLE};
  if (vkAllocateCommandBuffers(device_, &ai, cbs) != VK_SUCCESS) return false;
  cmd_ = cbs[0];
  cmdUpload_ = cbs[1];
  cmdWork_ = cbs[2];
  VkFenceCreateInfo fci{VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};
  if (vkCreateFence(device_, &fci, nullptr, &fence_) != VK_SUCCESS) return false;
  if (vkCreateFence(device_, &fci, nullptr, &fenceUpload_) != VK_SUCCESS) return false;
  if (vkCreateFence(device_, &fci, nullptr, &fenceWork_) != VK_SUCCESS) return false;
  VkSemaphoreCreateInfo sci{VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO};
  if (vkCreateSemaphore(device_, &sci, nullptr, &semAvailable_) != VK_SUCCESS) return false;
  return true;
}

bool VulkanRenderer::createSwapchainResources() {
  VkSurfaceCapabilitiesKHR caps{};
  if (vkGetPhysicalDeviceSurfaceCapabilitiesKHR(physical_, surface_, &caps) != VK_SUCCESS) {
    LOGE("surface capabilities failed");
    return false;
  }
  uint32_t fmtCount = 0;
  vkGetPhysicalDeviceSurfaceFormatsKHR(physical_, surface_, &fmtCount, nullptr);
  if (fmtCount == 0) return false;
  std::vector<VkSurfaceFormatKHR> formats(fmtCount);
  vkGetPhysicalDeviceSurfaceFormatsKHR(physical_, surface_, &fmtCount, formats.data());

  VkSurfaceFormatKHR chosen = formats[0];
  auto prefer = [&](VkFormat f) -> bool {
    for (const auto& s : formats) {
      if (s.format == f) {
        chosen = s;
        return true;
      }
    }
    return false;
  };
  if (!prefer(VK_FORMAT_R8G8B8A8_UNORM) && !prefer(VK_FORMAT_B8G8R8A8_UNORM)) {
    for (const auto& s : formats) {
      if (s.format != VK_FORMAT_UNDEFINED) {
        chosen = s;
        break;
      }
    }
  }
  swapFormat_ = chosen.format;

  if (caps.currentExtent.width != UINT32_MAX && caps.currentExtent.width > 0) {
    swapExtent_ = caps.currentExtent;
  } else {
    swapExtent_.width = inputW_;
    swapExtent_.height = inputH_;
  }

  // 1.0.13: keep the swapchain at the surface minimum.  With FIFO + extra
  // images the app could queue frames ahead of the compositor without ever
  // blocking vkQueuePresentKHR, which silently adds display latency.
  uint32_t imgCount = caps.minImageCount;
  if (imgCount < 2) imgCount = 2;
  if (caps.maxImageCount > 0 && imgCount > caps.maxImageCount) imgCount = caps.maxImageCount;

  VkCompositeAlphaFlagBitsKHR alpha = VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR;
  if (!(caps.supportedCompositeAlpha & alpha)) {
    if (caps.supportedCompositeAlpha & VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR)
      alpha = VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR;
    else if (caps.supportedCompositeAlpha & VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR)
      alpha = VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR;
    else if (caps.supportedCompositeAlpha & VK_COMPOSITE_ALPHA_POST_MULTIPLIED_BIT_KHR)
      alpha = VK_COMPOSITE_ALPHA_POST_MULTIPLIED_BIT_KHR;
  }

  VkSwapchainCreateInfoKHR sci{VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR};
  sci.surface = surface_;
  sci.minImageCount = imgCount;
  sci.imageFormat = swapFormat_;
  sci.imageColorSpace = chosen.colorSpace;
  sci.imageExtent = swapExtent_;
  sci.imageArrayLayers = 1;
  sci.imageUsage = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
  sci.imageSharingMode = VK_SHARING_MODE_EXCLUSIVE;
  sci.preTransform = caps.currentTransform;
  sci.compositeAlpha = alpha;
  sci.presentMode = VK_PRESENT_MODE_FIFO_KHR;
  sci.clipped = VK_TRUE;
  sci.oldSwapchain = VK_NULL_HANDLE;
  VkResult r = vkCreateSwapchainKHR(device_, &sci, nullptr, &swapchain_);
  if (r != VK_SUCCESS) {
    LOGE("vkCreateSwapchainKHR failed: %d", (int)r);
    return false;
  }
  uint32_t n = 0;
  vkGetSwapchainImagesKHR(device_, swapchain_, &n, nullptr);
  swapImages_.resize(n);
  vkGetSwapchainImagesKHR(device_, swapchain_, &n, swapImages_.data());
  swapViews_.resize(n);
  semFinished_.resize(n);
  VkSemaphoreCreateInfo sc{VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO};
  for (uint32_t i = 0; i < n; ++i) {
    VkImageViewCreateInfo vi{VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO};
    vi.image = swapImages_[i];
    vi.viewType = VK_IMAGE_VIEW_TYPE_2D;
    vi.format = swapFormat_;
    vi.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1};
    if (vkCreateImageView(device_, &vi, nullptr, &swapViews_[i]) != VK_SUCCESS) return false;
    if (vkCreateSemaphore(device_, &sc, nullptr, &semFinished_[i]) != VK_SUCCESS) return false;
  }
  LOGI("swapchain: %ux%u format=%d images=%u", swapExtent_.width, swapExtent_.height,
       (int)swapFormat_, n);
  if (!createPipeline()) {
    destroySwapchainResources();
    return false;
  }
  return true;
}

void VulkanRenderer::destroySwapchainResources() {
  if (pipeline_ != VK_NULL_HANDLE) {
    vkDestroyPipeline(device_, pipeline_, nullptr);
    pipeline_ = VK_NULL_HANDLE;
  }
  if (subPipeline_ != VK_NULL_HANDLE) {
    vkDestroyPipeline(device_, subPipeline_, nullptr);
    subPipeline_ = VK_NULL_HANDLE;
  }
  for (auto v : swapViews_) {
    if (v != VK_NULL_HANDLE) vkDestroyImageView(device_, v, nullptr);
  }
  swapViews_.clear();
  for (auto sm : semFinished_) {
    if (sm != VK_NULL_HANDLE) vkDestroySemaphore(device_, sm, nullptr);
  }
  semFinished_.clear();
  swapImages_.clear();
  if (swapchain_ != VK_NULL_HANDLE) {
    vkDestroySwapchainKHR(device_, swapchain_, nullptr);
    swapchain_ = VK_NULL_HANDLE;
  }
}

bool VulkanRenderer::createPipeline() {
  if (pipelineLayout_ == VK_NULL_HANDLE) {
    VkDescriptorSetLayoutBinding binding{};
    binding.binding = 0;
    binding.descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
    binding.descriptorCount = 1;
    binding.stageFlags = VK_SHADER_STAGE_FRAGMENT_BIT;
    VkDescriptorSetLayoutCreateInfo dl{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO};
    dl.bindingCount = 1;
    dl.pBindings = &binding;
    if (vkCreateDescriptorSetLayout(device_, &dl, nullptr, &descLayout_) != VK_SUCCESS)
      return false;

    VkPushConstantRange pc{VK_SHADER_STAGE_FRAGMENT_BIT, 0, sizeof(float) * 2};
    VkPipelineLayoutCreateInfo pl{VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO};
    pl.setLayoutCount = 1;
    pl.pSetLayouts = &descLayout_;
    pl.pushConstantRangeCount = 1;
    pl.pPushConstantRanges = &pc;
    if (vkCreatePipelineLayout(device_, &pl, nullptr, &pipelineLayout_) != VK_SUCCESS)
      return false;
  }

  if (vertModule_ == VK_NULL_HANDLE) {
    VkShaderModuleCreateInfo sm{VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO};
    sm.codeSize = sizeof(kPresentVertSpv);
    sm.pCode = kPresentVertSpv;
    if (vkCreateShaderModule(device_, &sm, nullptr, &vertModule_) != VK_SUCCESS) return false;
  }
  if (fragModule_ == VK_NULL_HANDLE) {
    VkShaderModuleCreateInfo sm{VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO};
    sm.codeSize = sizeof(kPresentFragSpv);
    sm.pCode = kPresentFragSpv;
    if (vkCreateShaderModule(device_, &sm, nullptr, &fragModule_) != VK_SUCCESS) return false;
  }
  if (subVertModule_ == VK_NULL_HANDLE) {
    VkShaderModuleCreateInfo sm{VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO};
    sm.codeSize = sizeof(kSubtitleVertSpv);
    sm.pCode = kSubtitleVertSpv;
    if (vkCreateShaderModule(device_, &sm, nullptr, &subVertModule_) != VK_SUCCESS) return false;
  }
  if (subFragModule_ == VK_NULL_HANDLE) {
    VkShaderModuleCreateInfo sm{VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO};
    sm.codeSize = sizeof(kSubtitleFragSpv);
    sm.pCode = kSubtitleFragSpv;
    if (vkCreateShaderModule(device_, &sm, nullptr, &subFragModule_) != VK_SUCCESS) return false;
  }

  VkPipelineShaderStageCreateInfo stages[2]{};
  stages[0].sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
  stages[0].stage = VK_SHADER_STAGE_VERTEX_BIT;
  stages[0].module = vertModule_;
  stages[0].pName = "main";
  stages[1].sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
  stages[1].stage = VK_SHADER_STAGE_FRAGMENT_BIT;
  stages[1].module = fragModule_;
  stages[1].pName = "main";

  VkPipelineVertexInputStateCreateInfo vi{VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO};
  VkPipelineInputAssemblyStateCreateInfo ia{
      VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO};
  ia.topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST;

  VkPipelineViewportStateCreateInfo vp{VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO};
  vp.viewportCount = 1;
  vp.scissorCount = 1;

  VkPipelineRasterizationStateCreateInfo rs{
      VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO};
  rs.polygonMode = VK_POLYGON_MODE_FILL;
  rs.cullMode = VK_CULL_MODE_NONE;
  rs.frontFace = VK_FRONT_FACE_COUNTER_CLOCKWISE;
  rs.lineWidth = 1.0f;

  VkPipelineMultisampleStateCreateInfo ms{
      VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO};
  ms.rasterizationSamples = VK_SAMPLE_COUNT_1_BIT;

  VkPipelineColorBlendAttachmentState blend{};
  blend.colorWriteMask = VK_COLOR_COMPONENT_R_BIT | VK_COLOR_COMPONENT_G_BIT |
                         VK_COLOR_COMPONENT_B_BIT | VK_COLOR_COMPONENT_A_BIT;
  VkPipelineColorBlendStateCreateInfo cb{
      VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO};
  cb.attachmentCount = 1;
  cb.pAttachments = &blend;

  VkDynamicState dynStates[2] = {VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR};
  VkPipelineDynamicStateCreateInfo ds{VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO};
  ds.dynamicStateCount = 2;
  ds.pDynamicStates = dynStates;

  VkPipelineRenderingCreateInfo rendering{
      VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO};
  rendering.colorAttachmentCount = 1;
  rendering.pColorAttachmentFormats = &swapFormat_;

  VkGraphicsPipelineCreateInfo pci{VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO};
  pci.pNext = &rendering;
  pci.stageCount = 2;
  pci.pStages = stages;
  pci.pVertexInputState = &vi;
  pci.pInputAssemblyState = &ia;
  pci.pViewportState = &vp;
  pci.pRasterizationState = &rs;
  pci.pMultisampleState = &ms;
  pci.pColorBlendState = &cb;
  pci.pDynamicState = &ds;
  pci.layout = pipelineLayout_;
  VkResult r = vkCreateGraphicsPipelines(device_, VK_NULL_HANDLE, 1, &pci, nullptr, &pipeline_);
  if (r != VK_SUCCESS) {
    LOGE("vkCreateGraphicsPipelines failed: %d", (int)r);
    return false;
  }

  // Subtitle overlay pipeline: full-screen triangle sampling the transparent
  // RGBA subtitle layer with premultiplied source-over blending.
  VkShaderModule subModules[2] = {subVertModule_, subFragModule_};
  VkPipelineShaderStageCreateInfo subStages[2]{};
  for (int i = 0; i < 2; ++i) {
    subStages[i].sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
    subStages[i].stage = i == 0 ? VK_SHADER_STAGE_VERTEX_BIT : VK_SHADER_STAGE_FRAGMENT_BIT;
    subStages[i].module = subModules[i];
    subStages[i].pName = "main";
  }
  VkPipelineColorBlendAttachmentState subBlend{};
  subBlend.blendEnable = VK_TRUE;
  subBlend.srcColorBlendFactor = VK_BLEND_FACTOR_ONE;
  subBlend.dstColorBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
  subBlend.colorBlendOp = VK_BLEND_OP_ADD;
  subBlend.srcAlphaBlendFactor = VK_BLEND_FACTOR_ONE;
  subBlend.dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
  subBlend.alphaBlendOp = VK_BLEND_OP_ADD;
  subBlend.colorWriteMask = VK_COLOR_COMPONENT_R_BIT | VK_COLOR_COMPONENT_G_BIT |
                            VK_COLOR_COMPONENT_B_BIT | VK_COLOR_COMPONENT_A_BIT;
  VkPipelineColorBlendStateCreateInfo subCb{
      VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO};
  subCb.attachmentCount = 1;
  subCb.pAttachments = &subBlend;
  VkGraphicsPipelineCreateInfo subPci = pci;
  subPci.stageCount = 2;
  subPci.pStages = subStages;
  subPci.pColorBlendState = &subCb;
  r = vkCreateGraphicsPipelines(device_, VK_NULL_HANDLE, 1, &subPci, nullptr, &subPipeline_);
  if (r != VK_SUCCESS) {
    LOGE("subtitle vkCreateGraphicsPipelines failed: %d", (int)r);
    return false;
  }
  return true;
}

static bool createDeviceImage(VkDevice dev, VkPhysicalDevice pd, uint32_t w, uint32_t h,
                              VkFormat fmt, VkImageUsageFlags usage, ImageBundle* out) {
  out->format = fmt;
  out->width = w;
  out->height = h;
  out->usage = usage;
  VkImageCreateInfo ci{VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO};
  ci.imageType = VK_IMAGE_TYPE_2D;
  ci.format = fmt;
  ci.extent = {w, h, 1};
  ci.mipLevels = 1;
  ci.arrayLayers = 1;
  ci.samples = VK_SAMPLE_COUNT_1_BIT;
  ci.tiling = VK_IMAGE_TILING_OPTIMAL;
  ci.usage = usage;
  ci.sharingMode = VK_SHARING_MODE_EXCLUSIVE;
  ci.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED;
  if (vkCreateImage(dev, &ci, nullptr, &out->image) != VK_SUCCESS) return false;
  VkMemoryRequirements req{};
  vkGetImageMemoryRequirements(dev, out->image, &req);
  uint32_t type = findMemoryType(pd, req.memoryTypeBits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
  if (type == UINT32_MAX) return false;
  VkMemoryAllocateInfo ai{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
  ai.allocationSize = req.size;
  ai.memoryTypeIndex = type;
  if (vkAllocateMemory(dev, &ai, nullptr, &out->mem) != VK_SUCCESS) return false;
  if (vkBindImageMemory(dev, out->image, out->mem, 0) != VK_SUCCESS) return false;
  VkImageViewCreateInfo vi{VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO};
  vi.image = out->image;
  vi.viewType = VK_IMAGE_VIEW_TYPE_2D;
  vi.format = fmt;
  vi.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1};
  if (vkCreateImageView(dev, &vi, nullptr, &out->view) != VK_SUCCESS) return false;
  return true;
}

void VulkanRenderer::destroyFrameImages() {
  auto destroyBundle = [&](ImageBundle& b) {
    if (b.view != VK_NULL_HANDLE) vkDestroyImageView(device_, b.view, nullptr);
    if (b.image != VK_NULL_HANDLE) vkDestroyImage(device_, b.image, nullptr);
    if (b.mem != VK_NULL_HANDLE) vkFreeMemory(device_, b.mem, nullptr);
    b = ImageBundle{};
  };
  for (int i = 0; i < kInputSlots; ++i) destroyBundle(inputs_[i]);
  for (int i = 0; i < kInputSlots; ++i) destroyBundle(workInputs_[i]);
  destroyBundle(genFull_);
  destroyBundle(genHalf_);
  destroyBundle(subImage_);
  subImageLayout_ = VK_IMAGE_LAYOUT_UNDEFINED;
  subtitleUploaded_ = false;
  if (subStagingMapped_ != nullptr) {
    vkUnmapMemory(device_, subStagingMem_);
    subStagingMapped_ = nullptr;
  }
  if (subStaging_ != VK_NULL_HANDLE) {
    vkDestroyBuffer(device_, subStaging_, nullptr);
    subStaging_ = VK_NULL_HANDLE;
  }
  if (subStagingMem_ != VK_NULL_HANDLE) {
    vkFreeMemory(device_, subStagingMem_, nullptr);
    subStagingMem_ = VK_NULL_HANDLE;
  }
}

bool VulkanRenderer::createFrameImages() {
  for (int i = 0; i < kInputSlots; ++i) {
    if (!createDeviceImage(device_, physical_, inputW_, inputH_, kInputFormat, kInputUsage,
                           &inputs_[i]))
      return false;
  }
  for (int i = 0; i < kInputSlots; ++i) {
    if (!createDeviceImage(device_, physical_, workW_, workH_, kInputFormat, kInputUsage,
                           &workInputs_[i]))
      return false;
  }
  if (!createDeviceImage(device_, physical_, inputW_, inputH_, kOutputFormat, kOutputUsage,
                         &genFull_))
    return false;
  if (!createDeviceImage(device_, physical_, workW_, workH_, kOutputFormat, kOutputUsage,
                         &genHalf_))
    return false;
  if (!createDeviceImage(device_, physical_, inputW_, inputH_, kInputFormat,
                         VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT,
                         &subImage_))
    return false;

  VkBufferCreateInfo bci{VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO};
  bci.size = (VkDeviceSize)inputW_ * inputH_ * 4;
  bci.usage = VK_BUFFER_USAGE_TRANSFER_SRC_BIT;
  bci.sharingMode = VK_SHARING_MODE_EXCLUSIVE;
  if (vkCreateBuffer(device_, &bci, nullptr, &subStaging_) != VK_SUCCESS) return false;
  VkMemoryRequirements sreq{};
  vkGetBufferMemoryRequirements(device_, subStaging_, &sreq);
  uint32_t stype = findMemoryType(physical_, sreq.memoryTypeBits,
                                  VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT |
                                      VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
  if (stype == UINT32_MAX) return false;
  VkMemoryAllocateInfo sai{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
  sai.allocationSize = sreq.size;
  sai.memoryTypeIndex = stype;
  if (vkAllocateMemory(device_, &sai, nullptr, &subStagingMem_) != VK_SUCCESS) return false;
  if (vkBindBufferMemory(device_, subStaging_, subStagingMem_, 0) != VK_SUCCESS) return false;
  if (vkMapMemory(device_, subStagingMem_, 0, bci.size, 0, &subStagingMapped_) != VK_SUCCESS) {
    subStagingMapped_ = nullptr;
    return false;
  }
  std::memset(subStagingMapped_, 0, (size_t)bci.size);
  subImageLayout_ = VK_IMAGE_LAYOUT_UNDEFINED;
  subtitleUploaded_ = false;

  // Start both generated images in SHADER_READ_ONLY_OPTIMAL so the same
  // SHADER_READ_ONLY -> GENERAL barrier works on every generateMidpoint call,
  // including the first one after a mode switch.
  VkCommandBuffer cb = cmd_;
  vkResetCommandBuffer(cb, 0);
  VkCommandBufferBeginInfo bi{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
  bi.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
  vkBeginCommandBuffer(cb, &bi);
  auto initGen = [&](ImageBundle& g) {
    cmdImageBarrier(cb, g.image, VK_IMAGE_LAYOUT_UNDEFINED,
                    VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, 0,
                    VK_ACCESS_SHADER_READ_BIT, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT,
                    VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT |
                        VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT);
  };
  initGen(genFull_);
  initGen(genHalf_);
  vkEndCommandBuffer(cb);
  return submitAndWait(cb, fence_);
}

bool VulkanRenderer::createPresentResources() {
  VkSamplerCreateInfo sci{VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO};
  sci.addressModeU = sci.addressModeV = sci.addressModeW = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
  sci.anisotropyEnable = VK_FALSE;
  sci.compareEnable = VK_FALSE;
  sci.mipmapMode = VK_SAMPLER_MIPMAP_MODE_NEAREST;

  VkFormatProperties fpIn{}, fpOut{};
  vkGetPhysicalDeviceFormatProperties(physical_, kInputFormat, &fpIn);
  vkGetPhysicalDeviceFormatProperties(physical_, kOutputFormat, &fpOut);
  const auto linearBit = VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT;
  bool linear = (fpIn.optimalTilingFeatures & linearBit) &&
                (fpOut.optimalTilingFeatures & linearBit);
  linearFilter_ = linear;
  sci.magFilter = sci.minFilter = linear ? VK_FILTER_LINEAR : VK_FILTER_NEAREST;
  sci.borderColor = VK_BORDER_COLOR_FLOAT_OPAQUE_BLACK;
  if (vkCreateSampler(device_, &sci, nullptr, &sampler_) != VK_SUCCESS) return false;

  VkDescriptorPoolSize size{VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, kDescSetCount};
  VkDescriptorPoolCreateInfo pci{VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO};
  pci.maxSets = kDescSetCount;
  pci.poolSizeCount = 1;
  pci.pPoolSizes = &size;
  if (vkCreateDescriptorPool(device_, &pci, nullptr, &descPool_) != VK_SUCCESS) return false;

  VkDescriptorSetLayout layouts[kDescSetCount];
  for (int i = 0; i < kDescSetCount; ++i) layouts[i] = descLayout_;
  VkDescriptorSetAllocateInfo ai{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO};
  ai.descriptorPool = descPool_;
  ai.descriptorSetCount = kDescSetCount;
  ai.pSetLayouts = layouts;
  if (vkAllocateDescriptorSets(device_, &ai, descSets_) != VK_SUCCESS) return false;

  VkImageView views[kDescSetCount];
  for (int i = 0; i < kInputSlots; ++i) views[i] = inputs_[i].view;
  views[kGenDescSetFull] = genFull_.view;
  views[kGenDescSetHalf] = genHalf_.view;
  views[kSubDesc] = subImage_.view;
  views[kAhbDesc] = inputs_[0].view;  // rebound per-frame to the imported AHB view
  for (int i = 0; i < kDescSetCount; ++i) {
    VkDescriptorImageInfo ii{};
    ii.sampler = sampler_;
    ii.imageView = views[i];
    ii.imageLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
    VkWriteDescriptorSet w{VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
    w.dstSet = descSets_[i];
    w.dstBinding = 0;
    w.descriptorCount = 1;
    w.descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
    w.pImageInfo = &ii;
    vkUpdateDescriptorSets(device_, 1, &w, 0, nullptr);
  }
  return true;
}

bool VulkanRenderer::initZeroFG() {
  zerofg::Capabilities cap{};
  cap.effective_api_version = VK_API_VERSION_1_3;
  cap.synchronization2_enabled = true;
  cap.shader_storage_image_extended_formats_enabled = true;
  cap.shader_float16_enabled = shaderFloat16Enabled_;

  zerofg::CreateInfo ci{};
  ci.vulkan.instance = instance_;
  ci.vulkan.physical_device = physical_;
  ci.vulkan.device = device_;
  ci.vulkan.get_instance_proc_addr = vkGetInstanceProcAddr;
  ci.mode = zerofg::Mode::kReallyZero;
  ci.backend = zerofg::Backend::kAuto;
  ci.frame_context_count = 3;
  ci.capabilities = cap;

  zerofg::Status st = zerofg::Status::kSuccess;
  zeroFg_ = zerofg::Interpolator::Create(ci, &st);
  if (!zeroFg_) {
    LOGW("ZeroFG Create(kAuto) failed (%d), retrying kCompat", (int)st);
    ci.backend = zerofg::Backend::kCompat;
    zeroFg_ = zerofg::Interpolator::Create(ci, &st);
  }
  if (!zeroFg_) {
    LOGE("ZeroFG unavailable on this device (status %d)", (int)st);
    return false;
  }
  st = zeroFg_->Resize(workW_, workH_, kInputFormat, kOutputFormat);
  if (st != zerofg::Status::kSuccess) {
    LOGE("ZeroFG Resize(%ux%u) failed: %d", workW_, workH_, (int)st);
    zeroFg_.reset();
    return false;
  }
  zfgFull_ = false;
  LOGI("ZeroFG %ux%u ready (default half, full=%ux%u, float16=%d)", workW_, workH_,
       inputW_, inputH_, (int)shaderFloat16Enabled_);
  return true;
}

bool VulkanRenderer::onFrame(AHardwareBuffer* buffer, int64_t tsNs, jobject imageGlobalRef,
                             JNIEnv* env) {
  if (!buffer || stop_.load()) return false;
  const int64_t tArriveNs = steadyNowNs();
  arrivals_.fetch_add(1, std::memory_order_relaxed);

  int slot = -1;
  for (int i = 0; i < kInputSlots; ++i) {
    bool expected = false;
    if (!slotBusy_[i].load(std::memory_order_relaxed) &&
        slotBusy_[i].compare_exchange_strong(expected, true)) {
      slot = i;
      break;
    }
  }
  if (slot < 0) {
    producerDropped_.store(true);
    return false;
  }

  AHardwareBuffer_Desc desc{};
  AHardwareBuffer_describe(buffer, &desc);
  const bool descOk = desc.width == inputW_ && desc.height == inputH_ &&
                      (desc.format == AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM ||
                       desc.format == AHARDWAREBUFFER_FORMAT_R8G8B8X8_UNORM) &&
                      desc.layers == 1;
  // Full-size (synchronous full-frame copy) only matters while interpolation
  // is active. With interpolation off the real frame always takes the
  // zero-copy path, so enabling the full-size canvas for plain playback never
  // slows presentation down (no doubled latency).
  const bool wantFullCopy = fullSize_.load(std::memory_order_relaxed) &&
                            interpEnabled_.load(std::memory_order_relaxed) &&
                            zfgReady_.load(std::memory_order_relaxed);
  const bool wantZero = !wantFullCopy && descOk &&
                        imageGlobalRef != nullptr && ahbBufferId(buffer) != 0;

  if (wantZero) {
    AhbImport imp{};
    if (importAhb(buffer, desc, &imp) && imp.cached && imp.view != VK_NULL_HANDLE) {
      Frame f;
      f.slot = slot;
      f.tsNs = tsNs;
      f.arriveNs = tArriveNs;
      f.uploadNs = tArriveNs;
      f.workUploaded = false;
      f.zeroCopy = true;
      f.fullCopied = false;
      f.extImage = imp.image;
      f.extView = imp.view;
      f.jImage = imageGlobalRef;
      f.mediaTimeSec = mediaTimeSec_.load(std::memory_order_relaxed);
      {
        std::lock_guard<std::mutex> lk(mu_);
        while (pending_.size() >= 2) {
          const Frame old = pending_.front();
          pending_.pop_front();
          slotBusy_[old.slot].store(false);
          closeAhbImage(env, old.jImage);
          producerDropped_.store(true);
        }
        pending_.push_back(f);
      }
      cv_.notify_one();
      return true;  // ownership of imageGlobalRef transferred to the frame
    }
    // No usable cached AHB import: fall through to the synchronous copy path.
  }

  bool workUploaded = false;
  if (!uploadFrame(buffer, slot, &workUploaded)) {
    slotBusy_[slot].store(false);
    producerDropped_.store(true);
    return false;
  }
  {
    std::lock_guard<std::mutex> lk(mu_);
    while (pending_.size() >= 2) {
      const Frame old = pending_.front();
      pending_.pop_front();
      slotBusy_[old.slot].store(false);
      closeAhbImage(env, old.jImage);
      producerDropped_.store(true);
    }
    Frame f;
    f.slot = slot;
    f.tsNs = tsNs;
    f.arriveNs = tArriveNs;
    f.uploadNs = steadyNowNs();
    f.workUploaded = workUploaded;
    f.zeroCopy = false;
    f.fullCopied = true;
    f.mediaTimeSec = mediaTimeSec_.load(std::memory_order_relaxed);
    pending_.push_back(f);
  }
  cv_.notify_one();
  return false;  // caller still owns and must close the Image
}

bool VulkanRenderer::setInterpolation(bool enabled) {
  if (enabled && !zfgReady_.load()) return false;
  interpEnabled_.store(enabled);
  return true;
}

bool VulkanRenderer::setInterpolationSize(bool fullSize) {
  fullSize_.store(fullSize, std::memory_order_relaxed);
  return true;
}

bool VulkanRenderer::setSubtitleSource(const char* videoPath,
                                       const char* externalPath,
                                       const char* trackTitle,
                                       const char* trackLang,
                                       const char* codec, int assIndex,
                                       const char* fontsDir) {
  const int64_t t0 = steadyNowNs();
  std::unique_ptr<SubtitleRenderer> sr;
  SubtitleAssets assets;
  bool have = false;
  const bool external = externalPath && *externalPath;
  if (external) {
    have = loadExternalSubtitle(externalPath, fontsDir, &assets);
    if (!have) {
      LOGI("external subtitle not handled by independent layer (%s); mpv keeps burning subtitles",
           externalPath);
    }
  } else if (videoPath && *videoPath) {
    std::string c = codec ? codec : "";
    std::transform(c.begin(), c.end(), c.begin(),
                   [](unsigned char ch) { return (char)std::tolower(ch); });
    if (c.empty() || c == "ass" || c == "ssa") {
      have = extractMkvAssSubtitleFor(videoPath, trackTitle, trackLang, assIndex,
                                      &assets);
      if (have && fontsDir && *fontsDir) {
        const int added = loadFontsFromDir(fontsDir, &assets.fonts);
        if (added > 0) assets.debugInfo += " +fontsDir=" + std::to_string(added);
      }
      if (!have) {
        LOGI("no matching embedded ASS subtitle track; mpv keeps burning subtitles");
      }
    } else {
      LOGI("embedded subtitle codec '%s' not supported by independent layer; mpv burns subtitles",
           c.c_str());
    }
  }
  if (have) {
    sr = std::make_unique<SubtitleRenderer>();
    if (!sr->init(assets, (int)inputW_, (int)inputH_)) {
      LOGE("independent subtitle layer init failed");
      sr.reset();
      have = false;
    }
  }
  // Extraction and libass init above run without submitMu_ so the render
  // thread keeps presenting; only the swap touches shared state.
  std::lock_guard<std::recursive_mutex> lk(submitMu_);
  subtitleLayerActive_ = false;
  subtitleUploaded_ = false;
  subImageLayout_ = VK_IMAGE_LAYOUT_UNDEFINED;
  subtitle_.reset();
  subtitleBuffer_.clear();
  if (!have || !sr) return false;
  subtitle_ = std::move(sr);
  subtitleLayerActive_ = true;
  LOGI("independent subtitle layer attached (%s): %s track=%d dialogues=%d fonts=%zu extract=%.1f ms",
       external ? "external" : "embedded",
       external ? externalPath : (videoPath ? videoPath : ""), assets.trackNumber,
       assets.dialogueCount, assets.fonts.size(), (steadyNowNs() - t0) * 1e-6);
  return true;
}

bool VulkanRenderer::updateSubtitle(double mediaTimeSec) {
  std::lock_guard<std::recursive_mutex> lk(submitMu_);
  if (!subtitleLayerActive_ || !subtitle_ || !subtitle_->ready() || mediaTimeSec < 0.0)
    return false;
  const int64_t t0 = steadyNowNs();
  const int64_t timeMs = (int64_t)std::llround(mediaTimeSec * 1000.0);
  bool changed = false;
  if (!subtitle_->renderAtMs(timeMs, &subtitleBuffer_, &changed)) return false;
  if (!changed) return false;
  const int64_t t1 = steadyNowNs();
  const size_t need = (size_t)inputW_ * (size_t)inputH_ * 4;
  if (!subStagingMapped_ || subtitleBuffer_.size() != need) return false;
  std::memcpy(subStagingMapped_, subtitleBuffer_.data(), need);

  VkCommandBuffer cb = cmd_;
  vkResetCommandBuffer(cb, 0);
  VkCommandBufferBeginInfo bi{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
  bi.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
  vkBeginCommandBuffer(cb, &bi);

  const bool first = (subImageLayout_ == VK_IMAGE_LAYOUT_UNDEFINED);
  cmdImageBarrier(cb, subImage_.image, subImageLayout_, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                  first ? 0 : VK_ACCESS_SHADER_READ_BIT, VK_ACCESS_TRANSFER_WRITE_BIT,
                  first ? VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT
                        : VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
                  VK_PIPELINE_STAGE_TRANSFER_BIT);
  VkBufferImageCopy reg{};
  reg.bufferOffset = 0;
  reg.bufferRowLength = 0;
  reg.bufferImageHeight = 0;
  reg.imageSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1};
  reg.imageOffset = {0, 0, 0};
  reg.imageExtent = {inputW_, inputH_, 1};
  vkCmdCopyBufferToImage(cb, subStaging_, subImage_.image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                         1, &reg);
  cmdImageBarrier(cb, subImage_.image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                  VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, VK_ACCESS_TRANSFER_WRITE_BIT,
                  VK_ACCESS_SHADER_READ_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT,
                  VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT);
  vkEndCommandBuffer(cb);
  const bool ok = submitAndWait(cb, fence_);
  if (ok) {
    subImageLayout_ = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
    subtitleUploaded_ = true;
  }
  static unsigned subLogN = 0;
  ++subLogN;
  if (subLogN <= 12 || subLogN % 120 == 0) {
    const int64_t t2 = steadyNowNs();
    LOGI("SUB update #%u t=%.3f render %.1f ms upload %.1f ms ok=%d", subLogN, mediaTimeSec,
         (t1 - t0) * 1e-6, (t2 - t1) * 1e-6, ok ? 1 : 0);
  }
  return ok;
}

void VulkanRenderer::getStats(float out[4]) const {
  out[0] = srcFps_.load();
  out[1] = outFps_.load();
  float flags = 1.0f;  // bit 0: renderer active
  if (interpEnabled_.load()) flags += 2.0f;
  if (zfgReady_.load()) flags += 4.0f;
  if (fullSize_.load()) flags += 8.0f;
  out[2] = flags;
  out[3] = liveLatMs_.load();
}

bool VulkanRenderer::submitAndWait(VkCommandBuffer cb, VkFence fence) {
  VkSubmitInfo si{VK_STRUCTURE_TYPE_SUBMIT_INFO};
  si.commandBufferCount = 1;
  si.pCommandBuffers = &cb;
  VkResult r;
  {
    std::lock_guard<std::recursive_mutex> lk(submitMu_);
    vkResetFences(device_, 1, &fence);
    r = vkQueueSubmit(queue_, 1, &si, fence);
  }
  if (r != VK_SUCCESS) {
    LOGE("vkQueueSubmit failed: %d", (int)r);
    return false;
  }
  r = vkWaitForFences(device_, 1, &fence, VK_TRUE, 5ULL * 1000 * 1000 * 1000);
  if (r != VK_SUCCESS) {
    LOGE("vkWaitForFences failed: %d", (int)r);
    return false;
  }
  return true;
}

// Imports an AHardwareBuffer as a Vulkan external-memory image plus a sampled
// image view. When AHardwareBuffer_getId is available (API 31+) the import is
// cached per buffer id and returned as out->cached=true; otherwise the caller
// owns the import and must call destroyAhbImport().
uint64_t VulkanRenderer::ahbBufferId(AHardwareBuffer* buffer) {
  using GetIdFn = int (*)(const AHardwareBuffer*, uint64_t*);
  static GetIdFn getId = reinterpret_cast<GetIdFn>(dlsym(RTLD_DEFAULT, "AHardwareBuffer_getId"));
  uint64_t id = 0;
  if (getId == nullptr || getId(buffer, &id) != 0) return 0;
  return id;
}

bool VulkanRenderer::importAhb(AHardwareBuffer* buffer, const AHardwareBuffer_Desc& desc,
                               AhbImport* out) {
  *out = AhbImport{};
  std::lock_guard<std::recursive_mutex> lk(submitMu_);
  const uint64_t bufferId = ahbBufferId(buffer);
  if (bufferId != 0) {
    for (int i = 0; i < kImportCacheSize; ++i) {
      auto& e = importCache_[i];
      if (e.image != VK_NULL_HANDLE && e.id == bufferId && e.width == desc.width &&
          e.height == desc.height && e.format != VK_FORMAT_UNDEFINED) {
        e.lastUse = ++importTick_;
        out->image = e.image;
        out->view = e.view;
        out->mem = e.mem;
        out->format = e.format;
        out->cached = true;
        out->cacheIdx = i;
        return true;
      }
    }
  }

  VkAndroidHardwareBufferFormatPropertiesANDROID fmtProps{
      VK_STRUCTURE_TYPE_ANDROID_HARDWARE_BUFFER_FORMAT_PROPERTIES_ANDROID};
  VkAndroidHardwareBufferPropertiesANDROID props{
      VK_STRUCTURE_TYPE_ANDROID_HARDWARE_BUFFER_PROPERTIES_ANDROID};
  props.pNext = &fmtProps;
  VkResult propRes = pGetAndroidHardwareBufferProperties(device_, buffer, &props);
  const VkFormat extFormat =
      fmtProps.format != VK_FORMAT_UNDEFINED ? fmtProps.format : VK_FORMAT_R8G8B8A8_UNORM;

  VkExternalMemoryImageCreateInfo emi{VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO};
  emi.handleTypes = VK_EXTERNAL_MEMORY_HANDLE_TYPE_ANDROID_HARDWARE_BUFFER_BIT_ANDROID;
  VkImageCreateInfo ci{VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO};
  ci.pNext = &emi;
  ci.imageType = VK_IMAGE_TYPE_2D;
  ci.format = extFormat;
  ci.extent = {desc.width, desc.height, 1};
  ci.mipLevels = 1;
  ci.arrayLayers = 1;
  ci.samples = VK_SAMPLE_COUNT_1_BIT;
  ci.tiling = VK_IMAGE_TILING_OPTIMAL;
  ci.usage = kExternalUsage;
  ci.sharingMode = VK_SHARING_MODE_EXCLUSIVE;
  ci.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED;
  VkImage newImage = VK_NULL_HANDLE;
  VkResult r = vkCreateImage(device_, &ci, nullptr, &newImage);
  if (r != VK_SUCCESS) {
    LOGW("import image create failed: %d", (int)r);
    return false;
  }

  VkImportAndroidHardwareBufferInfoANDROID importInfo{
      VK_STRUCTURE_TYPE_IMPORT_ANDROID_HARDWARE_BUFFER_INFO_ANDROID};
  importInfo.buffer = buffer;
  VkMemoryDedicatedAllocateInfo dedicated{VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO};
  dedicated.image = newImage;
  dedicated.pNext = &importInfo;

  uint32_t memType = findMemoryType(physical_, props.memoryTypeBits,
                                    VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
  if (memType == UINT32_MAX) {
    for (uint32_t i = 0; i < 32; ++i) {
      if (props.memoryTypeBits & (1u << i)) {
        memType = i;
        break;
      }
    }
  }
  if (!loggedUpload_) {
    loggedUpload_ = true;
    LOGI("AHB import: %ux%u fmt=%u usage=0x%llx getProps=%d extFmt=%d propsFmt=%d "
         "allocSize=%llu memType=%u id=%llu",
         desc.width, desc.height, desc.format, (unsigned long long)desc.usage,
         (int)propRes, (int)extFormat, (int)fmtProps.format,
         (unsigned long long)props.allocationSize, memType, (unsigned long long)bufferId);
  }
  if (memType == UINT32_MAX) {
    vkDestroyImage(device_, newImage, nullptr);
    return false;
  }
  VkMemoryAllocateInfo ai{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
  ai.pNext = &dedicated;
  ai.allocationSize = props.allocationSize;
  ai.memoryTypeIndex = memType;
  VkDeviceMemory newMem = VK_NULL_HANDLE;
  r = vkAllocateMemory(device_, &ai, nullptr, &newMem);
  if (r != VK_SUCCESS) {
    LOGW("import memory allocate failed: %d", (int)r);
    vkDestroyImage(device_, newImage, nullptr);
    return false;
  }
  r = vkBindImageMemory(device_, newImage, newMem, 0);
  if (r != VK_SUCCESS) {
    vkFreeMemory(device_, newMem, nullptr);
    vkDestroyImage(device_, newImage, nullptr);
    return false;
  }

  VkImageViewCreateInfo vi{VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO};
  vi.image = newImage;
  vi.viewType = VK_IMAGE_VIEW_TYPE_2D;
  vi.format = extFormat;
  vi.components = {VK_COMPONENT_SWIZZLE_IDENTITY, VK_COMPONENT_SWIZZLE_IDENTITY,
                   VK_COMPONENT_SWIZZLE_IDENTITY, VK_COMPONENT_SWIZZLE_IDENTITY};
  vi.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1};
  VkImageView newView = VK_NULL_HANDLE;
  r = vkCreateImageView(device_, &vi, nullptr, &newView);
  if (r != VK_SUCCESS) {
    LOGW("import image view create failed: %d", (int)r);
    vkFreeMemory(device_, newMem, nullptr);
    vkDestroyImage(device_, newImage, nullptr);
    return false;
  }

  out->image = newImage;
  out->view = newView;
  out->mem = newMem;
  out->format = extFormat;
  if (bufferId != 0) {
    int pick = -1;
    uint64_t oldest = UINT64_MAX;
    for (int i = 0; i < kImportCacheSize; ++i) {
      if (importCache_[i].image == VK_NULL_HANDLE) {
        pick = i;
        break;
      }
      if (importCache_[i].lastUse < oldest) {
        oldest = importCache_[i].lastUse;
        pick = i;
      }
    }
    ImportedAhb& e = importCache_[pick];
    if (e.image != VK_NULL_HANDLE) {
      if (e.view != VK_NULL_HANDLE) vkDestroyImageView(device_, e.view, nullptr);
      vkDestroyImage(device_, e.image, nullptr);
      vkFreeMemory(device_, e.mem, nullptr);
    }
    e = ImportedAhb{};
    e.id = bufferId;
    e.image = newImage;
    e.view = newView;
    e.mem = newMem;
    e.format = extFormat;
    e.width = desc.width;
    e.height = desc.height;
    e.lastUse = ++importTick_;
    out->cached = true;
    out->cacheIdx = pick;
  }
  return true;
}

void VulkanRenderer::destroyAhbImport(const AhbImport& imp) {
  if (imp.cached || imp.image == VK_NULL_HANDLE) return;
  std::lock_guard<std::recursive_mutex> lk(submitMu_);
  if (imp.view != VK_NULL_HANDLE) vkDestroyImageView(device_, imp.view, nullptr);
  vkDestroyImage(device_, imp.image, nullptr);
  vkFreeMemory(device_, imp.mem, nullptr);
}

void VulkanRenderer::closeAhbImage(JNIEnv* env, jobject globalRef) {
  if (globalRef == nullptr) return;
  if (env != nullptr && imageCloseMid_ != nullptr) {
    env->CallVoidMethod(globalRef, imageCloseMid_);
    if (env->ExceptionCheck()) env->ExceptionClear();
  }
  if (env != nullptr) env->DeleteGlobalRef(globalRef);
}

bool VulkanRenderer::uploadFrame(AHardwareBuffer* buffer, int slot, bool* workUploaded) {
  if (workUploaded) *workUploaded = false;
  AHardwareBuffer_Desc desc{};
  AHardwareBuffer_describe(buffer, &desc);
  if (desc.width != inputW_ || desc.height != inputH_) {
    if (!warnedFormat_) {
      warnedFormat_ = true;
      LOGW("AHB size %ux%u != render size %ux%u, dropping", desc.width, desc.height, inputW_,
           inputH_);
    }
    return false;
  }
  // ImageReader created as RGBA_8888 hands out R8G8B8X8_UNORM (format 2) on
  // some devices/producers (the alpha byte is ignored by the producer).
  // Vulkan maps both to R8G8B8A8_UNORM, so accept either.
  if (desc.format != AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM &&
      desc.format != AHARDWAREBUFFER_FORMAT_R8G8B8X8_UNORM) {
    if (!warnedFormat_) {
      warnedFormat_ = true;
      LOGW("unsupported AHB format %u, dropping", desc.format);
    }
    return false;
  }

  AhbImport imp{};
  if (!importAhb(buffer, desc, &imp)) return false;
  const VkImage extImage = imp.image;
  const VkFormat extFormat = imp.format;

  VkCommandBuffer cb = cmdUpload_;
  const bool wantWork = interpEnabled_.load(std::memory_order_relaxed) &&
                        zfgReady_.load(std::memory_order_relaxed) &&
                        !fullSize_.load(std::memory_order_relaxed);
  const bool doReadback =
      !readbackTried_ && extFormat == VK_FORMAT_R8G8B8A8_UNORM && desc.width >= 4 &&
      desc.height >= 4;
  {
  std::lock_guard<std::recursive_mutex> recLk(submitMu_);
  vkResetCommandBuffer(cb, 0);
  VkCommandBufferBeginInfo bi{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
  bi.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
  vkBeginCommandBuffer(cb, &bi);

  cmdImageBarrier(cb, extImage, VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                  0, VK_ACCESS_TRANSFER_READ_BIT, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT,
                  VK_PIPELINE_STAGE_TRANSFER_BIT);
  cmdImageBarrier(cb, inputs_[slot].image, inputLayouts_[slot],
                  VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, VK_ACCESS_SHADER_READ_BIT,
                  VK_ACCESS_TRANSFER_WRITE_BIT,
                  VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT |
                      VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
                  VK_PIPELINE_STAGE_TRANSFER_BIT);

  if (extFormat == kInputFormat) {
    VkImageCopy region{};
    region.srcSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1};
    region.dstSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1};
    region.extent = {desc.width, desc.height, 1};
    vkCmdCopyImage(cb, extImage, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, inputs_[slot].image,
                   VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &region);
  } else {
    VkImageBlit region{};
    region.srcSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1};
    region.dstSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1};
    region.srcOffsets[1] = {(int32_t)desc.width, (int32_t)desc.height, 1};
    region.dstOffsets[1] = {(int32_t)desc.width, (int32_t)desc.height, 1};
    vkCmdBlitImage(cb, extImage, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, inputs_[slot].image,
                   VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &region, VK_FILTER_NEAREST);
  }
  if (wantWork) {
    // Half-size interpolation canvas: keep the real frame full-res for
    // presentation, but feed ZeroFG a half-res copy so its optical-flow /
    // synthesis passes run at 1/4 the pixels.
    cmdImageBarrier(cb, workInputs_[slot].image, workLayouts_[slot],
                    VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 0, VK_ACCESS_TRANSFER_WRITE_BIT,
                    VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT);
    VkImageBlit wb{};
    wb.srcSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1};
    wb.dstSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1};
    wb.srcOffsets[1] = {(int32_t)desc.width, (int32_t)desc.height, 1};
    wb.dstOffsets[1] = {(int32_t)workW_, (int32_t)workH_, 1};
    vkCmdBlitImage(cb, extImage, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                   workInputs_[slot].image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &wb,
                   linearFilter_ ? VK_FILTER_LINEAR : VK_FILTER_NEAREST);
  }
  if (doReadback) {
    VkBufferImageCopy reg{};
    reg.imageSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1};
    reg.imageOffset = {(int32_t)(desc.width / 2) - 2, (int32_t)(desc.height / 2) - 2, 0};
    reg.imageExtent = {4, 4, 1};
    vkCmdCopyImageToBuffer(cb, extImage, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                           readbackBuf_, 1, &reg);
  }
  cmdImageBarrier(cb, inputs_[slot].image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                  VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, VK_ACCESS_TRANSFER_WRITE_BIT,
                  VK_ACCESS_SHADER_READ_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT,
                  VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT);
  if (wantWork) {
    cmdImageBarrier(cb, workInputs_[slot].image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                    VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, VK_ACCESS_TRANSFER_WRITE_BIT,
                    VK_ACCESS_SHADER_READ_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT,
                    VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT);
  }
  vkEndCommandBuffer(cb);
  }  // recLk released: the GPU copy now overlaps the render thread's work

  bool ok = submitAndWait(cb, fenceUpload_);
  if (ok && doReadback) {
    readbackTried_ = true;
    void* mapped = nullptr;
    if (vkMapMemory(device_, readbackMem_, 0, 16 * 4, 0, &mapped) == VK_SUCCESS) {
      const uint8_t* px = static_cast<const uint8_t*>(mapped);
      int sr = 0, sg = 0, sb = 0, sa = 0;
      for (int i = 0; i < 16; ++i) {
        sr += px[i * 4 + 0];
        sg += px[i * 4 + 1];
        sb += px[i * 4 + 2];
        sa += px[i * 4 + 3];
      }
      LOGI("readback center 4x4 avg RGBA=%d,%d,%d,%d", sr / 16, sg / 16, sb / 16, sa / 16);
      vkUnmapMemory(device_, readbackMem_);
    } else {
      LOGW("readback map failed");
    }
  }
  if (!imp.cached) destroyAhbImport(imp);
  if (ok) {
    inputLayouts_[slot] = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
    if (wantWork) {
      workLayouts_[slot] = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
      if (workUploaded) *workUploaded = true;
    }
  }
  return ok;
}

// 1.0.17 zero-copy path: the AHB external image is sampled directly by the
// present shader; only the half-size interpolation input (when needWork) is
// blitted from the AHB. Both image transitions happen in the same submit.
bool VulkanRenderer::prepareAhbFrame(const Frame& f, int slot, bool needWork) {
  if (f.extImage == VK_NULL_HANDLE) return false;
  {
    std::lock_guard<std::recursive_mutex> recLk(submitMu_);
    VkCommandBuffer cb = cmdWork_;
    vkResetCommandBuffer(cb, 0);
    VkCommandBufferBeginInfo bi{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
    bi.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
    vkBeginCommandBuffer(cb, &bi);
    cmdImageBarrier(cb, f.extImage, VK_IMAGE_LAYOUT_UNDEFINED,
                    VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, 0, VK_ACCESS_TRANSFER_READ_BIT,
                    VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT);
    if (needWork) {
      cmdImageBarrier(cb, workInputs_[slot].image, workLayouts_[slot],
                      VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 0,
                      VK_ACCESS_TRANSFER_WRITE_BIT, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT,
                      VK_PIPELINE_STAGE_TRANSFER_BIT);
      VkImageBlit wb{};
      wb.srcSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1};
      wb.dstSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1};
      wb.srcOffsets[1] = {(int32_t)inputW_, (int32_t)inputH_, 1};
      wb.dstOffsets[1] = {(int32_t)workW_, (int32_t)workH_, 1};
      vkCmdBlitImage(cb, f.extImage, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                     workInputs_[slot].image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &wb,
                     linearFilter_ ? VK_FILTER_LINEAR : VK_FILTER_NEAREST);
      cmdImageBarrier(cb, workInputs_[slot].image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                      VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
                      VK_ACCESS_TRANSFER_WRITE_BIT, VK_ACCESS_SHADER_READ_BIT,
                      VK_PIPELINE_STAGE_TRANSFER_BIT,
                      VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT |
                          VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT);
    }
    cmdImageBarrier(cb, f.extImage, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                    VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
                    VK_ACCESS_TRANSFER_READ_BIT, VK_ACCESS_SHADER_READ_BIT,
                    VK_PIPELINE_STAGE_TRANSFER_BIT,
                    VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT |
                        VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT);
    vkEndCommandBuffer(cb);
  }
  const bool ok = submitAndWait(cmdWork_, fenceWork_);
  if (ok && needWork) workLayouts_[slot] = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
  return ok;
}

bool VulkanRenderer::ensureZeroFgMode(bool fullMode) {
  if (!zeroFg_) return false;
  if (zfgFull_ == fullMode) return true;
  const uint32_t w = fullMode ? inputW_ : workW_;
  const uint32_t h = fullMode ? inputH_ : workH_;
  std::lock_guard<std::recursive_mutex> lk(submitMu_);
  VkResult ir = vkDeviceWaitIdle(device_);
  if (ir != VK_SUCCESS) {
    LOGW("vkDeviceWaitIdle before ZeroFG Resize failed: %d", (int)ir);
    return false;
  }
  zerofg::Status st = zeroFg_->Resize(w, h, kInputFormat, kOutputFormat);
  if (st != zerofg::Status::kSuccess) {
    LOGW("ZeroFG Resize(%ux%u, %s) failed: %d", w, h, fullMode ? "full" : "half", (int)st);
    return false;
  }
  zfgFull_ = fullMode;
  LOGI("ZeroFG work mode: %s %ux%u", fullMode ? "full" : "half", w, h);
  return true;
}

bool VulkanRenderer::generateMidpoint(int prevSlot, int curSlot, bool fullMode) {
  if (!zeroFg_) return false;
  if (!ensureZeroFgMode(fullMode)) return false;
  ImageBundle& outGen = fullMode ? genFull_ : genHalf_;
  ImageBundle& inPrev = fullMode ? inputs_[prevSlot] : workInputs_[prevSlot];
  ImageBundle& inCur = fullMode ? inputs_[curSlot] : workInputs_[curSlot];
  const uint32_t gw = fullMode ? inputW_ : workW_;
  const uint32_t gh = fullMode ? inputH_ : workH_;
  VkCommandBuffer cb = cmd_;
  {
  std::lock_guard<std::recursive_mutex> recLk(submitMu_);
  vkResetCommandBuffer(cb, 0);
  VkCommandBufferBeginInfo bi{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
  bi.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
  vkBeginCommandBuffer(cb, &bi);

  // The generated image was last read by the fragment shader (previous
  // presentation); hand it to ZeroFG in GENERAL, like the desktop demo.
  cmdImageBarrier(cb, outGen.image, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
                  VK_IMAGE_LAYOUT_GENERAL, VK_ACCESS_SHADER_READ_BIT,
                  VK_ACCESS_SHADER_WRITE_BIT, VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
                  VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT);

  zerofg::Image previous{};
  previous.image = inPrev.image;
  previous.view = inPrev.view;
  previous.layout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
  previous.format = kInputFormat;
  previous.width = gw;
  previous.height = gh;
  previous.usage = kInputUsage;
  previous.tiling = VK_IMAGE_TILING_OPTIMAL;
  previous.view_type = VK_IMAGE_VIEW_TYPE_2D;
  previous.creation_facts_known = true;
  previous.sequence = prevSeq_;

  zerofg::Image current = previous;
  current.image = inCur.image;
  current.view = inCur.view;
  current.usage = kInputUsage;
  current.sequence = seqCounter_;

  zerofg::Image output{};
  output.image = outGen.image;
  output.view = outGen.view;
  output.layout = VK_IMAGE_LAYOUT_GENERAL;
  output.format = kOutputFormat;
  output.width = gw;
  output.height = gh;
  output.usage = kOutputUsage;
  output.tiling = VK_IMAGE_TILING_OPTIMAL;
  output.view_type = VK_IMAGE_VIEW_TYPE_2D;
  output.creation_facts_known = true;

  zerofg::Status st =
      zeroFg_->Interpolate(cb, zfgCtx_++ % 3, previous, current, 0.5f, output);
  if (st != zerofg::Status::kSuccess) {
    vkEndCommandBuffer(cb);
    if (!warnedZfg_) {
      warnedZfg_ = true;
      LOGW("ZeroFG Interpolate failed: %d", (int)st);
    }
    return false;
  }
  // ZeroFG leaves the output in the declared layout (GENERAL); the present
  // pass samples it as SHADER_READ_ONLY_OPTIMAL.
  cmdImageBarrier(cb, outGen.image, VK_IMAGE_LAYOUT_GENERAL,
                  VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
                  VK_ACCESS_SHADER_WRITE_BIT, VK_ACCESS_SHADER_READ_BIT,
                  VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
                  VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT);
  vkEndCommandBuffer(cb);
  }  // recLk released: wait for the GPU fence outside the lock
  return submitAndWait(cb, fence_);
}

bool VulkanRenderer::presentImage(int descSetIndex, VkImage sourceImage,
                                  VkImageLayout sourceLayout, VkImageView overrideView) {
  (void)sourceImage;
  (void)sourceLayout;
  if (swapchain_ == VK_NULL_HANDLE) return false;
  // Serialise every host-side driver call with the producer thread (recursive:
  // recreateSwapchain() takes the same lock).
  std::lock_guard<std::recursive_mutex> lk(submitMu_);
  if (overrideView != VK_NULL_HANDLE) {
    VkDescriptorImageInfo di{};
    di.sampler = sampler_;
    di.imageView = overrideView;
    di.imageLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
    VkWriteDescriptorSet w{VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
    w.dstSet = descSets_[descSetIndex];
    w.dstBinding = 0;
    w.descriptorCount = 1;
    w.descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
    w.pImageInfo = &di;
    vkUpdateDescriptorSets(device_, 1, &w, 0, nullptr);
  }

  uint32_t imageIndex = 0;
  VkResult ar = vkAcquireNextImageKHR(device_, swapchain_, 1000ULL * 1000 * 1000,
                                      semAvailable_, VK_NULL_HANDLE, &imageIndex);
  if (ar == VK_ERROR_OUT_OF_DATE_KHR || ar == VK_SUBOPTIMAL_KHR) {
    if (!recreateSwapchain()) return false;
    ar = vkAcquireNextImageKHR(device_, swapchain_, 1000ULL * 1000 * 1000, semAvailable_,
                               VK_NULL_HANDLE, &imageIndex);
  }
  if (ar != VK_SUCCESS && ar != VK_SUBOPTIMAL_KHR) {
    if (ar != VK_TIMEOUT) LOGW("vkAcquireNextImageKHR: %d", (int)ar);
    return false;
  }

  VkCommandBuffer cb = cmd_;
  vkResetCommandBuffer(cb, 0);
  VkCommandBufferBeginInfo bi{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
  bi.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
  vkBeginCommandBuffer(cb, &bi);

  cmdImageBarrier(cb, swapImages_[imageIndex], VK_IMAGE_LAYOUT_UNDEFINED,
                  VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, 0,
                  VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT,
                  VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT);

  VkRenderingAttachmentInfo color{VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO};
  color.imageView = swapViews_[imageIndex];
  color.imageLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
  color.loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR;
  color.storeOp = VK_ATTACHMENT_STORE_OP_STORE;
  color.clearValue = {{{0.0f, 0.0f, 0.0f, 1.0f}}};

  VkRenderingInfo ri{VK_STRUCTURE_TYPE_RENDERING_INFO};
  ri.renderArea = {{0, 0}, swapExtent_};
  ri.layerCount = 1;
  ri.colorAttachmentCount = 1;
  ri.pColorAttachments = &color;
  pCmdBeginRendering(cb, &ri);

  VkViewport vp{0.0f, 0.0f, (float)swapExtent_.width, (float)swapExtent_.height, 0.0f, 1.0f};
  VkRect2D sc{{0, 0}, swapExtent_};
  vkCmdSetViewport(cb, 0, 1, &vp);
  vkCmdSetScissor(cb, 0, 1, &sc);
  vkCmdBindPipeline(cb, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline_);
  float pc[2] = {(float)swapExtent_.width, (float)swapExtent_.height};
  vkCmdPushConstants(cb, pipelineLayout_, VK_SHADER_STAGE_FRAGMENT_BIT, 0, sizeof(pc), pc);
  vkCmdBindDescriptorSets(cb, VK_PIPELINE_BIND_POINT_GRAPHICS, pipelineLayout_, 0, 1,
                          &descSets_[descSetIndex], 0, nullptr);
  vkCmdDraw(cb, 3, 1, 0, 0);
  if (subtitleLayerActive_ && subtitleUploaded_ && subPipeline_ != VK_NULL_HANDLE) {
    vkCmdBindPipeline(cb, VK_PIPELINE_BIND_POINT_GRAPHICS, subPipeline_);
    vkCmdBindDescriptorSets(cb, VK_PIPELINE_BIND_POINT_GRAPHICS, pipelineLayout_, 0, 1,
                            &descSets_[kSubDesc], 0, nullptr);
    vkCmdDraw(cb, 3, 1, 0, 0);
  }
  pCmdEndRendering(cb);

  cmdImageBarrier(cb, swapImages_[imageIndex], VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
                  VK_IMAGE_LAYOUT_PRESENT_SRC_KHR, VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT, 0,
                  VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
                  VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT);
  vkEndCommandBuffer(cb);

  VkPipelineStageFlags waitStage = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT;
  VkSubmitInfo si{VK_STRUCTURE_TYPE_SUBMIT_INFO};
  si.waitSemaphoreCount = 1;
  si.pWaitSemaphores = &semAvailable_;
  si.pWaitDstStageMask = &waitStage;
  si.commandBufferCount = 1;
  si.pCommandBuffers = &cb;
  si.signalSemaphoreCount = 1;
  si.pSignalSemaphores = &semFinished_[imageIndex];
  {
    std::lock_guard<std::recursive_mutex> lk(submitMu_);
    vkResetFences(device_, 1, &fence_);
    VkResult sr = vkQueueSubmit(queue_, 1, &si, fence_);
    if (sr != VK_SUCCESS) {
      LOGW("present submit failed: %d", (int)sr);
      return false;
    }
  }
  VkPresentInfoKHR pi{VK_STRUCTURE_TYPE_PRESENT_INFO_KHR};
  pi.waitSemaphoreCount = 1;
  pi.pWaitSemaphores = &semFinished_[imageIndex];
  pi.swapchainCount = 1;
  pi.pSwapchains = &swapchain_;
  pi.pImageIndices = &imageIndex;
  VkResult pr;
  {
    std::lock_guard<std::recursive_mutex> lk(submitMu_);
    pr = vkQueuePresentKHR(queue_, &pi);
  }
  // 1.0.13: hand the frame to the compositor queue *before* waiting for the
  // GPU draw to finish (semFinished_ already orders display after the draw).
  // Waiting first could miss a vsync boundary by the draw time.  The wait is
  // still done before returning so cmd_ / fence_ / gen_ are safe to reuse.
  VkResult wr = vkWaitForFences(device_, 1, &fence_, VK_TRUE, 1000ULL * 1000 * 1000);
  if (!loggedPresent_) {
    loggedPresent_ = true;
    LOGI("first present: result=%d swap=%ux%u image=%u", (int)pr, swapExtent_.width,
         swapExtent_.height, imageIndex);
  }
  if (wr != VK_SUCCESS) {
    LOGW("present fence wait: %d", (int)wr);
    return false;
  }
  if (pr == VK_ERROR_OUT_OF_DATE_KHR) {
    recreateSwapchain();
    return false;
  }
  return pr == VK_SUCCESS || pr == VK_SUBOPTIMAL_KHR;
}

bool VulkanRenderer::recreateSwapchain() {
  if (device_ == VK_NULL_HANDLE) return false;
  std::lock_guard<std::recursive_mutex> lk(submitMu_);
  vkDeviceWaitIdle(device_);
  destroySwapchainResources();
  if (!createSwapchainResources()) {
    LOGE("swapchain recreation failed");
    return false;
  }
  return true;
}

void VulkanRenderer::sleepInterruptible(double ns) {
  if (ns <= 0) return;
  auto deadline = std::chrono::steady_clock::now() +
                  std::chrono::nanoseconds((int64_t)ns);
  while (!stop_.load()) {
    auto now = std::chrono::steady_clock::now();
    if (now >= deadline) break;
    auto leftUs = std::chrono::duration_cast<std::chrono::microseconds>(deadline - now).count();
    auto chunk = std::min<int64_t>(leftUs, 2000);
    if (chunk > 0) std::this_thread::sleep_for(std::chrono::microseconds(chunk));
  }
}

void VulkanRenderer::maybeUpdateStats() {
  auto now = std::chrono::steady_clock::now();
  double dt = std::chrono::duration<double>(now - statsWindowStart_).count();
  if (dt < 0.5) return;
  uint64_t a = arrivals_.exchange(0);
  uint64_t p = presents_.exchange(0);
  srcFps_.store((float)(a / dt));
  outFps_.store((float)(p / dt));
  if (p == 0) liveLatMs_.store(0.f);  // paused / no output: show "--" in the badge
  statsWindowStart_ = now;
}

void VulkanRenderer::resetChain() {
  if (prevSlot_ >= 0) {
    slotBusy_[prevSlot_].store(false);
    prevSlot_ = -1;
  }
  prevSeq_ = 0;
  prevWorkReady_ = false;
  prevFullReady_ = false;
}

void VulkanRenderer::flushLatency(bool interp) {
  const double ms = 1e-6;
  if (latRealN_ > 0) {
    if (interp) {
      LOGI("LAT[interp] n=%llu | arrive->present ret: gen avg %.1f max %.1f ms, real avg %.1f max %.1f ms | zeroFG gen avg %.1f max %.1f ms (n=%llu) | present(gen) avg %.1f ms, present(real) avg %.1f max %.1f ms | upload avg %.1f ms | wait avg %.1f ms | gap avg %.1f ms | skip=%llu",
           (unsigned long long)latRealN_, latLatGen_.avg(), latLatGen_.maxMs, latLatReal_.avg(),
           latLatReal_.maxMs, latGen_.avg(), latGen_.maxMs, (unsigned long long)latGen_.n,
           latPresGen_.avg(), latPresReal_.avg(), latPresReal_.maxMs, latUpload_.avg(),
           latQueue_.avg(), latSleep_.avg(), (unsigned long long)latSkipN_);
    } else {
      LOGI("LAT[off] n=%llu | arrive->present ret: real avg %.1f max %.1f ms | present(real) avg %.1f max %.1f ms | upload avg %.1f ms | wait avg %.1f ms",
           (unsigned long long)latRealN_, latLatReal_.avg(), latLatReal_.maxMs,
           latPresReal_.avg(), latPresReal_.maxMs, latUpload_.avg(), latQueue_.avg());
    }
  }
  latUpload_.reset();
  latQueue_.reset();
  latGen_.reset();
  latPresGen_.reset();
  latPresReal_.reset();
  latSleep_.reset();
  latLatGen_.reset();
  latLatReal_.reset();
  latRealN_ = 0;
  latSkipN_ = 0;
}

void VulkanRenderer::noteLatencyFrame(bool interp) {
  if (!latModeSet_) {
    latMode_ = interp;
    latModeSet_ = true;
  } else if (latMode_ != interp) {
    flushLatency(latMode_);
    latMode_ = interp;
  }
  if (++latRealN_ >= 120) flushLatency(interp);
}

void VulkanRenderer::closeFrameImage(const Frame& f) {
  if (f.jImage != nullptr) closeAhbImage(renderEnv_, f.jImage);
}

void VulkanRenderer::processFrame(const Frame& f) {
  const int curSlot = f.slot;
  const int64_t tsNs = f.tsNs;
  const int64_t arriveNs = f.arriveNs;
  int64_t uploadNs = f.uploadNs;
  const double mediaTimeSec = f.mediaTimeSec;
  const bool zeroCopy = f.zeroCopy;
  const double msPerNs = 1e-6;
  // Live real-frame latency (arrive -> present return) for the on-screen badge.
  auto noteLiveLat = [&](int64_t tPresentNs) {
    if (arriveNs <= 0) return;
    float ms = (float)((double)(tPresentNs - arriveNs) * msPerNs);
    float prev = liveLatMs_.load(std::memory_order_relaxed);
    float next = prev <= 0.0f ? ms : prev + 0.12f * (ms - prev);
    liveLatMs_.store(next, std::memory_order_relaxed);
  };
  // Measure the real inter-frame interval from mpv's delivery pace.
  if (lastTsNs_ != 0) {
    int64_t d = tsNs - lastTsNs_;
    if (d > 300LL * 1000 * 1000) {
      // Pause / seek / big stall: restart the interpolation chain.
      resetChain();
    } else if (d > 1000LL * 1000) {
      double clamped = (double)d;
      if (clamped > 100.0 * 1000 * 1000) clamped = 100.0 * 1000 * 1000;
      intervalNs_ = intervalNs_ * 0.85 + clamped * 0.15;
    }
  }
  lastTsNs_ = tsNs;

  bool interpOn = interpEnabled_.load() && zfgReady_.load();
  if (interpOn != lastInterpOn_) {
    lastInterpOn_ = interpOn;
    resetChain();
  }
  if (producerDropped_.exchange(false)) resetChain();

  // Runtime work-canvas mode: default half-size, switchable to full-size.
  // ZeroFG must be Resize()d to the exact input/output dimensions, so changing
  // mode drains the GPU, resizes ZeroFG, and restarts the pair chain. The
  // full-size option only applies while interpolation is on; with it off the
  // pipeline stays on the fast zero-copy path.
  const bool wantFull = interpOn && fullSize_.load(std::memory_order_relaxed);
  if (interpOn && wantFull != zfgFull_) {
    if (!(zfgModeFailed_ && zfgFailedWanted_ == wantFull)) {
      if (ensureZeroFgMode(wantFull)) {
        zfgModeFailed_ = false;
        resetChain();
        latGen_.reset();
        latSkipN_ = 0;
        LOGI("interp work canvas -> %s (%ux%u)", wantFull ? "full" : "half",
             wantFull ? inputW_ : workW_, wantFull ? inputH_ : workH_);
      } else {
        zfgModeFailed_ = true;
        zfgFailedWanted_ = wantFull;
      }
    }
  } else if (zfgModeFailed_ && wantFull == zfgFull_) {
    zfgModeFailed_ = false;
  }
  const bool modeReady = (zfgFull_ == wantFull);

  bool curWorkReady = f.workUploaded;
  bool curFullReady = f.fullCopied;
  if (zeroCopy) {
    // Sample the AHB directly. In half mode we still need the small work
    // canvas for ZeroFG, but the full-size copy is gone entirely.
    const bool needWork = !zfgFull_ && interpOn;
    if (prepareAhbFrame(f, curSlot, needWork)) {
      uploadNs = steadyNowNs();
      if (needWork) curWorkReady = true;
      if (!loggedZeroCopy_) {
        loggedZeroCopy_ = true;
        LOGI("zero-copy AHB upload active: real frame sampled directly; half work %ux%u",
             workW_, workH_);
      }
    } else {
      LOGW("zero-copy AHB prepare failed");
    }
  }
  const int64_t tProcNs = steadyNowNs();
  if (arriveNs > 0) {
    latUpload_.add((double)(uploadNs - arriveNs) * msPerNs);
    latQueue_.add((double)(tProcNs - uploadNs) * msPerNs);
    if (uploadNs > arriveNs) {
      upEstMs_ += 0.15 * ((double)(uploadNs - arriveNs) * msPerNs - upEstMs_);
    }
  }
  const bool pairOk = zfgFull_ ? (prevFullReady_ && curFullReady)
                               : (prevWorkReady_ && curWorkReady);

  uint64_t curSeq = seqCounter_++;
  const int realDesc = zeroCopy ? kAhbDesc : curSlot;
  const VkImage realImage = zeroCopy ? f.extImage : inputs_[curSlot].image;
  const VkImageView realView = zeroCopy ? f.extView : VK_NULL_HANDLE;

  if (interpOn && prevSlot_ >= 0 && prevSlot_ != curSlot && !pairOk) {
    latSkipN_ += 1;  // mode just switched or half-res inputs not ready for this pair
  }
  if (interpOn && prevSlot_ >= 0 && prevSlot_ != curSlot && modeReady && pairOk) {
    // ---- 1.0.13 deadline scheduler --------------------------------------
    // Uniform ~2x output: G(n-1,n) first, then the real frame R_n half a
    // source period after G's submission, both anchored to this frame's
    // arrival time A.  R has a hard latency cap: if generation is late or
    // spikes past the budget, G is skipped and R is presented immediately.
    // Real frames never wait for interpolation.
    const double P = intervalNs_;
    const int64_t A = arriveNs > 0 ? arriveNs : tProcNs;
    // Real-frame latency budget. The upload estimate is clamped: a cold start
    // can make the first uploads slow, and letting that inflate the budget
    // snowballs the backlog (~100 ms latency for the first ~30 s on some
    // devices). With the clamp a late pair just skips interpolation (R goes
    // out immediately) until the pipeline has caught up again.
    const double upBudgetMs = std::min(upEstMs_, 10.0);
    double capNs = P * 0.5 + (upBudgetMs + genEstMs_) * 1e6 + 14.0 * 1e6;
    if (capNs < P) capNs = P;
    const int64_t tNow = steadyNowNs();
    const double presGenEstNs = 3.0 * 1e6;
    const double presRealEstNs = 5.0 * 1e6;
    const double tailNs = P * 0.5 + presGenEstNs + presRealEstNs;
    const double genAvailableNs = (double)(A + (int64_t)capNs - tNow) - tailNs;
    bool genOk = false;
    if (genAvailableNs >= genEstMs_ * 0.6e6) {
      const int64_t tG0 = steadyNowNs();
      genOk = generateMidpoint(prevSlot_, curSlot, zfgFull_);
      const int64_t tG1 = steadyNowNs();
      if (genOk) {
        const double genMs = (double)(tG1 - tG0) * msPerNs;
        genEstMs_ += 0.15 * (genMs - genEstMs_);
        const bool fits =
            (double)(tG1 + (int64_t)(tailNs)) <= (double)(A + (int64_t)capNs);
        if (fits) {
          latGen_.add(genMs);
          const int64_t tP0 = steadyNowNs();
          const bool genFullMode = zfgFull_;
          const int genDescSet = genFullMode ? kGenDescSetFull : kGenDescSetHalf;
          const VkImage genImage = genFullMode ? genFull_.image : genHalf_.image;
          const bool genPresented =
              presentImage(genDescSet, genImage, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL);
          const int64_t tP1 = steadyNowNs();
          if (genPresented) {
            presents_.fetch_add(1, std::memory_order_relaxed);
            latPresGen_.add((double)(tP1 - tP0) * msPerNs);
            if (arriveNs > 0) latLatGen_.add((double)(tP1 - arriveNs) * msPerNs);
          }
          // Real frame goes out exactly half a source period after G's
          // submission, then we idle until the next arrival (no drift).
          const int64_t targetR = tP0 + (int64_t)(P * 0.5);
          const int64_t tS0 = steadyNowNs();
          // The generated midpoint above still samples the previous real
          // frame's subtitle texture. Switch to this frame's subtitle only now,
          // on the real source frame, and hide the render/upload in the slack
          // before R's present deadline.
          updateSubtitle(mediaTimeSec);
          const int64_t tS1 = steadyNowNs();
          if (targetR > tS1) sleepInterruptible((double)(targetR - tS1));
          latSleep_.add((double)(steadyNowNs() - tS0) * msPerNs);
          const int64_t tP2 = steadyNowNs();
          const bool realPresented =
              presentImage(realDesc, realImage, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, realView);
          const int64_t tP3 = steadyNowNs();
          if (realPresented) {
            presents_.fetch_add(1, std::memory_order_relaxed);
            latPresReal_.add((double)(tP3 - tP2) * msPerNs);
            if (arriveNs > 0) latLatReal_.add((double)(tP3 - arriveNs) * msPerNs);
            noteLiveLat(tP3);
          }
          closeFrameImage(f);
          slotBusy_[prevSlot_].store(false);
          prevSlot_ = curSlot;
          prevSeq_ = curSeq;
          prevWorkReady_ = curWorkReady;
          prevFullReady_ = curFullReady;
          if (arriveNs > 0) noteLatencyFrame(true);
          return;
        }
        latSkipN_ += 1;  // generated but would push R past its cap: drop it
      } else {
        latGen_.reset();  // do not mix a failed generation attempt into the window
      }
    } else {
      latSkipN_ += 1;  // frame already late (queue/gen): do not even generate
    }
    // Fall through: present the real frame immediately.
  }

  updateSubtitle(mediaTimeSec);
  const int64_t tP0 = steadyNowNs();
  const bool realPresented =
      presentImage(realDesc, realImage, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, realView);
  const int64_t tP1 = steadyNowNs();
  if (realPresented) {
    presents_.fetch_add(1, std::memory_order_relaxed);
    latPresReal_.add((double)(tP1 - tP0) * msPerNs);
    if (arriveNs > 0) latLatReal_.add((double)(tP1 - arriveNs) * msPerNs);
    noteLiveLat(tP1);
  }
  closeFrameImage(f);
  if (prevSlot_ >= 0) slotBusy_[prevSlot_].store(false);
  prevSlot_ = curSlot;
  prevSeq_ = curSeq;
  prevWorkReady_ = curWorkReady;
  prevFullReady_ = curFullReady;
  if (arriveNs > 0) noteLatencyFrame(interpOn);
}

void VulkanRenderer::threadMain() {
  LOGI("render thread running");
  if (javaVm_ != nullptr) {
    JNIEnv* env = nullptr;
    if (javaVm_->AttachCurrentThread(&env, nullptr) == JNI_OK) renderEnv_ = env;
  }
  while (true) {
    Frame f;
    bool hasFrame = false;
    {
      std::unique_lock<std::mutex> lk(mu_);
      cv_.wait_for(lk, std::chrono::milliseconds(100), [&] {
        return stop_.load() || !pending_.empty();
      });
      if (stop_.load()) break;
      if (!pending_.empty()) {
        f = pending_.front();
        pending_.pop_front();
        hasFrame = true;
      }
    }
    if (hasFrame) processFrame(f);
    maybeUpdateStats();
  }

  {
    std::lock_guard<std::mutex> lk(mu_);
    while (!pending_.empty()) {
      const Frame old = pending_.front();
      pending_.pop_front();
      slotBusy_[old.slot].store(false);
      closeAhbImage(renderEnv_, old.jImage);
    }
  }
  if (renderEnv_ != nullptr && javaVm_ != nullptr) {
    javaVm_->DetachCurrentThread();
    renderEnv_ = nullptr;
  }
  resetChain();
  LOGI("render thread stopped");
}

void VulkanRenderer::destroyImportCache() {
  std::lock_guard<std::recursive_mutex> lk(submitMu_);
  for (auto& e : importCache_) {
    if (e.view != VK_NULL_HANDLE) vkDestroyImageView(device_, e.view, nullptr);
    if (e.image != VK_NULL_HANDLE) vkDestroyImage(device_, e.image, nullptr);
    if (e.mem != VK_NULL_HANDLE) vkFreeMemory(device_, e.mem, nullptr);
    e = ImportedAhb{};
  }
}

void VulkanRenderer::destroy() {
  stop_.store(true);
  cv_.notify_all();
  if (thread_.joinable()) thread_.join();

  if (device_ != VK_NULL_HANDLE) vkDeviceWaitIdle(device_);

  destroyImportCache();
  zeroFg_.reset();
  subtitle_.reset();
  subtitleLayerActive_ = false;
  subtitleUploaded_ = false;

  destroySwapchainResources();
  destroyFrameImages();
  if (descPool_ != VK_NULL_HANDLE) vkDestroyDescriptorPool(device_, descPool_, nullptr);
  if (sampler_ != VK_NULL_HANDLE) vkDestroySampler(device_, sampler_, nullptr);
  if (descLayout_ != VK_NULL_HANDLE) vkDestroyDescriptorSetLayout(device_, descLayout_, nullptr);
  if (pipelineLayout_ != VK_NULL_HANDLE) vkDestroyPipelineLayout(device_, pipelineLayout_, nullptr);
  if (vertModule_ != VK_NULL_HANDLE) vkDestroyShaderModule(device_, vertModule_, nullptr);
  if (fragModule_ != VK_NULL_HANDLE) vkDestroyShaderModule(device_, fragModule_, nullptr);
  if (subVertModule_ != VK_NULL_HANDLE) vkDestroyShaderModule(device_, subVertModule_, nullptr);
  if (subFragModule_ != VK_NULL_HANDLE) vkDestroyShaderModule(device_, subFragModule_, nullptr);
  if (semAvailable_ != VK_NULL_HANDLE) vkDestroySemaphore(device_, semAvailable_, nullptr);
  if (fenceWork_ != VK_NULL_HANDLE) vkDestroyFence(device_, fenceWork_, nullptr);
  if (fence_ != VK_NULL_HANDLE) vkDestroyFence(device_, fence_, nullptr);
  if (fenceUpload_ != VK_NULL_HANDLE) vkDestroyFence(device_, fenceUpload_, nullptr);
  if (readbackBuf_ != VK_NULL_HANDLE) vkDestroyBuffer(device_, readbackBuf_, nullptr);
  if (readbackMem_ != VK_NULL_HANDLE) vkFreeMemory(device_, readbackMem_, nullptr);
  if (cmdPool_ != VK_NULL_HANDLE) vkDestroyCommandPool(device_, cmdPool_, nullptr);
  if (device_ != VK_NULL_HANDLE) vkDestroyDevice(device_, nullptr);
  if (surface_ != VK_NULL_HANDLE) vkDestroySurfaceKHR(instance_, surface_, nullptr);
  if (instance_ != VK_NULL_HANDLE) vkDestroyInstance(instance_, nullptr);
  if (window_ != nullptr) ANativeWindow_release(window_);

  instance_ = VK_NULL_HANDLE;
  surface_ = VK_NULL_HANDLE;
  physical_ = VK_NULL_HANDLE;
  device_ = VK_NULL_HANDLE;
  queue_ = VK_NULL_HANDLE;
  cmdPool_ = VK_NULL_HANDLE;
  cmd_ = VK_NULL_HANDLE;
  fence_ = VK_NULL_HANDLE;
  fenceUpload_ = VK_NULL_HANDLE;
  cmdUpload_ = VK_NULL_HANDLE;
  fenceWork_ = VK_NULL_HANDLE;
  cmdWork_ = VK_NULL_HANDLE;
  semAvailable_ = VK_NULL_HANDLE;
  readbackBuf_ = VK_NULL_HANDLE;
  readbackMem_ = VK_NULL_HANDLE;
  semFinished_.clear();
  descLayout_ = VK_NULL_HANDLE;
  pipelineLayout_ = VK_NULL_HANDLE;
  vertModule_ = VK_NULL_HANDLE;
  fragModule_ = VK_NULL_HANDLE;
  subVertModule_ = VK_NULL_HANDLE;
  subFragModule_ = VK_NULL_HANDLE;
  subPipeline_ = VK_NULL_HANDLE;
  descPool_ = VK_NULL_HANDLE;
  sampler_ = VK_NULL_HANDLE;
  window_ = nullptr;
  zfgReady_.store(false);
}

}  // namespace

extern "C" JNIEXPORT jlong JNICALL
Java_io_github_jiangdongzhi4869_maku_VulkanBridge_nativeCreate(JNIEnv* env, jobject, jobject jsurface,
                                               jint width, jint height) {
  if (jsurface == nullptr) return 0;
  ANativeWindow* window = ANativeWindow_fromSurface(env, jsurface);
  if (!window) return 0;
  auto* renderer = new (std::nothrow) VulkanRenderer();
  if (!renderer) {
    ANativeWindow_release(window);
    return 0;
  }
  JavaVM* vm = nullptr;
  jmethodID closeMid = nullptr;
  if (env->GetJavaVM(&vm) == JNI_OK) {
    jclass imageCls = env->FindClass("android/media/Image");
    if (imageCls != nullptr) {
      closeMid = env->GetMethodID(imageCls, "close", "()V");
      env->DeleteLocalRef(imageCls);
      if (env->ExceptionCheck()) {
        env->ExceptionClear();
        closeMid = nullptr;
      }
    }
  }
  renderer->setJavaCallbacks(vm, closeMid);
  if (!renderer->init(window, width, height)) {
    delete renderer;  // destroy() releases window_ (init() stores it first thing)
    return 0;
  }
  return reinterpret_cast<jlong>(renderer);
}

extern "C" JNIEXPORT jboolean JNICALL
Java_io_github_jiangdongzhi4869_maku_VulkanBridge_nativeOnFrame(JNIEnv* env, jobject, jlong handle,
                                                jobject jhardwareBuffer, jlong tsNs,
                                                jobject jimage) {
  if (handle == 0 || jhardwareBuffer == nullptr || jimage == nullptr) return JNI_FALSE;
  auto* renderer = reinterpret_cast<VulkanRenderer*>(handle);
  AHardwareBuffer* buffer = AHardwareBuffer_fromHardwareBuffer(env, jhardwareBuffer);
  if (!buffer) return JNI_FALSE;
  jobject globalRef = env->NewGlobalRef(jimage);
  if (globalRef == nullptr) return JNI_FALSE;
  const bool took = renderer->onFrame(buffer, (int64_t)tsNs, globalRef, env);
  if (!took) env->DeleteGlobalRef(globalRef);
  return took ? JNI_TRUE : JNI_FALSE;
}

extern "C" JNIEXPORT jboolean JNICALL
Java_io_github_jiangdongzhi4869_maku_VulkanBridge_nativeSetInterpolation(JNIEnv*, jobject, jlong handle,
                                                         jboolean enabled) {
  if (handle == 0) return JNI_FALSE;
  auto* renderer = reinterpret_cast<VulkanRenderer*>(handle);
  return renderer->setInterpolation(enabled == JNI_TRUE) ? JNI_TRUE : JNI_FALSE;
}

extern "C" JNIEXPORT jboolean JNICALL
Java_io_github_jiangdongzhi4869_maku_VulkanBridge_nativeSetInterpolationSize(JNIEnv*, jobject, jlong handle,
                                                             jboolean fullSize) {
  if (handle == 0) return JNI_FALSE;
  auto* renderer = reinterpret_cast<VulkanRenderer*>(handle);
  return renderer->setInterpolationSize(fullSize == JNI_TRUE) ? JNI_TRUE : JNI_FALSE;
}

static std::string jniString(JNIEnv* env, jstring s) {
  if (!s) return {};
  const char* chars = env->GetStringUTFChars(s, nullptr);
  if (!chars) return {};
  std::string out(chars);
  env->ReleaseStringUTFChars(s, chars);
  return out;
}

// Video path (local file, for embedded MKV ASS extraction) or external
// subtitle path; trackTitle / trackLang / codec / assIndex describe the mpv
// subtitle track currently selected; fontsDir holds MiSans / user fonts.
extern "C" JNIEXPORT jboolean JNICALL
Java_io_github_jiangdongzhi4869_maku_VulkanBridge_nativeSetSubtitleSource(
    JNIEnv* env, jobject, jlong handle, jstring jvideoPath, jstring jexternalPath,
    jstring jtrackTitle, jstring jtrackLang, jstring jcodec, jint assIndex,
    jstring jfontsDir) {
  if (handle == 0) return JNI_FALSE;
  auto* renderer = reinterpret_cast<VulkanRenderer*>(handle);
  const std::string videoPath = jniString(env, jvideoPath);
  const std::string externalPath = jniString(env, jexternalPath);
  const std::string trackTitle = jniString(env, jtrackTitle);
  const std::string trackLang = jniString(env, jtrackLang);
  const std::string codec = jniString(env, jcodec);
  const std::string fontsDir = jniString(env, jfontsDir);
  const bool ok = renderer->setSubtitleSource(
      videoPath.c_str(), externalPath.c_str(), trackTitle.c_str(),
      trackLang.c_str(), codec.c_str(), (int)assIndex, fontsDir.c_str());
  return ok ? JNI_TRUE : JNI_FALSE;
}

extern "C" JNIEXPORT void JNICALL
Java_io_github_jiangdongzhi4869_maku_VulkanBridge_nativeSetMediaTime(JNIEnv*, jobject, jlong handle,
                                                     jdouble seconds) {
  if (handle == 0) return;
  reinterpret_cast<VulkanRenderer*>(handle)->setMediaTime((double)seconds);
}

extern "C" JNIEXPORT jboolean JNICALL
Java_io_github_jiangdongzhi4869_maku_VulkanBridge_nativeGetStats(JNIEnv* env, jobject, jlong handle,
                                                 jfloatArray out) {
  if (handle == 0 || out == nullptr || env->GetArrayLength(out) < 4) return JNI_FALSE;
  auto* renderer = reinterpret_cast<VulkanRenderer*>(handle);
  float stats[4] = {0, 0, 0, 0};
  renderer->getStats(stats);
  env->SetFloatArrayRegion(out, 0, 4, stats);
  return JNI_TRUE;
}

extern "C" JNIEXPORT void JNICALL
Java_io_github_jiangdongzhi4869_maku_VulkanBridge_nativeDestroy(JNIEnv*, jobject, jlong handle) {
  if (handle == 0) return;
  delete reinterpret_cast<VulkanRenderer*>(handle);
}

// Drains the warn/error ring buffer filled by LOGW/LOGE (renderer) and
// SLOGW/SLOGE (subtitle layer) into MakuLog on the Kotlin side.
extern "C" JNIEXPORT jobjectArray JNICALL
Java_io_github_jiangdongzhi4869_maku_VulkanBridge_nativeDrainLogs(JNIEnv* env, jobject) {
  std::vector<std::string> lines = maku_log::drain();
  jclass stringClass = env->FindClass("java/lang/String");
  if (stringClass == nullptr) return nullptr;
  jobjectArray out =
      env->NewObjectArray(static_cast<jsize>(lines.size()), stringClass, nullptr);
  if (out == nullptr) return nullptr;
  for (std::size_t i = 0; i < lines.size(); ++i) {
    jstring s = env->NewStringUTF(lines[i].c_str());
    if (s == nullptr) break;
    env->SetObjectArrayElement(out, static_cast<jsize>(i), s);
    env->DeleteLocalRef(s);
  }
  return out;
}
