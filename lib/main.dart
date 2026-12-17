import 'package:material_ui/material_ui.dart';

import 'format.dart';
import 'mpv.dart';
import 'player_page.dart';
import 'settings_page.dart';
import 'store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await MakuStore.instance.load();
  runApp(const MakuApp());
}

class MakuApp extends StatelessWidget {
  const MakuApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Maku',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.indigo,
          brightness: Brightness.dark,
        ),
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  List<VideoItem>? _videos;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final videos = await MakuMpv.instance.listVideos();
      if (!mounted) return;
      setState(() {
        _videos = videos;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Maku'),
        actions: [
          IconButton(
            onPressed: _refresh,
            icon: const Icon(Icons.refresh),
            tooltip: '刷新',
          ),
          IconButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
            ),
            icon: const Icon(Icons.settings_outlined),
            tooltip: '设置',
          ),
        ],
      ),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('Failed to load videos: $_error', textAlign: TextAlign.center),
        ),
      );
    }
    final videos = _videos;
    if (videos == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (videos.isEmpty) {
      return const Center(child: Text('No videos found'));
    }
    return ListView.separated(
      itemCount: videos.length,
      separatorBuilder: (context, index) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final v = videos[index];
        final entry = MakuStore.instance.history[v.path];
        final watched = entry != null && entry.position > 1
            ? ' · 看到 ${formatDuration(Duration(milliseconds: (entry.position * 1000).round()))}'
            : '';
        return ListTile(
          leading: const Icon(Icons.movie_outlined),
          title: Text(v.name, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            '${formatDuration(Duration(milliseconds: v.durationMs))} · '
            '${formatBytes(v.sizeBytes)} · ${v.width}x${v.height}$watched',
          ),
          onTap: () async {
            await Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => PlayerPage(
                  path: v.path,
                  title: v.name,
                  playlist: _folderPlaylist(videos, v),
                ),
              ),
            );
            if (mounted) setState(() {});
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
