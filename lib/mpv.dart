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

  factory VideoItem.fromMap(Map<Object?, Object?> m) => VideoItem(
        path: (m['path'] as String?) ?? '',
        name: (m['name'] as String?) ?? '',
        durationMs: (m['durationMs'] as num?)?.toInt() ?? 0,
        sizeBytes: (m['size'] as num?)?.toInt() ?? 0,
        width: (m['width'] as num?)?.toInt() ?? 0,
        height: (m['height'] as num?)?.toInt() ?? 0,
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

  Future<void> setBrightness(double value) =>
      channel.invokeMethod<void>('setBrightness', {'value': value});

  Future<void> resetBrightness() => channel.invokeMethod<void>('resetBrightness');

  Future<double> getBrightness() async =>
      (await channel.invokeMethod<double>('getBrightness')) ?? 0.5;

  Future<String?> storageGet(String key) =>
      channel.invokeMethod<String>('storageGet', {'key': key});

  Future<void> storageSet(String key, String value) =>
      channel.invokeMethod<void>('storageSet', {'key': key, 'value': value});

  Future<void> release() => channel.invokeMethod<void>('release');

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

  /// Saves the current frame (with subtitles) as PNG into Pictures/Maku.
  /// Returns the saved location, or null if it failed.
  Future<String?> takeScreenshot() => channel.invokeMethod<String>('screenshot');

  /// Captures the current video surface to a cache JPEG used as a frozen
  /// cover while the surface is recreated (e.g. subtitle picker round-trip).
  Future<String?> captureCover() => channel.invokeMethod<String>('captureCover');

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

  Future<List<Track>> getTracks() async {
    final raw = await channel.invokeMethod<List<Object?>>('getTracks');
    return (raw ?? const <Object?>[])
        .whereType<Map<Object?, Object?>>()
        .map(Track.fromMap)
        .toList(growable: false);
  }
}
