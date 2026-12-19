import 'package:material_ui/material_ui.dart';

import 'format.dart';
import 'history_page.dart';
import 'mpv.dart';
import 'network_page.dart';
import 'player_page.dart';
import 'settings_page.dart';
import 'store.dart';
import 'thumbnail.dart';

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
      builder: (context, child) => ValueListenableBuilder<bool>(
        valueListenable: playerUpsideDown,
        builder: (context, upsideDown, _) => RotatedBox(
          quarterTurns: upsideDown ? 2 : 0,
          child: child ?? const SizedBox.shrink(),
        ),
      ),
      home: const RootShell(),
    );
  }
}

/// Root shell: bottom navigation between 首页 / 网络 / 设置.
class RootShell extends StatefulWidget {
  const RootShell({super.key});

  @override
  State<RootShell> createState() => _RootShellState();
}

class _RootShellState extends State<RootShell> {
  int _tab = 0;
  final GlobalKey<_HomePageState> _homeKey = GlobalKey<_HomePageState>();

  void _selectTab(int i) {
    setState(() => _tab = i);
    if (i == 0) {
      // Re-scan the library when returning to Home (e.g. after toggling the
      // .nomedia scan setting in Settings).
      _homeKey.currentState?._refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _tab == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _tab != 0) setState(() => _tab = 0);
      },
      child: Scaffold(
        body: IndexedStack(
          index: _tab,
          children: [
            HomePage(key: _homeKey),
            const NetworkPage(),
            const SettingsPage(),
          ],
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _tab,
          onDestinationSelected: _selectTab,
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.video_library_outlined),
              selectedIcon: Icon(Icons.video_library),
              label: '首页',
            ),
            NavigationDestination(
              icon: Icon(Icons.lan_outlined),
              selectedIcon: Icon(Icons.lan),
              label: '网络',
            ),
            NavigationDestination(
              icon: Icon(Icons.settings_outlined),
              selectedIcon: Icon(Icons.settings),
              label: '设置',
            ),
          ],
        ),
      ),
    );
  }
}

const Map<String, String> _kSortLabels = {
  'name': '名称 A → Z',
  'recent': '最近播放',
  'duration': '时长（长 → 短）',
  'size': '大小（大 → 小）',
};

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  List<VideoItem>? _videos;
  String? _error;

  bool _searching = false;
  String _query = '';
  final TextEditingController _searchCtrl = TextEditingController();

  LibrarySettings get _lib => MakuStore.instance.library;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final videos = await MakuMpv.instance.listVideos(includeNoMedia: _lib.showNoMedia);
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

  bool _isFav(String path) => _lib.favorites.contains(path);

  void _toggleFavorite(String path) {
    final fav = _lib.favorites;
    setState(() {
      if (!fav.add(path)) fav.remove(path);
    });
    MakuStore.instance.saveLibrary();
  }

  void _toggleViewMode() {
    setState(() => _lib.viewMode = _lib.viewMode == 'grid' ? 'list' : 'grid');
    MakuStore.instance.saveLibrary();
  }

  void _onMenu(String value) {
    if (value == 'refresh') {
      _refresh();
      return;
    }
    setState(() {
      if (value == 'fav') {
        _lib.favoritesOnly = !_lib.favoritesOnly;
      } else if (_kSortLabels.containsKey(value)) {
        _lib.sortKey = value;
      }
    });
    MakuStore.instance.saveLibrary();
  }

  Future<void> _openPlayer(VideoItem v, List<VideoItem> all) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerPage(
          path: v.path,
          title: v.name,
          playlist: _folderPlaylist(all, v),
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  List<VideoItem> _visibleVideos(List<VideoItem> videos) {
    final q = _query.trim().toLowerCase();
    final history = MakuStore.instance.history;
    final list = videos.where((v) {
      if (_lib.favoritesOnly && !_isFav(v.path)) return false;
      if (q.isNotEmpty && !v.name.toLowerCase().contains(q)) return false;
      return true;
    }).toList();
    switch (_lib.sortKey) {
      case 'recent':
        list.sort((a, b) =>
            (history[b.path]?.updatedAt ?? 0).compareTo(history[a.path]?.updatedAt ?? 0));
      case 'duration':
        list.sort((a, b) => b.durationMs.compareTo(a.durationMs));
      case 'size':
        list.sort((a, b) => b.sizeBytes.compareTo(a.sizeBytes));
      default:
        list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    }
    return list;
  }

  static String _clock(int seconds) {
    final s = seconds < 0 ? 0 : seconds;
    final h = s ~/ 3600;
    final m = (s % 3600) ~/ 60;
    final sec = s % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
  }

  /// "watched / total" label drawn on the thumbnail, e.g. 00:12/01:00.
  String _thumbTimeLabel(VideoItem v) {
    final entry = MakuStore.instance.history[v.path];
    final total = v.durationMs ~/ 1000;
    var watched = entry == null ? 0 : entry.position.floor();
    if (watched < 0) watched = 0;
    if (total > 0 && watched > total) watched = total;
    return '${_clock(watched)}/${_clock(total)}';
  }

  /// Fraction of the video already watched (0..1), for the progress line.
  double _watchedFraction(VideoItem v) {
    final entry = MakuStore.instance.history[v.path];
    final total = v.durationMs ~/ 1000;
    if (total <= 0) return 0;
    var watched = entry == null ? 0 : entry.position.floor();
    if (watched < 0) watched = 0;
    if (watched > total) watched = total;
    return watched / total;
  }

  @override
  Widget build(BuildContext context) {
    final filterActive = _lib.favoritesOnly || _lib.sortKey != 'name';
    return Scaffold(
      appBar: AppBar(
        title: _searching
            ? TextField(
                controller: _searchCtrl,
                autofocus: true,
                style: const TextStyle(fontSize: 18),
                decoration: const InputDecoration(
                  hintText: '搜索视频…',
                  border: InputBorder.none,
                ),
                onChanged: (v) => setState(() => _query = v),
              )
            : const Text('Maku'),
        actions: _searching
            ? [
                IconButton(
                  tooltip: '关闭搜索',
                  icon: const Icon(Icons.close),
                  onPressed: () {
                    _searchCtrl.clear();
                    setState(() {
                      _searching = false;
                      _query = '';
                    });
                  },
                ),
              ]
            : [
                IconButton(
                  tooltip: '搜索',
                  icon: const Icon(Icons.search),
                  onPressed: () => setState(() => _searching = true),
                ),
                PopupMenuButton<String>(
                  tooltip: '排序与筛选',
                  icon: Icon(
                    Icons.sort,
                    color: filterActive ? Theme.of(context).colorScheme.primary : null,
                  ),
                  onSelected: _onMenu,
                  itemBuilder: (ctx) => [
                    for (final e in _kSortLabels.entries)
                      PopupMenuItem<String>(
                        value: e.key,
                        child: Row(
                          children: [
                            Icon(
                              _lib.sortKey == e.key
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_unchecked,
                              size: 20,
                            ),
                            const SizedBox(width: 12),
                            Text(e.value),
                          ],
                        ),
                      ),
                    const PopupMenuDivider(),
                    PopupMenuItem<String>(
                      value: 'fav',
                      child: Row(
                        children: [
                          Icon(
                            _lib.favoritesOnly
                                ? Icons.check_box
                                : Icons.check_box_outline_blank,
                            size: 20,
                          ),
                          const SizedBox(width: 12),
                          const Text('只看收藏'),
                        ],
                      ),
                    ),
                    const PopupMenuItem<String>(
                      value: 'refresh',
                      child: Row(
                        children: [
                          Icon(Icons.refresh, size: 20),
                          SizedBox(width: 12),
                          Text('刷新'),
                        ],
                      ),
                    ),
                  ],
                ),
                IconButton(
                  tooltip: _lib.viewMode == 'grid' ? '列表视图' : '网格视图',
                  icon: Icon(_lib.viewMode == 'grid' ? Icons.view_list : Icons.grid_view),
                  onPressed: _toggleViewMode,
                ),
                IconButton(
                  tooltip: '播放记录',
                  icon: const Icon(Icons.history),
                  onPressed: () async {
                    await Navigator.of(context).push(
                      MaterialPageRoute<void>(builder: (_) => const HistoryPage()),
                    );
                    if (mounted) setState(() {});
                  },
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
    final visible = _visibleVideos(videos);
    if (visible.isEmpty) {
      final onlyFav = _lib.favoritesOnly && _query.trim().isEmpty;
      return Center(child: Text(onlyFav ? '还没有收藏的视频' : '没有匹配的视频'));
    }
    return _lib.viewMode == 'grid'
        ? _buildGrid(context, visible, videos)
        : _buildList(context, visible, videos);
  }

  Widget _buildList(BuildContext context, List<VideoItem> visible, List<VideoItem> all) {
    final theme = Theme.of(context);
    return ListView.separated(
      itemCount: visible.length,
      separatorBuilder: (context, index) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final v = visible[index];
        final fav = _isFav(v.path);
        // Not a ListTile: its leading slot is capped at 56dp high, which
        // squashes a 16:9 thumbnail. A plain row lets the 128x72 thumbnail
        // keep its real aspect ratio.
        return InkWell(
          onTap: () => _openPlayer(v, all),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                SizedBox(
                  width: 128,
                  height: 72,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              VideoThumbnail(
                                path: v.path,
                                portrait: v.height > v.width,
                                iconSize: 28,
                                overlayText: _thumbTimeLabel(v),
                              ),
                              Positioned(
                                left: 0,
                                right: 0,
                                bottom: 0,
                                child: SizedBox(
                                  height: 3.5,
                                  child: FractionallySizedBox(
                                    alignment: Alignment.centerLeft,
                                    widthFactor: _watchedFraction(v),
                                    child: ColoredBox(color: theme.colorScheme.primary),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      Positioned(
                        top: 2,
                        right: 2,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _toggleFavorite(v.path),
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Icon(
                              fav ? Icons.star : Icons.star_border,
                              size: 14,
                              color: fav ? Colors.amber : Colors.white,
                              shadows: fav
                                  ? const [
                                      Shadow(color: Colors.black87, blurRadius: 1, offset: Offset(0, 1)),
                                    ]
                                  : null,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  // Same height as the thumbnail: file name hugs the top edge
                  // and size/resolution hug the bottom edge (like Reex).
                  child: SizedBox(
                    height: 72,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          v.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            fontSize: 15,
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                        Text(
                          '${formatBytes(v.sizeBytes)} · ${v.width}x${v.height}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontSize: 13,
                            fontWeight: FontWeight.w400,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildGrid(BuildContext context, List<VideoItem> visible, List<VideoItem> all) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final cols = (constraints.maxWidth / 190).floor().clamp(2, 6);
        return GridView.builder(
          padding: const EdgeInsets.all(16),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            mainAxisSpacing: 16,
            crossAxisSpacing: 16,
            childAspectRatio: 16 / 9,
          ),
          itemCount: visible.length,
          itemBuilder: (context, index) => _gridItem(context, visible[index], all),
        );
      },
    );
  }

  Widget _gridItem(BuildContext context, VideoItem v, List<VideoItem> all) {
    final cs = Theme.of(context).colorScheme;
    final fav = _isFav(v.path);
    final progress = _watchedFraction(v);
    final showResolution = v.width > 0 && v.height > 0;
    const scrim = Color(0x59000000); // black 35%, same as Reex
    const titleStyle = TextStyle(
      color: Colors.white,
      fontSize: 11,
      height: 1.25,
      fontWeight: FontWeight.w400,
    );
    const metaStyle = TextStyle(
      color: Colors.white,
      fontSize: 11,
      height: 1.25,
      fontWeight: FontWeight.w400,
    );
    // Reex-style grid card: full-bleed thumbnail (letterboxed content) with
    // the file name on a translucent top strip and watched/total time +
    // resolution on a translucent bottom strip, plus a watched progress line.
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openPlayer(v, all),
        child: AspectRatio(
          aspectRatio: 1.92,
          child: Stack(
            fit: StackFit.expand,
            children: [
              VideoThumbnail(
                path: v.path,
                portrait: v.height > v.width,
                contain: true,
                iconSize: 40,
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: ColoredBox(
                  color: scrim,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 34, 0),
                    child: Text(
                      v.name,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: titleStyle,
                    ),
                  ),
                ),
              ),
              Positioned(
                top: 2,
                right: 2,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _toggleFavorite(v.path),
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Icon(
                      fav ? Icons.star : Icons.star_border,
                      size: 18,
                      color: fav ? Colors.amber : Colors.white,
                      shadows: fav
                          ? const [
                              Shadow(color: Colors.black87, blurRadius: 1, offset: Offset(0, 1)),
                            ]
                          : null,
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: ColoredBox(
                  color: scrim,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Row(
                          children: [
                            Text(_thumbTimeLabel(v), style: metaStyle),
                            const Spacer(),
                            if (showResolution)
                              Text('${v.width}x${v.height}', style: metaStyle),
                          ],
                        ),
                      ),
                      SizedBox(
                        height: 3.5,
                        width: double.infinity,
                        child: FractionallySizedBox(
                          alignment: Alignment.centerLeft,
                          widthFactor: progress,
                          child: ColoredBox(color: cs.primary),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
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
