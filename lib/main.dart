import 'package:material_ui/material_ui.dart';

import 'format.dart';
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

  /// Original dark look (unchanged).
  static final ThemeData _darkTheme = ThemeData(
    colorScheme: ColorScheme.fromSeed(
      seedColor: Colors.indigo,
      brightness: Brightness.dark,
    ),
  );

  /// Light theme with soft off-white surfaces (not pure white) to avoid eye
  /// strain; indigo seed, dark warm-gray text.
  static final ThemeData _lightTheme = ThemeData(
    colorScheme: ColorScheme.fromSeed(
      seedColor: Colors.indigo,
      brightness: Brightness.light,
    ).copyWith(
      surface: const Color(0xFFF2EFE9),
      onSurface: const Color(0xFF1F1D1A),
      onSurfaceVariant: const Color(0xFF5B574F),
      surfaceDim: const Color(0xFFDDD8CF),
      surfaceBright: const Color(0xFFF8F5F0),
      surfaceContainerLowest: const Color(0xFFF7F4EE),
      surfaceContainerLow: const Color(0xFFF2EFE9),
      surfaceContainer: const Color(0xFFECE8E0),
      surfaceContainerHigh: const Color(0xFFE5E1D8),
      surfaceContainerHighest: const Color(0xFFDED9D0),
      outline: const Color(0xFF8A857C),
      outlineVariant: const Color(0xFFCBC5BA),
    ),
    scaffoldBackgroundColor: const Color(0xFFF2EFE9),
  );

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: MakuStore.instance.themeMode,
      builder: (context, mode, _) {
        final themeMode = switch (mode) {
          'light' => ThemeMode.light,
          'dark' => ThemeMode.dark,
          _ => ThemeMode.system,
        };
        return MaterialApp(
          title: 'Maku',
          debugShowCheckedModeBanner: false,
          theme: _lightTheme,
          darkTheme: _darkTheme,
          themeMode: themeMode,
          home: const RootShell(),
        );
      },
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
  final GlobalKey<SettingsPageState> _settingsKey = GlobalKey<SettingsPageState>();

  void _selectTab(int i) {
    setState(() => _tab = i);
    if (i == 0) {
      // Re-scan the library when returning to Home (e.g. after toggling the
      // .nomedia scan setting in Settings).
      _homeKey.currentState?._refresh();
    } else if (i == 2) {
      // Re-check which manual permissions are still missing.
      _settingsKey.currentState?.refreshPermissions();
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
            SettingsPage(key: _settingsKey),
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

  /// Folder currently opened while folder view is active; null = folder list.
  String? _openFolder;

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

  void _toggleFolderView() {
    setState(() {
      _lib.folderView = !_lib.folderView;
      if (!_lib.folderView) _openFolder = null;
    });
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

  /// Vertical position of the favorite star as a fraction of the thumbnail
  /// height (same proportion in list thumbnails and grid cards), right edge.
  static const double _kStarHeightFraction = 0.635;

  /// 14dp star centered in a 32dp touch target, right-aligned inside the
  /// thumbnail. Favorited = amber filled with a 1px shadow; otherwise a plain
  /// white outline star without shadow.
  Widget _starButton(VideoItem v, bool fav) {
    return SizedBox(
      width: 32,
      height: 32,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _toggleFavorite(v.path),
        child: Center(
          child: Icon(
            fav ? Icons.star : Icons.star_border,
            size: 14,
            color: fav ? Colors.amber : Colors.white,
          ),
        ),
      ),
    );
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
    final inFolder = _lib.folderView && _openFolder != null;
    return PopScope(
      canPop: !inFolder,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && inFolder) setState(() => _openFolder = null);
      },
      child: Scaffold(
        appBar: AppBar(
          leading: inFolder
              ? IconButton(
                  tooltip: '返回文件夹列表',
                  icon: const Icon(Icons.arrow_back),
                  onPressed: () => setState(() => _openFolder = null),
                )
              : null,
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
              : Text(inFolder ? _folderName(_openFolder!) : 'Maku'),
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
                    tooltip: _lib.folderView ? '全部视频' : '文件夹视图',
                    icon: Icon(_lib.folderView ? Icons.folder : Icons.folder_outlined),
                    color: _lib.folderView ? Theme.of(context).colorScheme.primary : null,
                    onPressed: _toggleFolderView,
                  ),
                  IconButton(
                    tooltip: _lib.viewMode == 'grid' ? '列表视图' : '网格视图',
                    icon: Icon(_lib.viewMode == 'grid' ? Icons.view_list : Icons.grid_view),
                    onPressed: _toggleViewMode,
                  ),
                ],
        ),
        body: _buildBody(context),
      ),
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
    if (_lib.folderView) {
      final openDir = _openFolder;
      final folderExists =
          openDir != null && videos.any((v) => _dirOf(v.path) == openDir);
      if (openDir != null && folderExists) {
        final folderVideos = _visibleVideos(
          videos.where((v) => _dirOf(v.path) == openDir).toList(),
        );
        if (folderVideos.isEmpty) {
          return Center(child: Text(_emptyMessage()));
        }
        return _lib.viewMode == 'grid'
            ? _buildGrid(context, folderVideos, videos)
            : _buildList(context, folderVideos, videos);
      }
      final groups = <String, List<VideoItem>>{};
      for (final v in visible) {
        groups.putIfAbsent(_dirOf(v.path), () => []).add(v);
      }
      if (groups.isEmpty) {
        return Center(child: Text(_emptyMessage()));
      }
      final dirs = groups.keys.toList()
        ..sort((a, b) => _compareFolders(a, b, groups));
      final folderContent = _lib.viewMode == 'grid'
          ? _buildFolderGrid(context, dirs, groups)
          : _buildFolderList(context, dirs, groups);
      final recent = _query.trim().isEmpty ? _recentVideos(videos) : const <VideoItem>[];
      if (recent.isEmpty) return folderContent;
      return Column(
        children: [
          _buildRecentSection(context, recent, videos),
          const Divider(height: 1),
          Expanded(child: folderContent),
        ],
      );
    }
    if (visible.isEmpty) {
      return Center(child: Text(_emptyMessage()));
    }
    final content = _lib.viewMode == 'grid'
        ? _buildGrid(context, visible, videos)
        : _buildList(context, visible, videos);
    final recent = _query.trim().isEmpty ? _recentVideos(videos) : const <VideoItem>[];
    if (recent.isEmpty) return content;
    return Column(
      children: [
        _buildRecentSection(context, recent, videos),
        const Divider(height: 1),
        Expanded(child: content),
      ],
    );
  }

  static String _dirOf(String path) {
    final i = path.lastIndexOf('/');
    return i < 0 ? '' : path.substring(0, i);
  }

  static String _folderName(String dir) {
    if (dir.isEmpty) return '/';
    final i = dir.lastIndexOf('/');
    return i < 0 ? dir : dir.substring(i + 1);
  }

  String _emptyMessage() {
    final onlyFav = _lib.favoritesOnly && _query.trim().isEmpty;
    return onlyFav ? '还没有收藏的视频' : '没有匹配的视频';
  }

  int _compareFolders(String a, String b, Map<String, List<VideoItem>> groups) {
    final la = groups[a]!;
    final lb = groups[b]!;
    int cmp;
    switch (_lib.sortKey) {
      case 'duration':
        cmp = lb
            .fold<int>(0, (s, v) => s + v.durationMs)
            .compareTo(la.fold<int>(0, (s, v) => s + v.durationMs));
      case 'size':
        cmp = lb
            .fold<int>(0, (s, v) => s + v.sizeBytes)
            .compareTo(la.fold<int>(0, (s, v) => s + v.sizeBytes));
      case 'recent':
        final tb = lb.fold<int>(
          0,
          (m, v) => (MakuStore.instance.history[v.path]?.updatedAt ?? 0) > m
              ? MakuStore.instance.history[v.path]!.updatedAt
              : m,
        );
        final ta = la.fold<int>(
          0,
          (m, v) => (MakuStore.instance.history[v.path]?.updatedAt ?? 0) > m
              ? MakuStore.instance.history[v.path]!.updatedAt
              : m,
        );
        cmp = tb.compareTo(ta);
      default:
        cmp = _folderName(a).toLowerCase().compareTo(_folderName(b).toLowerCase());
    }
    if (cmp != 0) return cmp;
    return a.toLowerCase().compareTo(b.toLowerCase());
  }

  Widget _buildFolderList(
    BuildContext context,
    List<String> dirs,
    Map<String, List<VideoItem>> groups,
  ) {
    final theme = Theme.of(context);
    return ListView.separated(
      itemCount: dirs.length,
      separatorBuilder: (context, index) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final dir = dirs[index];
        final items = groups[dir]!;
        // 84x47.25 folder cover (Reex size) made from the first four videos
        // (2x2, each cell stays 16:9).
        return InkWell(
          onTap: () => setState(() => _openFolder = dir),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                _folderThumb(context, items),
                const SizedBox(width: 16),
                Expanded(
                  child: SizedBox(
                    height: 47.25,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _folderName(dir),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            fontSize: 15,
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                        Text(
                          '${items.length} 个视频 · $dir',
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

  Widget _folderThumb(BuildContext context, List<VideoItem> items) {
    const width = 84.0;
    const height = 47.25;
    return SizedBox(
      width: width,
      height: height,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: _folderCover(context, items, iconSize: 16),
      ),
    );
  }

  Widget _buildFolderGrid(
    BuildContext context,
    List<String> dirs,
    Map<String, List<VideoItem>> groups,
  ) {
    const textStyle = TextStyle(
      color: Colors.white,
      fontSize: 11,
      height: 1.25,
      fontWeight: FontWeight.w400,
    );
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
          itemCount: dirs.length,
          itemBuilder: (context, index) {
            final dir = dirs[index];
            final items = groups[dir]!;
            return Card(
              margin: EdgeInsets.zero,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => setState(() => _openFolder = dir),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _folderCover(context, items, iconSize: 28),
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Text(
                          _folderName(dir),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: textStyle,
                        ),
                      ),
                    ),
                    Positioned(
                      right: 8,
                      bottom: 4,
                      child: Text('${items.length} 个视频', style: textStyle),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// 2x2 cover built from up to the first four videos; a single video fills
  /// the whole cover. Each cell keeps the 16:9 aspect of the cover.
  Widget _folderCover(BuildContext context, List<VideoItem> items, {required double iconSize}) {
    final cs = Theme.of(context).colorScheme;
    final thumbs = items.take(4).toList();
    Widget cell(VideoItem? v) {
      if (v == null) {
        return ColoredBox(
          color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
        );
      }
      return VideoThumbnail(
        path: v.path,
        portrait: v.height > v.width,
        contain: true,
        iconSize: iconSize,
        strategy: _lib.thumbStrategy,
        position: _lib.thumbPosition,
      );
    }

    if (thumbs.length == 1) return cell(thumbs[0]);
    final cells = <VideoItem?>[
      ...thumbs,
      for (var i = thumbs.length; i < 4; i++) null,
    ];
    return Column(
      children: [
        Expanded(
          child: Row(
            children: [
              Expanded(child: cell(cells[0])),
              Expanded(child: cell(cells[1])),
            ],
          ),
        ),
        Expanded(
          child: Row(
            children: [
              Expanded(child: cell(cells[2])),
              Expanded(child: cell(cells[3])),
            ],
          ),
        ),
      ],
    );
  }

  /// Recently played videos (newest first) that still exist in [videos].
  List<VideoItem> _recentVideos(List<VideoItem> videos) {
    final byPath = {for (final v in videos) v.path: v};
    final entries = MakuStore.instance.history.entries
        .where((e) =>
            (e.value.updatedAt > 0 || e.value.position > 1) &&
            byPath.containsKey(e.key))
        .toList()
      ..sort((a, b) => b.value.updatedAt.compareTo(a.value.updatedAt));
    return [for (final e in entries.take(12)) byPath[e.key]!];
  }

  Widget _buildRecentSection(
    BuildContext context,
    List<VideoItem> recent,
    List<VideoItem> all,
  ) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 16, right: 16),
            child: Text('继续观看', style: theme.textTheme.titleSmall),
          ),
          SizedBox(
            height: 63,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: recent.length,
              separatorBuilder: (context, index) => const SizedBox(width: 12),
              itemBuilder: (context, index) => _recentCard(context, recent[index], all),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _removeRecent(String path) async {
    await MakuStore.instance.removeHistory(path);
    if (mounted) setState(() {});
  }

  /// Long-press dialog: full filename, playback info and a delete action.
  Future<void> _showVideoInfo(VideoItem v) async {
    final entry = MakuStore.instance.history[v.path];
    final totalSec = v.durationMs ~/ 1000;
    String watchText;
    if (entry == null || (entry.position <= 0 && entry.updatedAt == 0)) {
      watchText = '未观看';
    } else {
      final watched = entry.position.floor().clamp(0, totalSec > 0 ? totalSec : 1 << 30);
      watchText = totalSec > 0
          ? '${_clock(watched)} / ${_clock(totalSec)}（${(watched / totalSec * 100).clamp(0, 100).round()}%）'
          : _clock(watched);
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        Widget row(String label, String value) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 72,
                    child: Text(
                      label,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Expanded(child: Text(value, style: theme.textTheme.bodyMedium)),
                ],
              ),
            );
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.9),
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
                    child: SelectableText(v.name, style: theme.textTheme.titleMedium),
                  ),
                  row('时长', formatDuration(Duration(milliseconds: v.durationMs))),
                  row('大小', formatBytes(v.sizeBytes)),
                  row(
                    '分辨率',
                    v.width > 0 && v.height > 0 ? '${v.width}x${v.height}' : '未知',
                  ),
                  row('观看进度', watchText),
                  row('文件路径', v.path),
                  const Divider(height: 20),
                  ListTile(
                    leading: Icon(Icons.delete_outline, color: theme.colorScheme.error),
                    title: Text('删除视频', style: TextStyle(color: theme.colorScheme.error)),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      _confirmDeleteVideo(v);
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _confirmDeleteVideo(VideoItem v) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除视频'),
        content: Text('确定删除“${v.name}”？\n视频文件将从设备存储中移除。'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('删除')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final deleted = await MakuMpv.instance.deleteVideo(v.path);
      if (!deleted) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('删除失败：无法删除该文件')),
          );
        }
        return;
      }
      await MakuStore.instance.removeHistory(v.path);
      if (_lib.favorites.remove(v.path)) await MakuStore.instance.saveLibrary();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已删除 ${v.name}')),
      );
      _refresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('删除失败：$e')),
        );
      }
    }
  }

  Widget _recentCard(BuildContext context, VideoItem v, List<VideoItem> all) {
    final cs = Theme.of(context).colorScheme;
    const width = 112.0;
    return SizedBox(
      width: width,
      height: width * 9 / 16,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => _openPlayer(v, all),
        onLongPress: () => _removeRecent(v.path),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Stack(
            fit: StackFit.expand,
            children: [
              VideoThumbnail(
                path: v.path,
                portrait: v.height > v.width,
                iconSize: 24,
                overlayText: _thumbTimeLabel(v),
                overlayFontSize: 9,
                strategy: _lib.thumbStrategy,
                position: _lib.thumbPosition,
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(5, 4, 5, 0),
                  child: Text(
                    v.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 9,
                      height: 1.25,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                ),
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
                    child: ColoredBox(color: cs.primary),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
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
          onLongPress: () => _showVideoInfo(v),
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
                                strategy: _lib.thumbStrategy,
                                position: _lib.thumbPosition,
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
                        right: 0,
                        top: 72 * _kStarHeightFraction - 16,
                        child: _starButton(v, fav),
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
        onLongPress: () => _showVideoInfo(v),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final starTop =
                (constraints.maxHeight * _kStarHeightFraction - 16).clamp(0.0, constraints.maxHeight - 32);
            return Stack(
              fit: StackFit.expand,
              children: [
                VideoThumbnail(
                  path: v.path,
                  portrait: v.height > v.width,
                  contain: true,
                  iconSize: 40,
                  strategy: _lib.thumbStrategy,
                  position: _lib.thumbPosition,
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(
                      v.name,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: titleStyle,
                    ),
                  ),
                ),
                Positioned(
                  right: 0,
                  top: starTop,
                  child: _starButton(v, fav),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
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
              ],
            );
          },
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
