import 'dart:io' show InternetAddress, InternetAddressType;

import 'package:flutter/services.dart';

/// A video entry as returned by the Android side (MediaStore).
class VideoItem {
  const VideoItem({
    required this.path,
    required this.name,
    required this.durationMs,
    required this.sizeBytes,
    required this.width,
    required this.height,
    this.userAgent = '',
    this.referrer = '',
    this.sourceType = '',
    this.sourceId = '',
    this.sourcePath = '',
  });

  final String path;
  final String name;
  final int durationMs;
  final int sizeBytes;
  final int width;
  final int height;

  /// Optional HTTP User-Agent / Referer overrides (e.g. from IPTV playlists).
  final String userAgent;
  final String referrer;

  /// Playback origin for network history: '' for local files, otherwise
  /// 'direct' | 'iptv' | 'webdav' | 'ftp' | 'smb'. [sourceId] points at a
  /// saved NetworkSource and [sourcePath] is the path relative to that source
  /// (network source URLs may embed credentials, so history never stores the
  /// resolved URL for them).
  final String sourceType;
  final String sourceId;
  final String sourcePath;

  factory VideoItem.fromMap(Map<Object?, Object?> m) => VideoItem(
        path: (m['path'] as String?) ?? '',
        name: (m['name'] as String?) ?? '',
        durationMs: (m['durationMs'] as num?)?.toInt() ?? 0,
        sizeBytes: (m['size'] as num?)?.toInt() ?? 0,
        width: (m['width'] as num?)?.toInt() ?? 0,
        height: (m['height'] as num?)?.toInt() ?? 0,
        userAgent: (m['userAgent'] as String?) ?? '',
        referrer: (m['referrer'] as String?) ?? '',
        sourceType: (m['sourceType'] as String?) ?? '',
        sourceId: (m['sourceId'] as String?) ?? '',
        sourcePath: (m['sourcePath'] as String?) ?? '',
      );
}

/// Decoded size and container rotation of the current video (mpv `video-params`).
class VideoInfo {
  const VideoInfo({required this.width, required this.height, required this.rotate});

  /// Decoded video width / height in pixels, before the rotation metadata is applied.
  final int width;
  final int height;

  /// Intended display rotation in degrees clockwise (from container metadata).
  final int rotate;

  factory VideoInfo.fromMap(Map<Object?, Object?> m) => VideoInfo(
        width: (m['width'] as num?)?.toInt() ?? 0,
        height: (m['height'] as num?)?.toInt() ?? 0,
        rotate: (m['rotate'] as num?)?.toInt() ?? 0,
  );
}

/// One entry of the in-app built-in module log (warning or error).
class AppLogEntry {
  const AppLogEntry({
    required this.timeMs,
    required this.level,
    required this.module,
    required this.message,
  });

  final int timeMs;

  /// 'W' (warning) or 'E' (error).
  final String level;
  final String module;
  final String message;

  bool get isError => level == 'E';

  factory AppLogEntry.fromMap(Map<Object?, Object?> m) => AppLogEntry(
        timeMs: (m['t'] as num?)?.toInt() ?? 0,
        level: (m['l'] as String?) ?? 'W',
        module: (m['m'] as String?) ?? '',
        message: (m['s'] as String?) ?? '',
      );
}

/// An mpv track (audio / video / sub) from the `track-list` property.
class Track {
  const Track({
    required this.id,
    required this.type,
    this.title,
    this.lang,
    this.codec,
    required this.selected,
    required this.external,
    this.externalFilename,
    required this.defaultTrack,
    required this.forced,
  });

  final int id;
  final String type;
  final String? title;
  final String? lang;
  final String? codec;
  final bool selected;
  final bool external;

  /// Local path of an external subtitle file (mpv `external-filename`).
  final String? externalFilename;
  final bool defaultTrack;
  final bool forced;

  factory Track.fromMap(Map<Object?, Object?> m) => Track(
        id: (m['id'] as num?)?.toInt() ?? -1,
        type: (m['type'] as String?) ?? '',
        title: m['title'] as String?,
        lang: m['lang'] as String?,
        codec: m['codec'] as String?,
        selected: (m['selected'] as bool?) ?? false,
        external: (m['external'] as bool?) ?? false,
        externalFilename: m['externalFilename'] as String?,
        defaultTrack: (m['default'] as bool?) ?? false,
        forced: (m['forced'] as bool?) ?? false,
      );

  String get label {
    final parts = <String>[];
    if (title != null && title!.isNotEmpty) parts.add(title!);
    if (lang != null && lang!.isNotEmpty) parts.add(lang!);
    if (codec != null && codec!.isNotEmpty) parts.add(codec!);
    return parts.isEmpty ? 'Track $id' : parts.join(' · ');
  }
}

/// Result of a brightness change: the applied window brightness percentage.
/// [system] is always false: Maku only overrides its own window brightness and
/// never changes the system brightness setting or auto-brightness mode.
class BrightnessResult {
  const BrightnessResult({required this.system, required this.percent});

  final bool system;
  final double percent;
}

/// Just-saved player screenshot returned by [MakuMpv.takeScreenshot].
class ScreenshotSaved {
  const ScreenshotSaved({
    required this.path,
    required this.name,
    required this.previewPath,
  });

  /// Absolute path of the PNG in Pictures/Maku.
  final String path;

  /// Actual file name (MediaStore may append a suffix on collisions).
  final String name;

  /// Small cache JPEG used for the player's thumbnail popup.
  final String previewPath;
}

/// One saved player screenshot in Pictures/Maku.
class ScreenshotItem {
  const ScreenshotItem({
    required this.uri,
    required this.path,
    required this.name,
    required this.sizeBytes,
    required this.dateMs,
    required this.thumbPath,
  });

  /// MediaStore content URI (empty for files found only by directory scan).
  final String uri;

  /// Absolute file path.
  final String path;

  /// File name, e.g. `Maku_20261220_173433.png`.
  final String name;

  final int sizeBytes;

  /// Last modified time in milliseconds since epoch.
  final int dateMs;

  /// Cached JPEG thumbnail (longest side <= 480 px), or empty.
  final String thumbPath;

  factory ScreenshotItem.fromMap(Map<Object?, Object?> m) => ScreenshotItem(
        uri: (m['uri'] as String?) ?? '',
        path: (m['path'] as String?) ?? '',
        name: (m['name'] as String?) ?? '',
        sizeBytes: (m['size'] as num?)?.toInt() ?? 0,
        dateMs: (m['dateMs'] as num?)?.toInt() ?? 0,
        thumbPath: (m['thumb'] as String?) ?? '',
      );

  Map<String, Object?> toChannelMap() => {
        'uri': uri,
        'path': path,
        'name': name,
      };
}

/// Live frame statistics reported by the native Vulkan renderer (measured,
/// never estimated): the FPS / latency badge on the player page.
class PlayerStats {
  const PlayerStats({
    this.active = false,
    this.interpolating = false,
    this.interpolationAvailable = false,
    this.fullSize = false,
    this.sourceFps = 0,
    this.outputFps = 0,
    this.latencyMs = 0,
    this.direct = false,
  });

  /// True when the Vulkan renderer is attached and measuring frames.
  final bool active;

  /// Frame interpolation is currently switched on.
  final bool interpolating;

  /// ZeroFG was initialised successfully on this device.
  final bool interpolationAvailable;

  /// True when ZeroFG runs at full output size; false = half-size (default).
  final bool fullSize;

  /// Real frames delivered by mpv per second.
  final double sourceFps;

  /// Frames actually presented to the screen per second.
  final double outputFps;

  /// Live real-frame latency (arrival -> present return), EMA in ms.
  final double latencyMs;

  /// Native Vulkan path unavailable; mpv draws directly into the texture.
  final bool direct;

  factory PlayerStats.fromMap(Map<Object?, Object?> m) => PlayerStats(
        active: m['active'] == true,
        interpolating: m['interpolating'] == true,
        interpolationAvailable: m['interpolationAvailable'] == true,
        fullSize: m['fullSize'] == true,
        sourceFps: (m['sourceFps'] as num?)?.toDouble() ?? 0,
        outputFps: (m['outputFps'] as num?)?.toDouble() ?? 0,
        latencyMs: (m['latencyMs'] as num?)?.toDouble() ?? 0,
        direct: m['direct'] == true,
      );
}

/// Bridge to the Android libmpv engine (`maku/mpv` method channel).
class MakuMpv {
  MakuMpv._();

  static final MakuMpv instance = MakuMpv._();

  /// Shared channel; the player page also listens for property events on it.
  static const MethodChannel channel = MethodChannel('maku/mpv');

  Future<void> init() => channel.invokeMethod<void>('init');

  Future<void> load(String path, {String userAgent = '', String referrer = ''}) =>
      channel.invokeMethod<void>('load', {
        'path': path,
        'userAgent': userAgent,
        'referrer': referrer,
      });

  Future<void> setPause(bool pause) => channel.invokeMethod<void>('setPause', {'pause': pause});

  Future<void> seek(double position) =>
      channel.invokeMethod<void>('seek', {'position': position});

  Future<void> command(List<String> args) =>
      channel.invokeMethod<void>('command', {'args': args});

  Future<void> setProperty(String name, String value) =>
      channel.invokeMethod<void>('setProperty', {'name': name, 'value': value});

  Future<void> setKeepScreenOn(bool on) =>
      channel.invokeMethod<void>('setKeepScreenOn', {'on': on});

  /// Sets the player window brightness in user-facing percent (0..100).
  /// Only a window-level override is applied; system brightness and
  /// auto-brightness are untouched.
  Future<BrightnessResult> setBrightness(double percent) async {
    final raw = await channel.invokeMethod<Map<Object?, Object?>>(
      'setBrightness',
      {'percent': percent},
    );
    return BrightnessResult(
      system: raw?['system'] == true,
      percent: (raw?['percent'] as num?)?.toDouble() ?? percent,
    );
  }

  /// Clears the window brightness override so system brightness applies again.
  Future<void> resetBrightness() => channel.invokeMethod<void>('resetBrightness');

  /// Current brightness in user-facing percent (0..100): the active window
  /// override, or the system brightness as the player's starting value.
  Future<double> getBrightness() async =>
      (await channel.invokeMethod<num>('getBrightness'))?.toDouble() ?? 50.0;

  /// Status of the permissions/features the user may need to enable manually:
  /// `video`, `pip`, `allFiles`, `localNetwork`.
  Future<Map<String, bool>> permissionStatus() async {
    final raw = await channel.invokeMethod<Map<Object?, Object?>>('permissionStatus');
    if (raw == null) return const {};
    return {for (final e in raw.entries) '${e.key}': e.value == true};
  }

  /// Opens the system screen where [which] (`video` | `pip` | `allFiles` |
  /// `localNetwork`) can be enabled.
  Future<void> openPermissionSetting(String which) =>
      channel.invokeMethod<void>('openPermissionSetting', {'which': which});

  /// Whether LAN access is allowed. Android 17 (API 37) blocks local network
  /// traffic until ACCESS_LOCAL_NETWORK is granted at runtime.
  Future<bool> hasLocalNetworkPermission() async {
    try {
      return (await channel.invokeMethod<bool>('hasLocalNetworkPermission')) ?? true;
    } catch (_) {
      return true;
    }
  }

  /// Shows the system local-network permission prompt; resolves to the result.
  Future<bool> requestLocalNetworkPermission() async {
    try {
      return (await channel.invokeMethod<bool>('requestLocalNetworkPermission')) ?? true;
    } catch (_) {
      return true;
    }
  }

  /// True when local network access is already granted or was just granted.
  Future<bool> ensureLocalNetworkAccess() async {
    if (await hasLocalNetworkPermission()) return true;
    return requestLocalNetworkPermission();
  }

  static Map<String, int> _intMap(Object? raw) {
    if (raw is Map) {
      return {
        for (final e in raw.entries) '${e.key}': (e.value as num?)?.toInt() ?? 0,
      };
    }
    return const {};
  }

  /// Current media (STREAM_MUSIC) volume as {index, max, min}.
  Future<Map<String, int>> getVolume() async =>
      _intMap(await channel.invokeMethod<Object?>('getVolume'));

  /// Marks the start of a volume drag so the next adjustment reads the current
  /// system volume instead of a stale cached value.
  Future<void> beginVolumeAdjust() => channel.invokeMethod<void>('beginVolumeAdjust');

  /// Adjusts system media volume by [delta] (fraction of the full volume
  /// range, positive = louder). Returns the resulting {index, max, min}.
  Future<Map<String, int>> adjustVolume(double delta) async =>
      _intMap(await channel.invokeMethod<Object?>('adjustVolume', {'delta': delta}));

  /// Sets media volume to [percent] (0..100). Returns {index, max, min}.
  Future<Map<String, int>> setVolumePercent(double percent) async =>
      _intMap(await channel.invokeMethod<Object?>('setVolumePercent', {'percent': percent}));

  Future<String?> storageGet(String key) =>
      channel.invokeMethod<String>('storageGet', {'key': key});

  Future<void> storageSet(String key, String value) =>
      channel.invokeMethod<void>('storageSet', {'key': key, 'value': value});

  Future<void> release() => channel.invokeMethod<void>('release');

  /// Creates a Flutter texture backed by an Android SurfaceTexture and attaches
  /// the native renderer (or mpv directly as a fallback) to it. [width] and
  /// [height] are the fixed video domain size. Returns the Flutter texture id.
  Future<int> createVideoTexture(int width, int height) async =>
      (await channel.invokeMethod<int>('createVideoTexture', {
        'width': width,
        'height': height,
      })) ??
      0;

  /// Rebuilds the video texture / native renderer at a new video domain size
  /// (physical pixels), e.g. when the actual video size differs from the guess
  /// or the playlist switches to a video of another resolution.
  Future<void> resizeVideoTexture(int width, int height) =>
      channel.invokeMethod<void>('resizeVideoTexture', {
        'width': width,
        'height': height,
      });

  /// Enables / disables 2x frame interpolation (ZeroFG). Returns false when
  /// the native Vulkan renderer is unavailable on this device.
  Future<bool> setInterpolation(bool enabled) async =>
      (await channel.invokeMethod<bool>('setInterpolation', {'enabled': enabled})) ?? false;

  /// false = half-size interpolation work canvas (default), true = full-size.
  Future<bool> setInterpolationFullSize(bool fullSize) async =>
      (await channel.invokeMethod<bool>('setInterpolationFullSize', {'fullSize': fullSize})) ??
      false;

  /// Live renderer statistics (FPS / latency badge).
  Future<PlayerStats> getStats() async {
    final raw = await channel.invokeMethod<Map<Object?, Object?>>('getStats');
    return raw == null ? const PlayerStats() : PlayerStats.fromMap(raw);
  }

  /// Selects the independent subtitle layer source. Null values clear it (mpv
  /// then renders / burns subtitles as usual). [videoPath] is a local video
  /// file for embedded MKV ASS/SSA extraction, [externalPath] an external
  /// subtitle file (ASS/SSA directly, SRT converted to ASS), [trackTitle] /
  /// [trackLang] / [codec] / [assIndex] describe the mpv-selected subtitle
  /// track. Returns whether the independent layer is active.
  Future<bool> setSubtitleSource({
    String? videoPath,
    String? externalPath,
    String? trackTitle,
    String? trackLang,
    String? codec,
    int assIndex = -1,
  }) async =>
      (await channel.invokeMethod<bool>('setSubtitleSource', {
        'videoPath': videoPath,
        'externalPath': externalPath,
        'trackTitle': trackTitle,
        'trackLang': trackLang,
        'codec': codec,
        'assIndex': assIndex,
      })) ??
      false;

  /// Subtitle delay in seconds (positive shows subtitles later) for the
  /// independent subtitle layer.
  Future<void> setSubtitleDelay(double seconds) =>
      channel.invokeMethod<void>('setSubtitleDelay', {'seconds': seconds});

  /// Opens the system document picker and copies the chosen subtitle file to
  /// the app cache. Returns the local path, or null if the user cancelled.
  Future<String?> pickSubtitle() => channel.invokeMethod<String>('pickSubtitle');

  /// Opens the system document picker to choose a third-party subtitle font
  /// (.ttf / .otf). The font is copied into app storage; returns its family
  /// name, local path and original file name, or null if cancelled.
  Future<Map<String, String>?> pickFontFile() async {
    final raw = await channel.invokeMethod<Map<Object?, Object?>>('pickFontFile');
    if (raw == null) return null;
    return raw.map((k, v) => MapEntry('$k', '$v'));
  }

  /// Opens [url] in the system browser.
  Future<void> openUrl(String url) => channel.invokeMethod<void>('openUrl', {'url': url});

  /// Enters Android picture-in-picture mode using the video's aspect ratio.
  Future<bool> enterPip({int width = 16, int height = 9}) async =>
      (await channel.invokeMethod<bool>('enterPip', {'width': width, 'height': height})) ?? false;

  /// Tells native whether a video is actively playing on the player page, so
  /// leaving the app can pause playback automatically.
  Future<void> setPlaybackActive(bool active) =>
      channel.invokeMethod<void>('setPlaybackActive', {'active': active});

  /// Saves the current frame (with subtitles) as PNG into Pictures/Maku.
  /// Returns the saved file info (plus a cache preview for the popup), or null.
  Future<ScreenshotSaved?> takeScreenshot() async {
    final raw = await channel.invokeMethod<Map<Object?, Object?>>('screenshot');
    if (raw == null) return null;
    final path = (raw['path'] as String?) ?? '';
    return ScreenshotSaved(
      path: path,
      name: (raw['name'] as String?) ?? '',
      previewPath: (raw['preview'] as String?)?.isNotEmpty == true
          ? (raw['preview'] as String)
          : path,
    );
  }

  /// Absolute folder where player screenshots are saved
  /// (`/storage/emulated/0/Pictures/Maku`).
  Future<String> screenshotDir() async =>
      (await channel.invokeMethod<String>('screenshotDir')) ?? '';

  /// Lists saved player screenshots (newest first) with cached thumbnails.
  Future<List<ScreenshotItem>> listScreenshots() async {
    final raw = await channel.invokeMethod<List<Object?>>('listScreenshots');
    return (raw ?? const <Object?>[])
        .whereType<Map<Object?, Object?>>()
        .map(ScreenshotItem.fromMap)
        .toList(growable: false);
  }

  /// Deletes the given screenshots from the gallery/Pictures-Maku folder.
  /// Returns how many were deleted.
  Future<int> deleteScreenshots(List<ScreenshotItem> items) async {
    final raw = await channel.invokeMethod<Map<Object?, Object?>>('deleteScreenshots', {
      'items': [for (final item in items) item.toChannelMap()],
    });
    return (raw?['deleted'] as num?)?.toInt() ?? 0;
  }

  /// Captures the current video surface to a cache JPEG used as a frozen
  /// cover while the surface is recreated (e.g. subtitle picker round-trip).
  Future<String?> captureCover() => channel.invokeMethod<String>('captureCover');

  /// Captures the current video frame (without subtitles) into a persistent
  /// small JPEG keyed by [key] for a network playback history entry.
  Future<String?> saveHistoryThumbnail(String key) => channel
      .invokeMethod<String>('saveHistoryThumbnail', {'key': key});

  Future<List<VideoItem>> listVideos({bool includeNoMedia = false}) async {
    final raw = await channel.invokeMethod<List<Object?>>('listVideos', {
      'includeNoMedia': includeNoMedia,
    });
    return (raw ?? const <Object?>[])
        .whereType<Map<Object?, Object?>>()
        .map(VideoItem.fromMap)
        .toList(growable: false);
  }

  /// Path of the cached JPEG thumbnail for a local video, generating it on
  /// demand. [strategy] is 'first' / 'position' / 'hybrid' and [position] is
  /// the fraction of the duration (0..1). Returns null when no thumbnail
  /// could be extracted.
  Future<String?> thumbnail(
    String path, {
    String strategy = 'position',
    double position = 0.5,
  }) =>
      channel.invokeMethod<String>('thumbnail', {
        'path': path,
        'strategy': strategy,
        'position': position,
      });

  /// Deletes the video file at [path] from shared storage. Returns true when
  /// the file was removed.
  Future<bool> deleteVideo(String path) async =>
      (await channel.invokeMethod<bool>('deleteVideo', {'path': path})) ?? false;

  /// Whether the app holds "All files access" (needed for the .nomedia scan).
  Future<bool> hasAllFilesAccess() async =>
      (await channel.invokeMethod<bool>('hasAllFilesAccess')) ?? true;

  /// Opens the system screen where the user can grant "All files access".
  Future<void> requestAllFilesAccess() =>
      channel.invokeMethod<void>('requestAllFilesAccess');

  /// Current video's decoded size and rotation metadata from mpv; null if not decoded yet.
  Future<VideoInfo?> getVideoInfo() async {
    final raw = await channel.invokeMethod<Map<Object?, Object?>>('getVideoInfo');
    return raw == null ? null : VideoInfo.fromMap(raw);
  }

  /// Path of the left-right mirror hook shader (mpv `glsl-shaders`).
  Future<String> mirrorShaderPath() async =>
      (await channel.invokeMethod<String>('mirrorShader')) ?? '';

  /// Paths of the bundled Anime4K shader chain, in mpv execution order.
  Future<List<String>> anime4kShaderPaths() async {
    final list = await channel.invokeMethod<List<Object?>>('anime4kShaders');
    return list?.whereType<String>().toList() ?? const <String>[];
  }

  /// Lists folders/files under [path] (relative to [url]) on an SMB share.
  Future<List<Map<Object?, Object?>>> smbList({
    required String url,
    required String username,
    required String password,
    required String path,
  }) async {
    final raw = await channel.invokeMethod<List<Object?>>('smbList', {
      'url': url,
      'username': username,
      'password': password,
      'path': path,
    });
    return (raw ?? const <Object?>[])
        .whereType<Map<Object?, Object?>>()
        .toList(growable: false);
  }

  /// Local HTTP proxy URL mpv can open for the SMB file at [path].
  Future<String> smbPlayUrl({
    required String url,
    required String username,
    required String password,
    required String path,
  }) async =>
      (await channel.invokeMethod<String>('smbPlayUrl', {
        'url': url,
        'username': username,
        'password': password,
        'path': path,
      })) ??
      '';

  /// Clears all registered SMB proxy tokens (when leaving the SMB browser).
  Future<void> smbClear() =>
      channel.invokeMethod<void>('smbClear');

  Future<List<Track>> getTracks() async {
    final raw = await channel.invokeMethod<List<Object?>>('getTracks');
    return (raw ?? const <Object?>[])
        .whereType<Map<Object?, Object?>>()
        .map(Track.fromMap)
        .toList(growable: false);
  }

  /// Warning / error entries from the built-in modules, newest first.
  Future<List<AppLogEntry>> getLogs() async {
    final raw = await channel.invokeMethod<List<Object?>>('getLogs');
    return (raw ?? const <Object?>[])
        .whereType<Map<Object?, Object?>>()
        .map(AppLogEntry.fromMap)
        .toList(growable: false);
  }

  /// Deletes every stored log entry (warnings and errors).
  Future<void> clearLogs() => channel.invokeMethod<void>('clearLogs');
}

/// Whether IPv4 address bytes [b] point at a local network: RFC1918, CGNAT
/// (100.64.0.0/10), link-local or multicast.
bool _isLocalIPv4(List<int> b) {
  return b[0] == 10 ||
      (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
      (b[0] == 192 && b[1] == 168) ||
      (b[0] == 169 && b[1] == 254) ||
      (b[0] == 100 && b[1] >= 64 && b[1] <= 127) ||
      (b[0] >= 224 && b[0] <= 239);
}

/// Whether [url] points at a device on the local network (RFC1918 / CGNAT /
/// link-local / multicast / single-label host / .local), which Android 17
/// gates behind ACCESS_LOCAL_NETWORK. Loopback (127.0.0.1 / ::1 / localhost)
/// is exempt.
bool isLocalNetworkUrl(String url) {
  final u = Uri.tryParse(url.trim());
  if (u == null) return false;
  var host = u.host.toLowerCase();
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  if (host.isEmpty || host == 'localhost') return false;
  final ip = InternetAddress.tryParse(host);
  if (ip != null) {
    if (ip.isLoopback) return false;
    final b = ip.rawAddress;
    if (ip.type == InternetAddressType.IPv4) {
      return _isLocalIPv4(b);
    }
    if (ip.type == InternetAddressType.IPv6) {
      // IPv4-mapped addresses (::ffff:a.b.c.d) are IPv6 here: judge them by
      // the embedded IPv4 address.
      var mapped = true;
      for (var i = 0; i < 10; i++) {
        if (b[i] != 0) {
          mapped = false;
          break;
        }
      }
      if (mapped && b[10] == 0xff && b[11] == 0xff) {
        return _isLocalIPv4(b.sublist(12));
      }
      // link-local fe80::/10, unique local fc00::/7 and multicast ff00::/8.
      return (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) ||
          (b[0] & 0xfe) == 0xfc ||
          b[0] == 0xff;
    }
    return false;
  }
  return host.endsWith('.local') || !host.contains('.');
}
