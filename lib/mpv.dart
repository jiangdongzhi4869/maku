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
  });

  final String path;
  final String name;
  final int durationMs;
  final int sizeBytes;
  final int width;
  final int height;

  factory VideoItem.fromMap(Map<Object?, Object?> m) => VideoItem(
        path: (m['path'] as String?) ?? '',
        name: (m['name'] as String?) ?? '',
        durationMs: (m['durationMs'] as num?)?.toInt() ?? 0,
        sizeBytes: (m['size'] as num?)?.toInt() ?? 0,
        width: (m['width'] as num?)?.toInt() ?? 0,
        height: (m['height'] as num?)?.toInt() ?? 0,
      );
}

/// Bridge to the Android libmpv engine (`maku/mpv` method channel).
class MakuMpv {
  MakuMpv._();

  static final MakuMpv instance = MakuMpv._();

  /// Shared channel; the player page also listens for property events on it.
  static const MethodChannel channel = MethodChannel('maku/mpv');

  Future<void> init() => channel.invokeMethod<void>('init');

  Future<void> load(String path) => channel.invokeMethod<void>('load', {'path': path});

  Future<void> setPause(bool pause) => channel.invokeMethod<void>('setPause', {'pause': pause});

  Future<void> seek(double position) =>
      channel.invokeMethod<void>('seek', {'position': position});

  Future<void> command(List<String> args) =>
      channel.invokeMethod<void>('command', {'args': args});

  Future<void> release() => channel.invokeMethod<void>('release');

  Future<List<VideoItem>> listVideos() async {
    final raw = await channel.invokeMethod<List<Object?>>('listVideos');
    return (raw ?? const <Object?>[])
        .whereType<Map<Object?, Object?>>()
        .map(VideoItem.fromMap)
        .toList(growable: false);
  }
}
