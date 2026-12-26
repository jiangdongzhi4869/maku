import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'mpv.dart';

/// Which per-video playback state to remember (mirrors the player's history switches).
class HistorySettings {
  HistorySettings({
    this.restorePosition = true,
    this.restoreVolume = false,
    this.restoreBrightness = false,
    this.restoreSpeed = false,
    this.restoreSubtitleTrack = false,
    this.restoreAudioTrack = false,
  });

  bool restorePosition;
  bool restoreVolume;
  bool restoreBrightness;
  bool restoreSpeed;
  bool restoreSubtitleTrack;
  bool restoreAudioTrack;

  Map<String, Object?> toJson() => {
        'restorePosition': restorePosition,
        'restoreVolume': restoreVolume,
        'restoreBrightness': restoreBrightness,
        'restoreSpeed': restoreSpeed,
        'restoreSubtitleTrack': restoreSubtitleTrack,
        'restoreAudioTrack': restoreAudioTrack,
      };

  void applyJson(Map<String, Object?> j) {
    restorePosition = j['restorePosition'] as bool? ?? restorePosition;
    restoreVolume = j['restoreVolume'] as bool? ?? restoreVolume;
    restoreBrightness = j['restoreBrightness'] as bool? ?? restoreBrightness;
    restoreSpeed = j['restoreSpeed'] as bool? ?? restoreSpeed;
    restoreSubtitleTrack = j['restoreSubtitleTrack'] as bool? ?? restoreSubtitleTrack;
    restoreAudioTrack = j['restoreAudioTrack'] as bool? ?? restoreAudioTrack;
  }
}

/// Subtitle look (mirrors mpv's sub-* options): family, size, colours and
/// outline/shadow, applied on top of the loaded subtitles.
class SubtitleSettings {
  int fontSize = 55;
  int textColor = 0xFFFFFFFF;
  int outlineColor = 0xFF000000;
  double outlineSize = 2.0;
  double shadowOffset = 0.0;
  bool bold = false;

  /// When true, the style above also overrides ASS subtitles' own styling.
  bool assOverride = false;

  /// Active subtitle font family (bundled 'MiSans' or a loaded third-party font).
  String fontFamily = 'MiSans';

  /// Last loaded third-party font; kept so it can be switched back to.
  String? customFontFamily;
  String? customFontName;
  String? customFontPath;

  Map<String, Object?> toJson() => {
        'subFontSize': fontSize,
        'subTextColor': textColor,
        'subOutlineColor': outlineColor,
        'subOutlineSize': outlineSize,
        'subShadowOffset': shadowOffset,
        'subBold': bold,
        'subAssOverride': assOverride,
        'subFontFamily': fontFamily,
        'subCustomFontFamily': customFontFamily,
        'subCustomFontName': customFontName,
        'subCustomFontPath': customFontPath,
      };

  void applyJson(Map<String, Object?> j) {
    fontSize = (j['subFontSize'] as num?)?.toInt() ?? fontSize;
    textColor = (j['subTextColor'] as num?)?.toInt() ?? textColor;
    outlineColor = (j['subOutlineColor'] as num?)?.toInt() ?? outlineColor;
    outlineSize = (j['subOutlineSize'] as num?)?.toDouble() ?? outlineSize;
    shadowOffset = (j['subShadowOffset'] as num?)?.toDouble() ?? shadowOffset;
    bold = j['subBold'] as bool? ?? bold;
    assOverride = j['subAssOverride'] as bool? ?? assOverride;
    final ff = j['subFontFamily'] as String?;
    if (ff != null && ff.isNotEmpty) fontFamily = ff;
    customFontFamily = j['subCustomFontFamily'] as String? ?? customFontFamily;
    customFontName = j['subCustomFontName'] as String? ?? customFontName;
    customFontPath = j['subCustomFontPath'] as String? ?? customFontPath;
  }

  /// mpv colour syntax: `r/g/b/a` with each component in 0.0–1.0.
  /// [alphaScale] multiplies the alpha channel (e.g. translucent shadows).
  static String mpvColor(int argb, {double alphaScale = 1.0}) {
    final a = ((argb >> 24) & 0xFF) / 255.0 * alphaScale;
    final r = ((argb >> 16) & 0xFF) / 255.0;
    final g = ((argb >> 8) & 0xFF) / 255.0;
    final b = (argb & 0xFF) / 255.0;
    return '${r.toStringAsFixed(3)}/${g.toStringAsFixed(3)}/'
        '${b.toStringAsFixed(3)}/${a.toStringAsFixed(3)}';
  }
}

/// Player behaviour settings (controls / gestures / subtitles).
class PlayerSettings {
  bool autoHideControls = true;
  int autoHideSeconds = 4;
  bool doubleTapEnabled = true;
  bool doubleTapSeekEnabled = false;
  int doubleTapSeekSeconds = 8;
  bool longPressEnabled = true;
  double longPressSpeed = 2.0;
  bool horizontalDragEnabled = true;
  bool verticalLeftEnabled = true;
  bool verticalRightEnabled = true;
  bool subtitleAutoLoad = true;

  /// mpv `hwdec` value: 'auto-safe' (default), 'mediacodec' (hardware),
  /// 'mediacodec-copy' or 'no' (FFmpeg software decoding).
  String hwdec = 'auto-safe';

  /// Audio decoding mode: 'auto' (mpv default / FFmpeg), 'ffmpeg' (force
  /// software decoding, disable passthrough) or 'spdif' (compressed audio
  /// passthrough for AC3/EAC3/DTS/DTS-HD/TrueHD when supported).
  String audioDecode = 'auto';

  /// Video sizing mode: 'fit' | 'fill' | 'stretch' | '16:9' | '4:3' | '1:1'.
  String scaleMode = 'fit';

  /// 「快速定位」 (like Reex): seek to keyframes for speed (lower precision).
  bool fastSeek = false;

  /// 「插帧 2×」 master switch, shared between Settings → 插帧与超分 and the player's
  /// 更多 sheet. Off by default; entering picture-in-picture forces it off.
  bool interpEnabled = false;

  /// 「全尺寸插帧画布」: false = half-size work canvas (default, faster and
  /// more stable); true = full-size (sharper, heavier). Shared between the
  /// Settings → 插帧与超分 page and the player's 更多 sheet.
  bool interpFullSize = false;

  /// 「超分辨率（Anime4K）」: built-in Anime4K v4.0.1 GLSL shader chain through
  /// mpv's glsl-shaders. Mutually exclusive with frame interpolation 2×.
  bool superResolution = false;

  /// 「显示帧率 / 延时角标」: FPS / latency chip at the right end of the
  /// player's bottom bar. Off by default.
  bool showStatsBadge = false;

  /// Background opacity of the player's «更多» / «播放列表» side panels
  /// (0.30–1.00, default 0.50). The text stays opaque.
  double panelOpacity = 0.5;
  final SubtitleSettings sub = SubtitleSettings();

  Map<String, Object?> toJson() => {
        'autoHideControls': autoHideControls,
        'autoHideSeconds': autoHideSeconds,
        'doubleTapEnabled': doubleTapEnabled,
        'doubleTapSeekEnabled': doubleTapSeekEnabled,
        'doubleTapSeekSeconds': doubleTapSeekSeconds,
        'longPressEnabled': longPressEnabled,
        'longPressSpeed': longPressSpeed,
        'horizontalDragEnabled': horizontalDragEnabled,
        'verticalLeftEnabled': verticalLeftEnabled,
        'verticalRightEnabled': verticalRightEnabled,
        'subtitleAutoLoad': subtitleAutoLoad,
        'hwdec': hwdec,
        'audioDecode': audioDecode,
        'scaleMode': scaleMode,
        'fastSeek': fastSeek,
        'interpEnabled': interpEnabled,
        'interpFullSize': interpFullSize,
        'superResolution': superResolution,
        'showStatsBadge': showStatsBadge,
        'panelOpacity': panelOpacity,
        'defaultsVersion': 2,
      };

  void applyJson(Map<String, Object?> j) {
    autoHideControls = j['autoHideControls'] as bool? ?? autoHideControls;
    autoHideSeconds = (j['autoHideSeconds'] as num?)?.toInt() ?? autoHideSeconds;
    doubleTapEnabled = j['doubleTapEnabled'] as bool? ?? doubleTapEnabled;
    doubleTapSeekEnabled = j['doubleTapSeekEnabled'] as bool? ?? doubleTapSeekEnabled;
    doubleTapSeekSeconds = (j['doubleTapSeekSeconds'] as num?)?.toInt() ?? doubleTapSeekSeconds;
    longPressEnabled = j['longPressEnabled'] as bool? ?? longPressEnabled;
    longPressSpeed = (j['longPressSpeed'] as num?)?.toDouble() ?? longPressSpeed;
    horizontalDragEnabled = j['horizontalDragEnabled'] as bool? ?? horizontalDragEnabled;
    verticalLeftEnabled = j['verticalLeftEnabled'] as bool? ?? verticalLeftEnabled;
    verticalRightEnabled = j['verticalRightEnabled'] as bool? ?? verticalRightEnabled;
    subtitleAutoLoad = j['subtitleAutoLoad'] as bool? ?? subtitleAutoLoad;
    hwdec = j['hwdec'] as String? ?? hwdec;
    audioDecode = j['audioDecode'] as String? ?? audioDecode;
    // Migrate the old defaults once: hwdec used to default to MediaCodec and
    // the FPS badge to on; the 2.0 defaults are auto-safe and off.
    if (j['defaultsVersion'] == null) {
      if (hwdec == 'mediacodec') hwdec = 'auto-safe';
      if (showStatsBadge) showStatsBadge = false;
    }
    scaleMode = j['scaleMode'] as String? ?? scaleMode;
    fastSeek = j['fastSeek'] as bool? ?? fastSeek;
    interpEnabled = j['interpEnabled'] as bool? ?? interpEnabled;
    interpFullSize = j['interpFullSize'] as bool? ?? interpFullSize;
    superResolution = j['superResolution'] as bool? ?? superResolution;
    if (superResolution && interpEnabled) interpEnabled = false;
    showStatsBadge = j['showStatsBadge'] as bool? ?? showStatsBadge;
    panelOpacity = ((j['panelOpacity'] as num?)?.toDouble() ?? panelOpacity)
        .clamp(0.30, 1.0)
        .toDouble();
  }
}

/// Saved playback state for one video.
class HistoryEntry {
  HistoryEntry({
    this.position = 0,
    this.volume,
    this.speed,
    this.brightness,
    this.subtitleTrackId,
    this.audioTrackId,
    this.externalSubPath,
    this.subDelay,
    this.audioDelay,
    this.updatedAt = 0,
    this.title = '',
    this.kind = '',
    this.sourceId = '',
    this.relPath = '',
    this.url = '',
    this.userAgent = '',
    this.referrer = '',
    this.duration = 0,
    this.thumbnailPath = '',
  });

  double position;
  double? volume;
  double? speed;
  double? brightness;
  int? subtitleTrackId;
  int? audioTrackId;
  String? externalSubPath;
  double? subDelay;
  double? audioDelay;
  int updatedAt;

  // Network playback metadata (empty for local library videos):
  // kind = 'direct' | 'iptv' | 'webdav' | 'ftp' | 'smb'. Resolved URLs for
  // saved-network-source playback can contain credentials, so only the
  // source id + relative path are stored for those; direct/IPTV store url.
  String title;
  String kind;
  String sourceId;
  String relPath;
  String url;
  String userAgent;
  String referrer;
  double duration;

  /// Small cached JPEG captured from network playback for the history card.
  String thumbnailPath;

  bool get isNetwork => kind.isNotEmpty;

  Map<String, Object?> toJson() => {
        'position': position,
        'volume': volume,
        'speed': speed,
        'brightness': brightness,
        'subtitleTrackId': subtitleTrackId,
        'audioTrackId': audioTrackId,
        'externalSubPath': externalSubPath,
        'subDelay': subDelay,
        'audioDelay': audioDelay,
        'updatedAt': updatedAt,
        if (kind.isNotEmpty) ...{
          'title': title,
          'kind': kind,
          'sourceId': sourceId,
          'relPath': relPath,
          'url': url,
          'userAgent': userAgent,
          'referrer': referrer,
          'duration': duration,
          if (thumbnailPath.isNotEmpty) 'thumbnailPath': thumbnailPath,
        },
      };

  factory HistoryEntry.fromJson(Map<String, Object?> j) => HistoryEntry(
        position: (j['position'] as num?)?.toDouble() ?? 0,
        volume: (j['volume'] as num?)?.toDouble(),
        speed: (j['speed'] as num?)?.toDouble(),
        brightness: (j['brightness'] as num?)?.toDouble(),
        subtitleTrackId: (j['subtitleTrackId'] as num?)?.toInt(),
        audioTrackId: (j['audioTrackId'] as num?)?.toInt(),
        externalSubPath: j['externalSubPath'] as String?,
        subDelay: (j['subDelay'] as num?)?.toDouble(),
        audioDelay: (j['audioDelay'] as num?)?.toDouble(),
        updatedAt: (j['updatedAt'] as num?)?.toInt() ?? 0,
        title: j['title'] as String? ?? '',
        kind: j['kind'] as String? ?? '',
        sourceId: j['sourceId'] as String? ?? '',
        relPath: j['relPath'] as String? ?? '',
        url: j['url'] as String? ?? '',
        userAgent: j['userAgent'] as String? ?? '',
        referrer: j['referrer'] as String? ?? '',
        duration: (j['duration'] as num?)?.toDouble() ?? 0,
        thumbnailPath: j['thumbnailPath'] as String? ?? '',
      );
}

/// Home library preferences (view mode / sort / favorites).
class LibrarySettings {
  String viewMode = 'list'; // 'list' | 'grid'
  String sortKey = 'name'; // 'name' | 'recent' | 'duration' | 'size'
  bool favoritesOnly = false;

  /// Group videos by their containing folder on the home page.
  bool folderView = false;

  /// Also list videos inside folders marked with a `.nomedia` file (MediaStore
  /// hides those; requires a direct file system walk).
  bool showNoMedia = false;

  /// Thumbnail frame strategy: 'first' | 'position' | 'hybrid'.
  String thumbStrategy = 'position';

  /// Fraction of the video duration (0..1) used by 'position' / 'hybrid'.
  double thumbPosition = 0.5;
  final Set<String> favorites = <String>{};

  Map<String, Object?> toJson() => {
        'viewMode': viewMode,
        'sortKey': sortKey,
        'favoritesOnly': favoritesOnly,
        'folderView': folderView,
        'showNoMedia': showNoMedia,
        'thumbStrategy': thumbStrategy,
        'thumbPosition': thumbPosition,
        'favorites': favorites.toList(),
      };

  void applyJson(Map<String, Object?> j) {
    viewMode = j['viewMode'] as String? ?? viewMode;
    sortKey = j['sortKey'] as String? ?? sortKey;
    favoritesOnly = j['favoritesOnly'] as bool? ?? favoritesOnly;
    folderView = j['folderView'] as bool? ?? folderView;
    showNoMedia = j['showNoMedia'] as bool? ?? showNoMedia;
    thumbStrategy = j['thumbStrategy'] as String? ?? thumbStrategy;
    thumbPosition = (j['thumbPosition'] as num?)?.toDouble() ?? thumbPosition;
    final fav = j['favorites'];
    if (fav is List) {
      favorites
        ..clear()
        ..addAll(fav.whereType<String>());
    }
  }
}

/// A saved network source: IPTV playlist or WebDAV / FTP / SMB server.
class NetworkSource {
  NetworkSource({
    required this.id,
    required this.type,
    required this.name,
    required this.url,
    this.username = '',
    this.password = '',
  });

  String id;
  String type; // 'iptv' | 'webdav' | 'ftp' | 'smb'
  String name;
  String url;
  String username;
  String password;

  Map<String, Object?> toJson() => {
        'id': id,
        'type': type,
        'name': name,
        'url': url,
        'username': username,
        'password': password,
      };

  factory NetworkSource.fromJson(Map<String, Object?> j) => NetworkSource(
        id: j['id'] as String? ?? '',
        type: j['type'] as String? ?? 'iptv',
        name: j['name'] as String? ?? '',
        url: j['url'] as String? ?? '',
        username: j['username'] as String? ?? '',
        password: j['password'] as String? ?? '',
      );
}

/// Small persistent store backed by Android SharedPreferences (via `maku/mpv`).
class MakuStore {
  MakuStore._();

  static final MakuStore instance = MakuStore._();

  final HistorySettings settings = HistorySettings();
  final PlayerSettings player = PlayerSettings();
  final LibrarySettings library = LibrarySettings();
  final Map<String, HistoryEntry> history = {};
  final Map<String, HistoryEntry> networkHistory = {};
  final List<NetworkSource> networkSources = [];

  /// App theme mode: 'system' (follow system light/dark), 'light' or 'dark'.
  final ValueNotifier<String> themeMode = ValueNotifier<String>('system');

  /// Whether the user closed the "有 N 项功能未开启" banner on the Settings page.
  bool featureBannerDismissed = false;

  bool _loaded = false;

  Future<void> load() async {
    if (_loaded) return;
    try {
      final raw = await MakuMpv.instance.storageGet('settings');
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, Object?>) {
          settings.applyJson(decoded);
          player.applyJson(decoded);
          player.sub.applyJson(decoded);
          final tm = decoded['themeMode'] as String?;
          if (tm == 'system' || tm == 'light' || tm == 'dark') themeMode.value = tm!;
        }
      }
    } catch (_) {}
    try {
      final raw = await MakuMpv.instance.storageGet('history');
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, Object?>) {
          decoded.forEach((key, value) {
            if (value is Map<String, Object?>) history[key] = HistoryEntry.fromJson(value);
          });
        }
      }
    } catch (_) {}
    try {
      final raw = await MakuMpv.instance.storageGet('networkHistory');
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, Object?>) {
          decoded.forEach((key, value) {
            if (value is Map<String, Object?>) {
              networkHistory[key] = HistoryEntry.fromJson(value);
            }
          });
        }
      }
    } catch (_) {}
    try {
      final raw = await MakuMpv.instance.storageGet('library');
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, Object?>) library.applyJson(decoded);
      }
    } catch (_) {}
    try {
      final raw = await MakuMpv.instance.storageGet('network');
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          networkSources
            ..clear()
            ..addAll(decoded
                .whereType<Map<String, Object?>>()
                .map(NetworkSource.fromJson));
        }
      }
    } catch (_) {}
    try {
      featureBannerDismissed =
          await MakuMpv.instance.storageGet('featureBannerDismissed') == '1';
    } catch (_) {}
    await _pruneNetworkHistory();
    _loaded = true;
  }

  Future<void> saveFeatureBannerDismissed() async {
    try {
      await MakuMpv.instance.storageSet(
        'featureBannerDismissed',
        featureBannerDismissed ? '1' : '0',
      );
    } catch (_) {}
  }

  Future<void> saveNetwork() async {
    try {
      await MakuMpv.instance.storageSet(
        'network',
        jsonEncode(networkSources.map((s) => s.toJson()).toList()),
      );
    } catch (_) {}
  }

  Future<void> saveLibrary() async {
    try {
      await MakuMpv.instance.storageSet('library', jsonEncode(library.toJson()));
    } catch (_) {}
  }

  Future<void> saveSettings() async {
    try {
      await MakuMpv.instance.storageSet(
        'settings',
        jsonEncode({
          ...settings.toJson(),
          ...player.toJson(),
          ...player.sub.toJson(),
          'themeMode': themeMode.value,
        }),
      );
    } catch (_) {}
  }

  Future<void> setThemeMode(String mode) async {
    if (mode != 'system' && mode != 'light' && mode != 'dark') return;
    if (themeMode.value == mode) return;
    themeMode.value = mode;
    await saveSettings();
  }

  Future<void> saveHistory(String path, HistoryEntry entry) async {
    entry.updatedAt = DateTime.now().millisecondsSinceEpoch;
    history[path] = entry;
    await _persistHistory();
  }

  Future<void> removeHistory(String path) async {
    history.remove(path);
    await _persistHistory();
  }

  Future<void> clearHistory() async {
    history.clear();
    for (final e in networkHistory.values) {
      _deleteThumbnail(e);
    }
    networkHistory.clear();
    await _persistHistory();
    await _persistNetworkHistory();
  }

  Future<void> saveNetworkHistory(String key, HistoryEntry entry) async {
    entry.updatedAt = DateTime.now().millisecondsSinceEpoch;
    final old = networkHistory[key];
    if (entry.thumbnailPath.isEmpty && old != null) {
      entry.thumbnailPath = old.thumbnailPath;
    }
    networkHistory[key] = entry;
    if (networkHistory.length > 100) {
      final ordered = networkHistory.entries.toList()
        ..sort((a, b) => b.value.updatedAt.compareTo(a.value.updatedAt));
      // Entries dropped by the cap are gone for good: delete their cached
      // thumbnails too, otherwise files/history_thumbs grows without bound.
      for (final dropped in ordered.skip(100)) {
        _deleteThumbnail(dropped.value);
      }
      networkHistory
        ..clear()
        ..addEntries(ordered.take(100));
    }
    await _persistNetworkHistory();
  }

  Future<void> removeNetworkHistory(String key) async {
    _deleteThumbnail(networkHistory.remove(key));
    await _persistNetworkHistory();
  }

  Future<void> setNetworkHistoryThumbnail(String key, String path) async {
    final entry = networkHistory[key];
    if (entry == null) return;
    entry.thumbnailPath = path;
    await _persistNetworkHistory();
  }

  /// Drops saved-source history whose NetworkSource was deleted or changed
  /// protocol, so every displayed network record can still be resolved.
  Future<void> removeNetworkHistoryForSource(String sourceId) async {
    final removed = <HistoryEntry>[];
    networkHistory.removeWhere((_, e) {
      if (_isSourceBackedKind(e.kind) && e.sourceId == sourceId) {
        removed.add(e);
        return true;
      }
      return false;
    });
    if (removed.isNotEmpty) {
      for (final e in removed) {
        _deleteThumbnail(e);
      }
      await _persistNetworkHistory();
    }
  }

  Future<void> pruneNetworkHistory() => _pruneNetworkHistory();

  static bool _isSourceBackedKind(String kind) =>
      kind == 'webdav' || kind == 'ftp' || kind == 'smb';

  Future<void> _pruneNetworkHistory() async {
    final removed = <HistoryEntry>[];
    networkHistory.removeWhere((_, e) {
      if (!_isSourceBackedKind(e.kind)) return false;
      final stale =
          !networkSources.any((s) => s.id == e.sourceId && s.type == e.kind);
      if (stale) removed.add(e);
      return stale;
    });
    if (removed.isNotEmpty) {
      for (final e in removed) {
        _deleteThumbnail(e);
      }
      await _persistNetworkHistory();
    }
  }

  static void _deleteThumbnail(HistoryEntry? entry) {
    final path = entry?.thumbnailPath ?? '';
    if (path.isEmpty) return;
    try {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  Future<void> _persistHistory() async {
    try {
      final encoded = history.map((key, value) => MapEntry(key, value.toJson()));
      await MakuMpv.instance.storageSet('history', jsonEncode(encoded));
    } catch (_) {}
  }

  Future<void> _persistNetworkHistory() async {
    try {
      final encoded =
          networkHistory.map((key, value) => MapEntry(key, value.toJson()));
      await MakuMpv.instance.storageSet('networkHistory', jsonEncode(encoded));
    } catch (_) {}
  }
}
