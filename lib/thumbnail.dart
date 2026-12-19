import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'mpv.dart';

/// Requests video thumbnails from the Android side on demand and remembers
/// the result, so list rebuilds do not re-query the same video.
class VideoThumbnails {
  VideoThumbnails._();

  static final VideoThumbnails instance = VideoThumbnails._();

  final Map<String, Future<String?>> _cache = {};

  Future<String?> pathFor(String videoPath) {
    return _cache.putIfAbsent(videoPath, () async {
      try {
        return await MakuMpv.instance.thumbnail(videoPath);
      } catch (_) {
        return null;
      }
    });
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
  });

  final String path;

  /// Portrait videos are letterboxed (like Reex); landscape ones fill the box.
  final bool portrait;

  /// Always letterbox (used by the Reex-style grid cards).
  final bool contain;
  final double iconSize;

  /// Optional small label drawn in the bottom-left corner (watched/total time).
  final String? overlayText;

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
          future: VideoThumbnails.instance.pathFor(path),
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
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                height: 1.0,
                fontWeight: FontWeight.w500,
                shadows: [
                  Shadow(color: Colors.black87, blurRadius: 1, offset: Offset(0, 1)),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
