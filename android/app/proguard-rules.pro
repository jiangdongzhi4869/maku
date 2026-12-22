# jCIFS (SMB) logs through the SLF4J API; no binding is bundled in the release build.
-dontwarn org.slf4j.impl.StaticLoggerBinder

# Native renderer bridge: libmakuplayer.so resolves these JNI symbols by class
# and method name (Java_io_github_jiangdongzhi4869_maku_VulkanBridge_*).
-keep class io.github.jiangdongzhi4869.maku.VulkanBridge { *; }
