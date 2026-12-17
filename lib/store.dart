import 'dart:convert';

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
    this.updatedAt = 0,
  });

  double position;
  double? volume;
  double? speed;
  double? brightness;
  int? subtitleTrackId;
  int? audioTrackId;
  int updatedAt;

  Map<String, Object?> toJson() => {
        'position': position,
        'volume': volume,
        'speed': speed,
        'brightness': brightness,
        'subtitleTrackId': subtitleTrackId,
        'audioTrackId': audioTrackId,
        'updatedAt': updatedAt,
      };

  factory HistoryEntry.fromJson(Map<String, Object?> j) => HistoryEntry(
        position: (j['position'] as num?)?.toDouble() ?? 0,
        volume: (j['volume'] as num?)?.toDouble(),
        speed: (j['speed'] as num?)?.toDouble(),
        brightness: (j['brightness'] as num?)?.toDouble(),
        subtitleTrackId: (j['subtitleTrackId'] as num?)?.toInt(),
        audioTrackId: (j['audioTrackId'] as num?)?.toInt(),
        updatedAt: (j['updatedAt'] as num?)?.toInt() ?? 0,
      );
}

/// Small persistent store backed by Android SharedPreferences (via `maku/mpv`).
class MakuStore {
  MakuStore._();

  static final MakuStore instance = MakuStore._();

  final HistorySettings settings = HistorySettings();
  final PlayerSettings player = PlayerSettings();
  final Map<String, HistoryEntry> history = {};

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
    _loaded = true;
  }

  Future<void> saveSettings() async {
    try {
      await MakuMpv.instance.storageSet(
        'settings',
        jsonEncode({...settings.toJson(), ...player.toJson()}),
      );
    } catch (_) {}
  }

  Future<void> saveHistory(String path, HistoryEntry entry) async {
    entry.updatedAt = DateTime.now().millisecondsSinceEpoch;
    history[path] = entry;
    try {
      final encoded = history.map((key, value) => MapEntry(key, value.toJson()));
      await MakuMpv.instance.storageSet('history', jsonEncode(encoded));
    } catch (_) {}
  }
}
