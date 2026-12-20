# Maku（幕）

A Material 3 video player for Android, built with Flutter and powered by [mpv](https://mpv.io/) through
[libmpv](https://github.com/midasvo/libmpv-android).

Maku 是一个基于 Flutter 的 Android 视频播放器，播放内核使用 libmpv（mpv + FFmpeg + libplacebo）。

> **Status / 状态**：early development（开发中）  
> This repository is source-only. No compiled APK / binary release is provided.  
> 本仓库只开源代码，**不提供成品安装包**；想用请自行克隆后编译。

## Features (planned) / 计划功能

- Local video library (folder / list / grid), sorting, search, multi-select, recycle bin
- Gesture controls: double tap play/pause or seek, horizontal seek, left brightness / right volume,
  long-press speed boost
- Frame stepping (previous / next frame), custom mpv command buttons
- Audio / video / subtitle track selection, secondary subtitle, audio & subtitle delay
- ASS subtitle styling (font, size, color, border, bold, italic, ignore ASS styles)
- Playback history with per-video resume (position, tracks, speed, delay, volume, brightness…)
- Network page: direct video links, plus SMB / FTP / WebDAV sources and IPTV (M3U / TXT) channel lists
- Picture-in-picture (system PiP and in-app floating window), background playback
- mpv console, stats, frame timing, input cache, scripting / shaders / mpv.conf editing

## Build / 编译

Requirements:

- Flutter 3.50.3 (Dart 3.14.3)
- Android SDK: platform 37 (compileSdk 37), build-tools 37.0.0, NDK 27.0.12077973
- JDK 17

```sh
flutter pub get
flutter build apk --debug        # or: flutter build apk --release
```

The APK is built for **arm64-v8a only** (`abiFilters` in `android/app/build.gradle.kts`); the libmpv
AAR's other ABIs (armeabi-v7a / x86 / x86_64) are excluded on purpose.

The native player engine comes from Maven Central as `io.github.midasvo:libmpv:1.5.1`
(AAR, arm64-v8a / armeabi-v7a / x86 / x86_64).

## License / 许可证

The application source in this repository is licensed under the **GNU General Public License v3.0 or
later** (see [LICENSE](LICENSE)).

It links against the GPL-3.0-or-later licensed `libmpv` AAR, so any distributed build must comply
with GPL-3.0-or-later as well.

## Acknowledgements / 致谢与第三方依赖

This project would not exist without the following open-source projects. Thank you to all their
contributors.

### Reference apps — Reex / NextPlayer

- **Reex** — Maku is a Flutter rewrite inspired by Reex 1.8.9, an mpv-based Android player by
  lntls. Reex is closed-source and has no GitHub repository; its official releases live on Gitee:
  <https://gitee.com/lntls/reex>. The player layout, horizontal-swipe seek speed, fast seek
  ("快速定位"), the screenshot thumbnail popup, the stats menu entries and several other UI ideas
  follow Reex's behaviour (observed from the released app). Thanks to its author.
- **NextPlayer** — <https://github.com/anilbeesetti/nextplayer> (GPL-3.0). Some feature designs
  were inspired by NextPlayer, such as the thumbnail generation strategies and the system
  Picture-in-Picture permission check.

Maku 是参考 **Reex 1.8.9**（lntls 开发的基于 libmpv 的安卓播放器）用 Flutter 重写的播放器，在此致谢。
Reex 没有 GitHub 仓库、未公开源码，官方发布页在 Gitee：<https://gitee.com/lntls/reex> 。
播放器布局、水平滑动进度跳转速度、快速定位、截图缩略图弹窗、统计菜单等交互参考了 Reex 的表现；
部分功能思路（缩略图生成策略、画中画权限检查等）参考了
[NextPlayer](https://github.com/anilbeesetti/nextplayer)（GPL-3.0）。

### Playback engine — libmpv AAR

Source: [midasvo/libmpv-android](https://github.com/midasvo/libmpv-android) (a fork of
[jarnedemeulemeester/libmpv-android](https://github.com/jarnedemeulemeester/libmpv-android), based on
[mpv-android](https://github.com/mpv-android/mpv-android)).

| Component | Version | License |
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
| [libc++_shared (Android NDK)](https://developer.android.com/ndk) | — | Apache-2.0 WITH LLVM-exception |
| libplayer (JNI wrapper, midasvo/libmpv-android) | — | MIT |

The GPL-3.0-or-later of the AAR's `libmpv.so`/FFmpeg libraries also covers the application as a
whole when distributed.

### SMB client — jcifs

The bundled libmpv build has no SMB support, so SMB browsing and playback use
[codelibs/jcifs](https://github.com/codelibs/jcifs) (jCIFS, a fork of
[jcifs-ng](https://github.com/AgNO3/jcifs-ng)), pulled from Maven Central as `org.codelibs:jcifs:2.1.39`.

| Library | Version | License |
| --- | --- | --- |
| [org.codelibs:jcifs](https://github.com/codelibs/jcifs) (jCIFS) | 2.1.39 | LGPL-2.1 |

### Flutter packages

| Package | License |
| --- | --- |
| [Flutter](https://github.com/flutter/flutter) SDK | BSD-3-Clause |
| [material_ui](https://github.com/flutter/packages/tree/main/packages/material_ui) | BSD-3-Clause |
| [cupertino_icons](https://github.com/flutter/packages/tree/main/third_party/packages/cupertino_icons) | MIT |

### Bundled font — MiSans（内置字幕字体）

`assets/fonts/MiSans-Regular.ttf` and `assets/fonts/MiSans-Bold.ttf` are bundled as the subtitle
font. **MiSans is provided by Xiaomi Inc.（小米科技有限责任公司）** under the
[MiSans Font Intellectual Property License Agreement](https://hyperos.mi.com/font/download). The
font files are unmodified; they are used inside the app and are not sold or distributed separately.
The full license agreement (official PDF) is kept in this repository at
[`assets/licenses/MiSans_LICENSE.pdf`](assets/licenses/MiSans_LICENSE.pdf) and is also available from
the official page linked above.

感谢小米科技有限责任公司（Xiaomi）提供 MiSans 字体。本应用内置未经修改的
`MiSans-Regular.ttf` / `MiSans-Bold.ttf` 作为字幕字体，依据《MiSans 字体知识产权许可协议》
在软件中免费使用（含商业用途）；协议全文（官方 PDF）保存在本仓库
[`assets/licenses/MiSans_LICENSE.pdf`](assets/licenses/MiSans_LICENSE.pdf)，亦可从官方页面获取：
<https://hyperos.mi.com/font/download> 。

MiSans 字体版权声明：Copyright © 2020-2025 Beijing Xiaomi Mobile Software Co.,Ltd. All Rights Reserved.

