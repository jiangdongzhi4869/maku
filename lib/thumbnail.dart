import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'mpv.dart';

/// Requests video thumbnails from the Android side on demand and remembers
/// the result, so list rebuilds do not re-query the same video.
class VideoThumbnails {
  VideoThumbnails._();

  static final VideoThumbnails instance = VideoThumbnails._();

  static const int _maxEntries = 256;
  final Map<String, Future<String?>> _cache = {};

  Future<String?> pathFor(
    String videoPath, {
    String strategy = 'position',
    double position = 0.5,
  }) {
    final variant = '$strategy@${(position * 1000).round()}';
    final key = '$videoPath|$variant';
    final cached = _cache[key];
    if (cached != null) return cached;
    final future = () async {
      try {
        final path = await MakuMpv.instance.thumbnail(
          videoPath,
          strategy: strategy,
          position: position,
        );
        // A failed extraction must be retryable on the next build.
        if (path == null) _cache.remove(key);
        return path;
      } catch (_) {
        _cache.remove(key);
        return null;
      }
    }();
    _cache[key] = future;
    while (_cache.length > _maxEntries) {
      _cache.remove(_cache.keys.first);
    }
    return future;
  }
}

/// Video thumbnail generated natively (cached JPEG); shows a placeholder icon
/// while loading or when no thumbnail could be extracted.
class VideoThumbnail extends StatelessWidget {
  const VideoThumbnail({
    super.key,
    required this.path,
    this.portrait = false,
    this.contain = false,
    this.iconSize = 32,
    this.overlayText,
    this.overlayFontSize = 11,
    this.strategy = 'position',
    this.position = 0.5,
  });

  final String path;

  /// Portrait videos are letterboxed (like Reex); landscape ones fill the box.
  final bool portrait;

  /// Always letterbox (used by the Reex-style grid cards).
  final bool contain;
  final double iconSize;

  /// Frame selection for the native thumbnail generator.
  final String strategy;
  final double position;

  /// Optional small label drawn in the bottom-left corner (watched/total time).
  final String? overlayText;
  final double overlayFontSize;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final placeholder = ColoredBox(
      color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
      child: Center(
        child: Icon(
          Icons.movie_outlined,
          size: iconSize,
          color: cs.onSurfaceVariant.withValues(alpha: 0.7),
        ),
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        FutureBuilder<String?>(
          future: VideoThumbnails.instance.pathFor(
            path,
            strategy: strategy,
            position: position,
          ),
          builder: (context, snapshot) {
            final file = snapshot.data;
            if (file == null) return placeholder;
            return ColoredBox(
              // Letterbox bars (portrait in list, contain in grid) are black.
              color: Colors.black,
              child: Image.file(
                File(file),
                fit: (portrait || contain) ? BoxFit.contain : BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (context, error, stackTrace) => placeholder,
              ),
            );
          },
        ),
        if (overlayText != null)
          Positioned(
            left: 5,
            bottom: 5,
            child: Text(
              overlayText!,
              style: TextStyle(
                color: Colors.white,
                fontSize: overlayFontSize,
                height: 1.0,
                fontWeight: FontWeight.w400,
              ),
            ),
          ),
      ],
    );
  }
}
