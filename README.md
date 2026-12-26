> **⏸ Updates paused**: This project is paused for now. The existing code and documentation
> remain available; whether updates resume will be announced later.

# Maku

**English** | [简体中文](README.zh-CN.md)

A Material 3 video player for Android, built with Flutter and powered by [mpv](https://mpv.io/) through
the [libmpv](https://github.com/midasvo/libmpv-android) Android library. Maku is a Flutter rewrite
inspired by [Reex](https://gitee.com/lntls/reex) 1.8.9. Requires **Android 16 (API 36) or later**.
It includes native Vulkan **2× frame interpolation** powered by
[ZeroFG](https://github.com/ZeroFGLabs/ZeroFG) (half-size / full-size work canvas, live FPS and
latency badge, and an independent subtitle layer while interpolating), plus a built-in
super-resolution shader chain based on [Anime4K](https://github.com/bloc97/Anime4K) v4.0.1
(MIT License — thanks to the Anime4K project and its contributors).

> **Status**: version 2.0.0 (updates paused; the major player page layout overhaul and
> super-resolution are implemented).  
> This repository is source-only. No compiled APK / binary release is provided.  
> Clone it and build it yourself.

## Features

### Library
- Local video library from MediaStore: list view, grid view and folder view (2×2 folder covers)
- Search, sorting (name, recently played, duration, size), favorites and a "favorites only" filter
- Unified 播放历史 (playback history) row on the home page mixing local videos with network playbacks (direct link / IPTV / WebDAV / FTP / SMB) by time; tap to resume or replay, long-press to remove; VOD shows watched / total time while live streams only record recent watches; network entries capture a frame as a thumbnail on first playback, falling back to a type icon if capture fails (WebDAV / FTP / SMB resolve playback URLs from the saved network source and relative path, keeping credentials out of history)
- Video thumbnails with selectable strategy: first frame / frame at a position / hybrid (smart), plus
  the thumbnail position (0–100 %)
- Long-press a video to see its full file name, details and delete it
- Optional scanning of hidden videos (`.nomedia` folders, dot files, `.trashed-*` recycle-bin files) —
  requires "All files access"

### Playback
- libmpv (mpv + FFmpeg) core wrapped by a custom Kotlin engine (`MpvEngine`)
- Native Vulkan output pipeline (`android/app/src/main/cpp`, libmakuplayer.so): mpv renders into
  an ImageReader surface, a native Vulkan renderer presents to a Flutter `Texture`, so rotation and
  PiP never recreate the renderer
- **Frame interpolation 2× (ZeroFG, supported)**: off by default; the 「插帧 2×」 switch in player 更多 → 插帧与超分
  and Settings → 插帧与超分 (「启用插帧 2×」) are synchronized and saved automatically. The render domain
  follows the video resolution (long side clamped to 1280–1920, even); the default half-size work
  canvas can be switched to full-size in 更多 or Settings → 插帧与超分 (full-size only takes effect while
  interpolation is on; with it off playback stays on the zero-copy path). The bottom bar shows measured
  live FPS / source FPS / latency in a chip on its right side; the compact layout used on portrait/narrow screens shows only live FPS and latency (toggle 「显示帧率 / 延时角标」 in Settings → 插帧与超分 or 更多; off by default).
  Entering picture-in-picture turns interpolation off and the switch stays off after leaving PiP
- **Super-resolution (built-in Anime4K)**: off by default; bundled Anime4K v4.0.1 GLSL fast chain
  (Clamp_Highlights, Restore_CNN_M, Upscale_CNN_x2_M, AutoDownscalePre_x2/x4, Upscale_CNN_x2_S)
  loaded through mpv `glsl-shaders`, tuned for anime and heavy on the GPU. Mutually exclusive with
  2× frame interpolation (turning one on turns the other off), also disabled in picture-in-picture;
  while on, playback temporarily uses MediaCodec copy decoding without changing the saved decoder
  setting. Shared between Settings → 插帧与超分 and player 更多 → 插帧与超分
- Independent subtitle layer (libass, same libmpv symbols): embedded MKV ASS/SSA tracks and
  external subtitle files (ASS/SSA, SRT converted to ASS) are drawn in Vulkan separately from the
  interpolated frames; other subtitles (embedded bitmap/SRT, network streams) stay burned in by mpv
- Decoder mode: auto-safe (default), MediaCodec hardware, MediaCodec copy, or FFmpeg software
  decoding; audio decoding: auto / FFmpeg software / SPDIF passthrough (AC3 / EAC3 / DTS / TrueHD)
- Picture size: fit, fill (crop), stretch, unscaled (1:1 pixels), 16:9 / 4:3 / 1:1
- Rotate 180° (real display rotation) and horizontal mirror (GLSL hook shader)
- Speed control, long-press speed boost, previous / next frame, same-folder playlist with auto-next
  on EOF (failed entries are skipped automatically)
- Fast seek ("快速定位"): keyframe seeking for speed (lower precision)

### Gestures
| Gesture | Action |
| --- | --- |
| Tap | Show / hide controls |
| Double tap (center) | Play / pause, or seek ±N seconds (configurable) |
| Horizontal swipe | Seek — speed matches Reex (≈0.3 s of video per dp, independent of duration) |
| Vertical swipe (left half) | Player window brightness — a window-level override only; never changes system brightness or auto-brightness, and resets automatically when leaving the player |
| Vertical swipe (right half) | System media volume |
| Long press | Speed boost while held |

Each gesture can be disabled in Settings → Gestures.

### Subtitles & audio
- Automatic loading of same-name external subtitles; external subtitle picker (SAF)
- Built-in MiSans subtitle font; optional third-party TTF / OTF font import
- Subtitle style: size, text / outline colors, outline size, shadow, bold, override ASS styles
  (applies to mpv burned-in subtitles; the independent subtitle layer used with interpolation
  keeps the subtitles' own styling for now)
- Audio / subtitle track selection and ±delay adjustment

### More player features
- 2.0 pages: 首页 / 网络 / 设置 share the 2.0 warm off-white light and deep dark palette — large headers,
  card lists, a compact 继续观看 strip (100dp wide, exact 16:9), list / 2-column grid / folder views
  with a folder detail page, link-play card and type-filtered SMB / WebDAV / FTP / IPTV source cards
  on 网络; settings are regrouped into 外观 / 播放 / 媒体库 / 关于 with an inline 跟随系统 / 浅色 / 深色
  theme selector
- 2.0 player layout: compact top bar with title / index, top & bottom gradient scrims, a single bottom
  dock (transport on the left; live FPS / source FPS / latency chip, frame-step and rotate on the
  right), and right-side translucent 更多 / 播放列表 panels in landscape sharing a panel-opacity
  setting (default 50%, range 30%–100%). 更多 expands 字幕 / 音轨 / 延迟调整 / 播放倍速 / 画面尺寸
  inline downward, with track radios and speed / scale chips updating the row summary directly;
  镜像反转 and the 插帧 switches toggle inline as 开 / 关 without closing the panel, and the bottom bar
  shows FPS / latency as light inline text before bare frame-step and rotate buttons
- System picture-in-picture with a thin theme-colour progress line at the bottom; closing the PiP
  window (X or swipe-away) stops playback, saves the exact position and removes the task; leaving the
  app while a video is playing (Home / recents gesture, or dismissing an OEM floating window) pauses
  playback, and returning keeps it paused until you resume manually
- Screenshot (top-bar camera button): saves the current frame with subtitles as PNG into
  `Pictures/Maku`, and shows a Reex-style thumbnail card that slides in from the left for about a second
- mpv stats overlay (general / frame timing / input cache)
- Playback history memory: position, volume, brightness, speed, subtitle track, audio track and
  delays can each be restored (for local and network VOD)

### Screenshot manager
- Settings → Screenshots: shows the storage path (`/storage/emulated/0/Pictures/Maku`), a thumbnail
  grid, tap-to-preview, long-press multi-select / select-all and delete (removes the files from both
  MediaStore and the folder)

### Network
- Network page: direct video links (paste from clipboard), IPTV lists (M3U / TXT) with per-channel
  User-Agent / Referer, WebDAV, FTP and SMB (browse and stream through jcifs; SMB browsing,
  playback and seeking verified against a Windows 11 SMB2/3 share)
- Add / edit / delete network sources; sources and credentials are stored only on the device

### Settings
- Theme button on the right side of the Settings top bar cycles 跟随系统 (follow system) → 浅色
  (soft off-white light theme, not pure white) → 深色 (original dark theme); saved automatically
- Groups: Library, Playback history, Screenshots, Player, Gestures, Subtitles, Frame interpolation & super-resolution
  (插帧与超分: enable 2× interpolation, super-resolution, full-size interpolation canvas), About
- About → Privacy & permissions page, plus the MiSans license
- Permission reminder banner at the top of Settings ("N features off") when a manual permission is
  missing (media reading, picture-in-picture, all-files access, local network). Tapping the
  exclamation mark opens a dialog listing each permission with a short explanation and a "Go enable"
  button; ✕ dismisses the banner permanently

## Permissions
- **READ_MEDIA_VIDEO**: required to list local videos
- **All files access** (optional): needed only by the hidden-video scan
- **Local network / ACCESS_LOCAL_NETWORK** (Android 17+): required by the system to reach LAN
  devices (SMB / WebDAV / FTP / IPTV sources and local-network video links); requested at runtime
  the first time you open a local network source
- **Picture-in-picture** (optional system app-op): can be switched off by the user on some ROMs
- Screenshots are written through MediaStore; no storage permission is needed on Android 15+

## Privacy
Maku has no ads, analytics, tracking or crash reporting and no server of its own. It has no account
system and collects no personal data. All data stays on the device: settings, playback history
(including network records), favorites and network-source URLs/credentials in the app-private
SharedPreferences (`shared_prefs/maku.xml`; network sources and network playback history are
encrypted at rest with an Android Keystore AES-GCM key and Android backup is disabled), local
video thumbnails in `cacheDir/thumbnails`, network history thumbnails in `files/history_thumbs`,
subtitle copies in `cacheDir/subs`, fonts / shaders / CA bundle in app
files, and screenshots in `Pictures/Maku`. Network access only happens when you play a link or
connect to a source you configured. Uninstalling the app removes app-private data, but gallery
screenshots remain until you delete them. See About → Privacy & permissions inside the app for details.

## Tech stack & project layout
- Flutter 3.50.3 (Dart 3.14.3, `material_ui`) + Kotlin; minSdk 36 (Android 16), targetSdk 37, compileSdk 37
- `io.github.midasvo:libmpv:1.5.1` (libmpv AAR), `org.codelibs:jcifs:2.1.39` (SMB)
- `lib/`: `main.dart` (app shell, home library, bottom navigation), `player_page.dart`,
  `settings_page.dart`, `screenshots_page.dart`, `network_page.dart`, `iptv_page.dart`,
  `net_browser_page.dart`, `mpv.dart` (MethodChannel bridge), `store.dart`, `thumbnail.dart`, `format.dart`
- `android/app/src/main/kotlin/io/github/jiangdongzhi4869/maku/`: `MainActivity.kt` (MethodChannel),
  `MpvEngine.kt`, `PlayerSession.kt` (Vulkan/ImageReader output path), `VulkanBridge.kt` (JNI),
  `MpvViewFactory.kt`, `VideoStore.kt`, `Thumbnails.kt`, `Screenshots.kt`, `SmbSupport.kt`,
  `FontSupport.kt`
- `android/app/src/main/cpp/`: `player_renderer.cpp` (Vulkan renderer + ZeroFG interpolation),
  `subtitle_layer.cpp/.h` (MKV ASS extraction, external ASS/SSA/SRT, libass), `third_party/zerofg/`
  (vendored ZeroFG), `third_party/mpv/` (link-time libmpv + minimal headers)

## Build
Requirements:
- Flutter 3.50.3 (Dart 3.14.3)
- Android SDK: platform 37 (compileSdk 37, targetSdk 37, minSdk 36 / Android 16), build-tools 37.0.0, NDK 30.0.16248370 (clang 21, matches the libmpv AAR's libc++), CMake 3.22.1
- JDK 17

```sh
flutter pub get
flutter analyze
flutter build apk --debug --target-platform android-arm64    # or --release
```

The APK is built for **arm64-v8a only** (`abiFilters` in `android/app/build.gradle.kts`); the other
ABIs inside the libmpv AAR are excluded on purpose.

Debug builds use the application ID `io.github.jiangdongzhi4869.maku.debug` and the label
"Maku Debug", so a debug build can be installed side by side with the release build (which keeps
`io.github.jiangdongzhi4869.maku`).

Release builds are currently signed with the Android debug keystore
(`signingConfigs.getByName("debug")` in `android/app/build.gradle.kts`). Replace it with your own
release keystore before distributing a build.

## Tested devices
Verified on real hardware (Android versions as reported by the devices):
- REDMI K80 (24117RK2CC / zorn), Android 17 (API 37)
- Redmi K60 Champion Edition (22127RK46C / socrates), Android 16 (API 36)

## Known limitations & roadmap
- Frame interpolation (ZeroFG) works with embedded MKV ASS/SSA and external ASS/SSA/SRT subtitles
  through the independent layer; other subtitles (embedded SRT/PGS, network streams) are still
  burned in by mpv and may flicker slightly with interpolation on. Subtitle style settings do not
  apply to the independent layer yet, and screenshots may not include independent-layer subtitles
- SMB uses SMB2/3 (SMB1-only servers are not supported); on Windows both the share permissions
  and the folder NTFS permissions must grant the account read access

## 2.0 roadmap (in progress)
- [x] Major player page layout overhaul (compact top bar, one-piece bottom dock, inline expanding
  更多 rows, 开 / 关 toggles, shared 30%–100% panel opacity)
- [x] Redesigned theme and typography/layout, including 首页 / 网络 / 设置 page refresh and settings
  regrouped into 外观 / 播放 / 媒体库 / 关于; light / dark / follow-system theme switch with a soft
  off-white light theme
- [x] Audio parsing / selection (audio track selection and audio decoding mode: auto / FFmpeg
  software / SPDIF passthrough)
- [x] Super-resolution / upscaling (built-in Anime4K v4.0.1 GLSL shader chain; mutually exclusive
  with 2× frame interpolation)
- Cancelled: ~~小黄鸭 LSFG frame interpolation via an external `Lossless.dll`~~
- [x] In-app error log viewer (设置 → 关于 → 错误日志: warnings and errors from the built-in mpv / Vulkan renderer / subtitle layer / player session; warnings expire after 14 days, errors are kept long-term, in-memory + `filesDir/logs/maku.log`, 2000-entry cap)
- Cancelled: ~~User-selectable custom theme colours~~
- [ ] More features are being planned…

## License
The application source in this repository is licensed under the **GNU General Public License v3.0 or
later** (see [LICENSE](LICENSE)).

It links against the GPL-3.0-or-later licensed `libmpv` AAR, so any distributed build must comply
with GPL-3.0-or-later as well.

## Acknowledgements
This project would not exist without the following open-source projects. Thank you to all their
contributors.

### Reference apps — Reex / NextPlayer
- **Reex** — Maku is a Flutter rewrite inspired by Reex 1.8.9, an mpv-based Android player by lntls.
  Reex is closed-source and has no GitHub repository; its official releases live on Gitee:
  <https://gitee.com/lntls/reex>. The player layout, horizontal-swipe seek speed, fast seek
  ("快速定位"), the screenshot thumbnail popup, the stats menu entries and several other UI ideas
  follow Reex's behaviour (observed from the released app). Thanks to its author.
- **NextPlayer** — <https://github.com/anilbeesetti/nextplayer> (GPL-3.0). Some feature designs were
  inspired by NextPlayer, such as the thumbnail generation strategies and the system
  picture-in-picture permission check.

### Frame interpolation — ZeroFG
ZeroFG — frame generation for mobile GPUs<br>
<https://github.com/ZeroFGLabs/ZeroFG><br>
Copyright 2026 hy300leosquizz and the ZeroFG contributors<br>
Based on: `main` commit `02d0374` (post-1.3.0; tag `v1.3.0` = `1e4b887`)<br>
Used under: Apache-2.0<br>
Local changes (vendored subset under `android/app/src/main/cpp/third_party/zerofg`, with its
`LICENSE`, `LICENSE-GPL-2.0` and `ATTRIBUTION.md` kept):
- `src/df/df_context.cc`: descriptor writes of a bind pass are batched into one
  `vkUpdateDescriptorSets` call (`FlushWrites`, from Maku Lite 1.0.12) to cut descriptor churn on Adreno
- `CMakeLists.txt`, `tools/compile_vulkan13_shader.py`: build scripts trimmed for the Android NDK
  build (direct-RGBA8 shader variants compiled when `ZEROFG_DF_DIRECT_RGBA8` is on; Vulkan SDK
  tool-path overrides and the external prebuilt-check script removed)
- `shaders/prebuilt/rc3/df_halo.h`, `df_final_rgba8.h`, `df_final_phase_rgba8.h`,
  `df_clean_t_rgba8.h`: prebuilt SPIR-V headers regenerated with the local toolchain (SPIR-V IDs
  differ from upstream's prebuilt headers; shader sources are unchanged)
- `README.md`: build notes adjusted for the vendored subset

Modified ZeroFG files carry a “From ZeroFG …, modified for Maku” header as requested by
`ATTRIBUTION.md`.

### Super-resolution shaders — Anime4K
Anime4K — real-time anime upscaling/denoising algorithms<br>
<https://github.com/bloc97/Anime4K><br>
Copyright (c) 2019 bloc97 and the Anime4K contributors<br>
Version: `v4.0.1` (tag `v4.0.1`, commit `4029bf7`)<br>
Used under: MIT License (full text bundled at `assets/shaders/anime4k/LICENSE.txt`)<br>
Bundled unmodified shader files under `assets/shaders/anime4k/` (Anime4K “Mode A (Fast)” chain):
`Anime4K_Clamp_Highlights.glsl`, `Anime4K_Restore_CNN_M.glsl`, `Anime4K_Upscale_CNN_x2_M.glsl`,
`Anime4K_AutoDownscalePre_x2.glsl`, `Anime4K_AutoDownscalePre_x4.glsl`,
`Anime4K_Upscale_CNN_x2_S.glsl`.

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

The prebuilt `libmpv.so` (`third_party/mpv/arm64-v8a/libmpv.so`) comes from the Maven Central AAR
`io.github.midasvo:libmpv:1.5.1`; the corresponding source is the `v1.5.1` tag (commit `c876346`)
of [midasvo/libmpv-android](https://github.com/midasvo/libmpv-android).

The GPL-3.0-or-later of the AAR's `libmpv.so` / FFmpeg libraries also covers the application as a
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

### Bundled font — MiSans
`assets/fonts/MiSans-Regular.ttf` and `assets/fonts/MiSans-Bold.ttf` are bundled as the subtitle
font. **MiSans is provided by Xiaomi Inc.（小米科技有限责任公司）** under the
[MiSans Font Intellectual Property License Agreement](https://hyperos.mi.com/font/download). The
font files are unmodified; they are used inside the app and are not sold or distributed separately.
The full license agreement (official PDF) is kept in this repository at
[`assets/licenses/MiSans_LICENSE.pdf`](assets/licenses/MiSans_LICENSE.pdf) and is also available from
the official page linked above.

MiSans copyright notice: Copyright © 2020-2025 Beijing Xiaomi Mobile Software Co.,Ltd. All Rights Reserved.
