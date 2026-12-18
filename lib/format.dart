/// Formats a duration as H:MM:SS or M:SS.
String formatDuration(Duration d) {
  final totalSeconds = d.inSeconds < 0 ? 0 : d.inSeconds;
  final h = totalSeconds ~/ 3600;
  final m = (totalSeconds % 3600) ~/ 60;
  final s = totalSeconds % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  if (h > 0) return '$h:${two(m)}:${two(s)}';
  return '$m:${two(s)}';
}

/// Formats a byte count as KB / MB / GB.
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  double value = bytes.toDouble();
  int unit = -1;
  do {
    value /= 1024;
    unit++;
  } while (value >= 1024 && unit < units.length - 1);
  return '${value.toStringAsFixed(value >= 100 ? 0 : 1)} ${units[unit]}';
}

/// Best-effort display name for a URL: its last path segment, else the host.
String urlDisplayName(String url) {
  final u = Uri.tryParse(url);
  if (u != null) {
    final segs = u.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segs.isNotEmpty) return segs.last;
    if (u.host.isNotEmpty) return u.host;
  }
  return url;
}

const Set<String> kVideoExtensions = {
  'mp4', 'm4v', 'mkv', 'mov', 'avi', 'wmv', 'flv', 'webm', 'ts', 'm2ts',
  'mts', 'mpg', 'mpeg', '3gp', 'rmvb', 'rm', 'vob', 'ogv', 'asf', 'f4v', 'divx',
};

/// Whether [name] looks like a video file by its extension.
bool isVideoFileName(String name) {
  final i = name.lastIndexOf('.');
  if (i < 0 || i == name.length - 1) return false;
  return kVideoExtensions.contains(name.substring(i + 1).toLowerCase());
}
