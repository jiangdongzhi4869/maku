> **⏸ 暂停更新**：本项目已暂停更新，现有代码与文档继续保留；后续是否恢复更新另行说明。

# Maku（幕）

[English](README.md) | **简体中文**

基于 Flutter 的 Android Material 3 视频播放器，播放内核使用 [mpv](https://mpv.io/)（通过
[libmpv](https://github.com/midasvo/libmpv-android) 安卓库）。Maku 是参考
[Reex](https://gitee.com/lntls/reex) 1.8.9 用 Flutter 重写的播放器。仅支持 **Android 16（API 36）及以上**。
内置基于 [ZeroFG](https://github.com/ZeroFGLabs/ZeroFG) 的原生 Vulkan **2× 插帧**支持（半尺寸 / 全尺寸工作画布、
实时帧率与延时角标、插帧时独立字幕层），以及基于 [Anime4K](https://github.com/bloc97/Anime4K) v4.0.1
（MIT 许可）的内置超分辨率着色器链（感谢 Anime4K 项目及其贡献者）。

> **状态**：版本 2.0.0（已暂停更新，播放器页面布局大改与超分辨率已落地）。  
> 本仓库只开源代码，**不提供成品安装包**；想用请自行克隆后编译。

## 功能

### 视频库
- 从 MediaStore 扫描本地视频：列表视图、网格视图、文件夹视图（2×2 文件夹封面）
- 搜索、排序（名称 / 最近播放 / 时长 / 大小）、收藏与「只看收藏」筛选
- 首页顶部「播放历史」横条，本地视频与网络播放（直链 / IPTV / WebDAV / FTP / SMB）按时间统一混排；点按续播或重播，长按删除；点播显示已看时长 / 总时长，直播只记最近观看；网络记录首次播放时自动截取一帧作为缩略图，截取失败保留类型图标（WebDAV / FTP / SMB 通过已保存的网络源和相对路径解析播放地址，不把账号密码写进历史）
- 视频缩略图，生成策略可选：首帧 / 特定位置的帧 / 混合（智能），并可调整取帧位置（0–100%）
- 长按视频可看完整文件名、详细信息并删除
- 可选扫描隐藏视频（`.nomedia` 文件夹、以 `.` 开头的隐藏文件、回收站 `.trashed-*` 文件）——
  需要授予「所有文件访问权限」

### 播放
- libmpv（mpv + FFmpeg）内核，由自定义 Kotlin 引擎（`MpvEngine`）封装
- 原生 Vulkan 输出管线（`android/app/src/main/cpp`，libmakuplayer.so）：mpv 输出到 ImageReader Surface，
  原生 Vulkan 渲染器再呈现到 Flutter `Texture`，旋转和画中画不重建渲染器
- **插帧 2×（ZeroFG，已支持）**：默认关闭；播放页「更多」→「插帧与超分」里的「插帧 2×」与「设置 → 插帧与超分」里的
  「启用插帧 2×」同步并自动保存。渲染域跟视频分辨率走（长边钳 1280–1920、取偶数），默认半尺寸
  工作画布，可在「更多」或「设置 → 插帧与超分」切到全尺寸（全尺寸仅在插帧开启时生效，关闭插帧时仍走零拷贝）。
  播放页底栏右侧角标显示实时帧率 / 源帧率 / 延时（竖屏等窄屏下只显示实时帧率与延时，省略源帧率）
  （可在「设置 → 插帧与超分」或播放页「更多」里用「显示帧率 / 延时角标」开关开启，默认关闭，状态同步）。
  进入画中画会强制关闭插帧，退出后开关保持关闭
- **超分辨率（内置 Anime4K）**：默认关闭；内置 Anime4K v4.0.1 GLSL 轻量链（Clamp_Highlights、
  Restore_CNN_M、Upscale_CNN_x2_M、AutoDownscalePre_x2/x4、Upscale_CNN_x2_S），通过 mpv
  `glsl-shaders` 加载，偏动漫向且 GPU 负载较高。与「插帧 2×」互斥（开一个自动关另一个），进入
  画中画同样自动关闭；开启时本次播放临时使用 MediaCodec 拷贝解码（不覆盖已保存的解码方式设置）。
  设置 → 插帧与超分 与播放页「更多」→「插帧与超分」同步
- 独立字幕层（libass，复用 libmpv 导出的符号）：MKV 内嵌 ASS/SSA 字幕和手动导入的外挂字幕
  （ASS/SSA 直接使用，SRT 先转 ASS）由 Vulkan 单独绘制、不参与插帧；其余字幕（内嵌图形/内嵌 SRT、
  网络流字幕）仍由 mpv 烧录进画面
- 解码方式：自动安全（默认）、MediaCodec 硬件、MediaCodec 复制、FFmpeg 软件；音频解码：自动 /
  FFmpeg 软解 / SPDIF 直通（AC3 / EAC3 / DTS / TrueHD）
- 画面尺寸：适应屏幕、铺满屏幕（裁剪）、拉伸、禁止缩放（原始像素）、16:9 / 4:3 / 1:1
- 旋转 180°（真实屏幕旋转）与左右镜像（GLSL hook 着色器）
- 倍速播放、长按倍速、上一帧 / 下一帧、同目录播放列表，播完自动下一集（无法播放的条目自动跳过）
- 快速定位（降低精确度）：对齐关键帧，跳转更快

### 手势
| 手势 | 作用 |
| --- | --- |
| 单击 | 显示 / 隐藏控件 |
| 双击（屏幕中间） | 播放 / 暂停，或快进 / 快退 ±N 秒（可设置） |
| 水平滑动 | 进度跳转——速度与 Reex 一致（约 0.3 秒视频 / 每 dp，与视频时长无关） |
| 左侧垂直滑动 | 调节播放窗口亮度——只做窗口级亮度覆盖，不改系统亮度与自动亮度，退出播放自动恢复 |
| 右侧垂直滑动 | 调节系统媒体音量 |
| 长按 | 按住时倍速快进 |

每个手势都可以在「设置 → 手势」中单独关闭。

### 字幕与音频
- 自动加载同名字幕；通过系统文件选择器选择外挂字幕
- 内置 MiSans 字幕字体，可导入第三方 TTF / OTF 字体
- 字幕样式：字号、文字 / 边框颜色、边框粗细、阴影、粗体、覆盖 ASS 样式（作用于 mpv 烧录字幕；
  插帧时的独立字幕层第一版暂不套用这些样式，保持字幕自身样式）
- 音轨 / 字幕轨选择，字幕与音轨延迟调节（±）

### 播放器其他功能
- 2.0 页面改版：首页 / 网络 / 设置统一使用 2.0 暖米白浅色与深色配色 —— 大标题、卡片列表、紧凑的
  「继续观看」横排（100dp 宽、严格 16:9）、列表 / 双列网格 / 文件夹视图及文件夹二级页；网络页为
  链接播放卡片 + 按 SMB / WebDAV / FTP / IPTV 类型筛选的网络源卡片；设置重新分为外观 / 播放 / 媒体库 /
  关于，外观里直接切换跟随系统 / 浅色 / 深色主题
- 2.0 播放页布局：紧凑顶栏（标题 / 序号）、顶底渐变暗角、一体式底栏（左侧播放控制；右侧实时帧率 /
  源帧率 / 延时角标、逐帧、旋转）；横屏「更多」与「播放列表」为右侧半透明面板，两面板共用面板
  透明度（默认 50%，可调 30%–100%）；「更多」里的字幕 / 音轨 / 延迟调整 / 播放倍速 / 画面尺寸
  均在面板内向下展开操作，轨道单选与倍速 / 画面尺寸选项直接更新行末摘要；镜像反转与插帧开关同样用
  行末「开 / 关」原地切换且不收起面板；底栏右侧帧率改为轻量内联文字，逐帧与旋转为裸图标按钮
- 系统画中画：底部有一条主题色细进度条；叉掉或上滑关闭画中画窗口会停止播放、保存精确进度并移除任务；
  播放中离开 App（Home / 最近任务手势，或划掉厂商小窗）会自动暂停，回来保持暂停、手动继续
- 截图（顶栏相机按钮）：把带字幕的当前画面存为 PNG 到 `Pictures/Maku`，并在左侧滑出 Reex 风格的
  缩略图小窗，约一秒后消失
- mpv 统计浮层（常规 / 帧计时 / 输入缓存）
- 播放历史记忆：进度、音量、亮度、倍速、字幕轨、音轨、字幕 / 音轨延迟可分别恢复（本地与网络点播均支持）

### 截图管理
- 设置 → 截图：最上方显示存放位置（`/storage/emulated/0/Pictures/Maku`），下方缩略图网格，
  点按预览，长按进入多选 / 全选并删除（同时从 MediaStore 和文件夹中移除）

### 网络
- 网络页：视频直链播放（自动读取剪贴板）、IPTV 列表（M3U / TXT，支持按频道设置
  User-Agent / Referer）、WebDAV、FTP、SMB（通过 jcifs 浏览与播放；SMB 浏览、播放与
  拖动进度已在本机 Windows 11 SMB2/3 共享上实测）
- 网络源可添加 / 编辑 / 删除；源与账号信息只保存在本机

### 设置
- 设置页顶栏右侧有主题切换按钮，点一下依次切换：跟随系统 → 浅色（柔和米白，非纯白，减少刺眼）→ 深色（原黑色主题），自动保存
- 分组：视频库、播放历史记忆、截图、播放器、手势、字幕、插帧与超分（启用插帧 2×、超分辨率、全尺寸插帧画布）、关于
- 关于 → 隐私与权限页面，以及 MiSans 字体许可
- 设置页顶部「未开启功能」提示横幅：有需要手动开启的权限未开启时显示「有 N 项功能未开启」
  （读取视频、画中画、所有文件访问、本地网络）；点带圈感叹号弹出对话框，列出每项权限、
  简短说明和「去开启」按钮；点 ✕ 永久不再提示

## 权限说明
- **READ_MEDIA_VIDEO**：读取本地视频列表必需
- **所有文件访问权限**（可选）：只用于扫描隐藏视频
- **本地网络 / ACCESS_LOCAL_NETWORK**（Android 17 及以上）：系统要求访问局域网设备时授权
  （SMB / WebDAV / FTP / IPTV 网络源与局域网视频直链）；首次打开局域网网络源时弹窗申请
- **画中画**（可选系统 app-op）：部分系统允许用户在系统设置里关闭
- 截图通过 MediaStore 写入，Android 15+ 无需存储权限

## 隐私说明
Maku 没有广告、统计、行为分析或崩溃上报，也没有自己的服务器；没有账号系统，不收集任何个人信息。
所有数据只保存在本机：设置、播放历史（含网络播放记录）、收藏、网络源及账号信息保存在应用私有 SharedPreferences
（`shared_prefs/maku.xml`；网络源信息与网络播放历史用 Android Keystore 的 AES-GCM 密钥加密存储，并已关闭系统备份），
本地视频缩略图在 `cacheDir/thumbnails`、网络播放历史缩略图在 `files/history_thumbs`，外挂字幕副本在 `cacheDir/subs`，
字体 / 着色器 / CA 证书在应用文件目录，截图在 `Pictures/Maku`。只有你播放网络链接或连接自己添加的
网络源时才会访问网络。卸载应用会清除应用私有数据，但相册里的截图会保留，需要你自行删除。更详细的说明
见应用内「关于 → 隐私与权限」。

## 技术栈与目录结构
- Flutter 3.50.3（Dart 3.14.3，`material_ui`）+ Kotlin；minSdk 36（Android 16），targetSdk 37，compileSdk 37
- `io.github.midasvo:libmpv:1.5.1`（libmpv AAR）、`org.codelibs:jcifs:2.1.39`（SMB）
- `lib/`：`main.dart`（应用外壳、首页视频库、底部导航）、`player_page.dart`、
  `settings_page.dart`、`screenshots_page.dart`、`network_page.dart`、`iptv_page.dart`、
  `net_browser_page.dart`、`mpv.dart`（MethodChannel 桥接）、`store.dart`、`thumbnail.dart`、`format.dart`
- `android/app/src/main/kotlin/io/github/jiangdongzhi4869/maku/`：`MainActivity.kt`（MethodChannel）、
  `MpvEngine.kt`、`PlayerSession.kt`（Vulkan/ImageReader 输出路径）、`VulkanBridge.kt`（JNI）、
  `MpvViewFactory.kt`、`VideoStore.kt`、`Thumbnails.kt`、`Screenshots.kt`、`SmbSupport.kt`、
  `FontSupport.kt`
- `android/app/src/main/cpp/`：`player_renderer.cpp`（Vulkan 渲染器 + ZeroFG 插帧）、
  `subtitle_layer.cpp/.h`（MKV ASS 抽取、外挂 ASS/SSA/SRT、libass）、`third_party/zerofg/`
  （内置 ZeroFG）、`third_party/mpv/`（链接用 libmpv 与精简头文件）

## 编译
环境要求：
- Flutter 3.50.3（Dart 3.14.3）
- Android SDK：platform 37（compileSdk 37、targetSdk 37、minSdk 36 / Android 16）、build-tools 37.0.0、NDK 30.0.16248370（clang 21，与 libmpv AAR 的 libc++ 匹配）、CMake 3.22.1
- JDK 17

```sh
flutter pub get
flutter analyze
flutter build apk --debug --target-platform android-arm64    # 或 --release
```

APK 只构建 **arm64-v8a**（`android/app/build.gradle.kts` 中的 `abiFilters`）；libmpv AAR 里的其他
ABI 被有意排除。

debug 构建使用 `io.github.jiangdongzhi4869.maku.debug` 作为 applicationId、名称显示为
「Maku Debug」，因此可以和正式版（`io.github.jiangdongzhi4869.maku`）同时安装、共存。

release 构建目前使用 Android debug 签名（`android/app/build.gradle.kts` 中的
`signingConfigs.getByName("debug")`）；如果要对外分发，请换成自己的正式签名 keystore。

## 测试机型
以下机型已在真机上验证（Android 版本取自设备的 `ro.build.version.release` / `ro.build.version.sdk`）：
- REDMI K80（24117RK2CC / zorn），Android 17（API 37）
- Redmi K60 Champion Edition（22127RK46C / socrates），Android 16（API 36）

## 已知限制与后续计划
- 插帧（ZeroFG）下 MKV 内嵌 ASS/SSA 与手动导入的 ASS/SSA/SRT 字幕走独立字幕层；其余字幕（内嵌 SRT/PGS、
  网络流字幕）仍由 mpv 烧录，开插帧时可能有轻微闪烁；字幕样式设置第一版暂不套用到独立字幕层；截图可能不含独立字幕层字幕
- SMB 使用 SMB2/3（不支持仅支持 SMB1 的旧服务器）；Windows 上需同时给账号共享权限和文件夹
  NTFS 读取权限

## 2.0 版本筹划（推进中）
- [x] 播放器页面布局大改（紧凑顶栏、一体式底栏、更多面板原地向下展开、行末开 / 关切换、30%–100% 共用面板透明度）
- [x] 更改主题排版（首页 / 网络 / 设置页面改版，设置重分类为外观 / 播放 / 媒体库 / 关于；浅色 / 深色 / 跟随系统主题切换与柔和米白浅色主题）
- [x] 音频解析选择（音轨选择与音频解码方式：自动 / FFmpeg 软解 / SPDIF 直通）
- [x] 引入超分辨率（内置 Anime4K v4.0.1 GLSL 着色器链，与 2× 插帧互斥）
- 已取消：~~引入小黄鸭插帧（LSFG）支持外置 `Lossless.dll`~~
- [x] 报错日志软件内自显示（设置 → 关于 → 错误日志：内置模块 mpv / Vulkan 渲染器 / 字幕层 / 播放会话的警告与错误；警告 14 天过期、错误长期保留，内存 + `filesDir/logs/maku.log`，总数上限 2000 条）
- 已取消：~~支持自选主题颜色~~
- [ ] 更多功能筹划中……

## 许可证
本仓库的应用源码以 **GNU General Public License v3.0 或更高版本** 许可（见 [LICENSE](LICENSE)）。

项目链接了 GPL-3.0-or-later 许可的 `libmpv` AAR，因此任何分发版本同样需要遵守 GPL-3.0-or-later。

## 致谢与第三方依赖
没有以下开源项目就没有这个项目，感谢所有贡献者。

### 参考应用 — Reex / NextPlayer
- **Reex** — Maku 是参考 Reex 1.8.9（lntls 开发的基于 libmpv 的安卓播放器）用 Flutter 重写的
  播放器。Reex 没有 GitHub 仓库、未公开源码，官方发布页在 Gitee：
  <https://gitee.com/lntls/reex> 。播放器布局、水平滑动进度跳转速度、快速定位、截图缩略图弹窗、
  统计菜单等交互参考了 Reex 的表现（从其发布版观察）；感谢作者。
- **NextPlayer** — <https://github.com/anilbeesetti/nextplayer>（GPL-3.0）。部分功能思路参考了
  NextPlayer，例如缩略图生成策略、系统画中画权限检查。

### 插帧 — ZeroFG
ZeroFG — frame generation for mobile GPUs<br>
<https://github.com/ZeroFGLabs/ZeroFG><br>
Copyright 2026 hy300leosquizz and the ZeroFG contributors<br>
Based on: `main` 分支 commit `02d0374`（1.3.0 之后；tag `v1.3.0` = `1e4b887`）<br>
Used under: Apache-2.0<br>
Local changes（内置子集位于 `android/app/src/main/cpp/third_party/zerofg`，保留 `LICENSE`、
`LICENSE-GPL-2.0` 与 `ATTRIBUTION.md`）：
- `src/df/df_context.cc`：每个 bind pass 的描述符写入合并为一次 `vkUpdateDescriptorSets`
  （`FlushWrites`，来自 Maku Lite 1.0.12），减少 Adreno 上每帧描述符写入开销
- `CMakeLists.txt`、`tools/compile_vulkan13_shader.py`：针对 Android NDK 构建精简脚本
  （开启 `ZEROFG_DF_DIRECT_RGBA8` 时编译直接 RGBA8 着色器变体；去掉 Vulkan SDK 工具路径覆盖
  与外部预编译校验脚本）
- `shaders/prebuilt/rc3/df_halo.h`、`df_final_rgba8.h`、`df_final_phase_rgba8.h`、
  `df_clean_t_rgba8.h`：用本地工具链重新生成的预编译 SPIR-V 头（SPIR-V ID 与上游预编译头不同；
  着色器源码未改）
- `README.md`：按内置子集调整构建说明

修改过的 ZeroFG 文件顶部已按 `ATTRIBUTION.md` 要求加上 “From ZeroFG …, modified for Maku” 说明。

### 超分辨率着色器 — Anime4K
Anime4K — 实时动漫超分 / 降噪算法<br>
<https://github.com/bloc97/Anime4K><br>
Copyright (c) 2019 bloc97 与 Anime4K 贡献者<br>
版本：`v4.0.1`（tag `v4.0.1`，commit `4029bf7`）<br>
许可：MIT License（全文随包位于 `assets/shaders/anime4k/LICENSE.txt`）<br>
内置未修改的 shader 文件位于 `assets/shaders/anime4k/`（Anime4K “Mode A (Fast)” 链）：
`Anime4K_Clamp_Highlights.glsl`、`Anime4K_Restore_CNN_M.glsl`、`Anime4K_Upscale_CNN_x2_M.glsl`、
`Anime4K_AutoDownscalePre_x2.glsl`、`Anime4K_AutoDownscalePre_x4.glsl`、
`Anime4K_Upscale_CNN_x2_S.glsl`。

### 播放内核 — libmpv AAR
来源：[midasvo/libmpv-android](https://github.com/midasvo/libmpv-android)（fork 自
[jarnedemeulemeester/libmpv-android](https://github.com/jarnedemeulemeester/libmpv-android)，基于
[mpv-android](https://github.com/mpv-android/mpv-android)）。

| 组件 | 版本 | 许可证 |
| --- | --- | --- |
| [mpv](https://mpv.io/) | 0.42.0 | GPL-2.0-or-later |
| [FFmpeg](https://ffmpeg.org/) | 9.1 | GPL-3.0-or-later |
| [libplacebo](https://github.com/haasn/libplacebo) | 7.387.0 | LGPL-2.1-or-later |
| [libass](https://github.com/libass/libass) | 0.17.5 | ISC |
| [Lua](https://www.lua.org/) | 5.2.4 | MIT |
| [curl](https://curl.se/) | 8.24.0 | curl license |
| [Mbed TLS](https://www.trustedfirmware.org/projects/mbed-tls/) | 3.6.8 | Apache-2.0 OR GPL-2.0-or-later |
| [FreeType](https://freetype.org/) | 2.15.0 | FTL OR GPL-2.0-or-later |
| [fontconfig](https://www.freedesktop.org/wiki/Software/fontconfig/) | 2.18.4 | fontconfig license (MIT-style) |
| [FriBidi](https://github.com/fribidi/fribidi) | 1.0.18 | LGPL-2.1-or-later |
| [HarfBuzz](https://github.com/harfbuzz/harfbuzz) | 15.2.0 | MIT-Modern-Variant |
| [libunibreak](https://github.com/adah1972/libunibreak) | 8.0 | Zlib |
| [dav1d](https://code.videolan.org/videolan/dav1d) | 1.5.5 | BSD-2-Clause |
| [libxml2](https://gitlab.gnome.org/GNOME/libxml2) | 2.15.4 | MIT |
| [libc++_shared（Android NDK）](https://developer.android.com/ndk) | — | Apache-2.0 WITH LLVM-exception |
| libplayer（JNI 封装，midasvo/libmpv-android） | — | MIT |

预编译的 `libmpv.so`（`third_party/mpv/arm64-v8a/libmpv.so`）来自 Maven Central 上的 AAR
`io.github.midasvo:libmpv:1.5.1`，对应源码为 [midasvo/libmpv-android](https://github.com/midasvo/libmpv-android)
的 `v1.5.1` tag（commit `c876346`）。

AAR 中 `libmpv.so` / FFmpeg 的 GPL-3.0-or-later 许可同样覆盖整个应用的分发。

### SMB 客户端 — jcifs
内置 libmpv 构建不带 SMB 支持，因此 SMB 浏览与播放使用
[codelibs/jcifs](https://github.com/codelibs/jcifs)（jCIFS，fork 自
[jcifs-ng](https://github.com/AgNO3/jcifs-ng)），从 Maven Central 引入
`org.codelibs:jcifs:2.1.39`。

| 库 | 版本 | 许可证 |
| --- | --- | --- |
| [org.codelibs:jcifs](https://github.com/codelibs/jcifs)（jCIFS） | 2.1.39 | LGPL-2.1 |

### Flutter 包
| 包 | 许可证 |
| --- | --- |
| [Flutter](https://github.com/flutter/flutter) SDK | BSD-3-Clause |
| [material_ui](https://github.com/flutter/packages/tree/main/packages/material_ui) | BSD-3-Clause |
| [cupertino_icons](https://github.com/flutter/packages/tree/main/third_party/packages/cupertino_icons) | MIT |

### 内置字体 — MiSans（内置字幕字体）
`assets/fonts/MiSans-Regular.ttf` 与 `assets/fonts/MiSans-Bold.ttf` 作为字幕字体打包在内。
**MiSans 字体由小米科技有限责任公司（Xiaomi Inc.）提供**，依据
[《MiSans 字体知识产权许可协议》](https://hyperos.mi.com/font/download) 免费使用。字体文件未经修改，
仅用于本应用内显示，不单独售卖或分发。协议全文（官方 PDF）保存在本仓库
[`assets/licenses/MiSans_LICENSE.pdf`](assets/licenses/MiSans_LICENSE.pdf)，也可从上方官方页面获取。

MiSans 字体版权声明：Copyright © 2020-2025 Beijing Xiaomi Mobile Software Co.,Ltd. All Rights Reserved.
