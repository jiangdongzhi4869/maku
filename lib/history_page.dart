import 'package:material_ui/material_ui.dart';

import 'format.dart';
import 'mpv.dart';
import 'player_page.dart';
import 'store.dart';

/// Playback history page: videos with saved progress, newest first.
class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key});

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  List<VideoItem>? _videos;
  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final videos = await MakuMpv.instance.listVideos();
      if (!mounted) return;
      setState(() {
        _videos = videos;
        _loadFailed = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _videos = const [];
        _loadFailed = true;
      });
    }
  }

  VideoItem? _videoFor(String path) {
    final videos = _videos;
    if (videos == null) return null;
    for (final v in videos) {
      if (v.path == path) return v;
    }
    return null;
  }

  Future<void> _open(VideoItem v) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerPage(
          path: v.path,
          title: v.name,
          playlist: _folderPlaylist(_videos ?? [v], v),
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _remove(String path, String name) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除播放记录'),
        content: Text('删除“$name”的播放记录？'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('删除')),
        ],
      ),
    );
    if (ok != true) return;
    await MakuStore.instance.removeHistory(path);
    if (mounted) setState(() {});
  }

  Future<void> _clearAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空播放记录'),
        content: const Text('确定清空全部播放记录？'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('清空')),
        ],
      ),
    );
    if (ok != true) return;
    await MakuStore.instance.clearHistory();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final entries = MakuStore.instance.history.entries
        .where((e) => e.value.updatedAt > 0 || e.value.position > 1)
        .toList()
      ..sort((a, b) => b.value.updatedAt.compareTo(a.value.updatedAt));
    return Scaffold(
      appBar: AppBar(
        title: const Text('播放记录'),
        actions: [
          if (entries.isNotEmpty)
            IconButton(
              tooltip: '清空全部',
              icon: const Icon(Icons.delete_sweep_outlined),
              onPressed: _clearAll,
            ),
        ],
      ),
      body: _buildBody(context, entries),
    );
  }

  Widget _buildBody(BuildContext context, List<MapEntry<String, HistoryEntry>> entries) {
    if (_videos == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (entries.isEmpty) {
      return const Center(child: Text('还没有播放记录'));
    }
    return ListView.separated(
      itemCount: entries.length,
      separatorBuilder: (context, index) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final path = entries[index].key;
        final e = entries[index].value;
        final v = _videoFor(path);
        final name = v?.name ?? path.split('/').last;
        final totalMs = v?.durationMs ?? 0;
        final posMs = (e.position * 1000).round();
        final progress = totalMs > 0 ? (posMs / totalMs).clamp(0.0, 1.0) : 0.0;
        final posText = formatDuration(Duration(milliseconds: posMs));
        final totalText =
            totalMs > 0 ? ' / ${formatDuration(Duration(milliseconds: totalMs))}' : '';
        final missing = v == null && !_loadFailed;
        final info = '看到 $posText$totalText'
            '${progress > 0 ? ' · ${(progress * 100).round()}%' : ''}'
            '${missing ? ' · 文件不可用' : ''}';
        return ListTile(
          leading: Icon(
            v != null ? Icons.movie_outlined : Icons.videocam_off_outlined,
            color: v != null ? null : Theme.of(context).disabledColor,
          ),
          title: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(info),
              if (progress > 0) ...[
                const SizedBox(height: 6),
                LinearProgressIndicator(value: progress, minHeight: 3),
              ],
            ],
          ),
          trailing: IconButton(
            tooltip: '删除记录',
            icon: const Icon(Icons.delete_outline),
            onPressed: () => _remove(path, name),
          ),
          onTap: v != null
              ? () => _open(v)
              : () {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('视频文件已不存在')),
                  );
                },
        );
      },
    );
  }

  /// Videos sharing the current video's folder, sorted by name.
  static List<VideoItem> _folderPlaylist(List<VideoItem> all, VideoItem current) {
    String dirOf(String p) {
      final i = p.lastIndexOf('/');
      return i < 0 ? '' : p.substring(0, i);
    }

    final dir = dirOf(current.path);
    final items = all.where((v) => dirOf(v.path) == dir).toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return items.isEmpty ? [current] : items;
  }
}
