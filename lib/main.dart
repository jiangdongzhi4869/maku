import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'format.dart';
import 'mpv.dart';
import 'net_browser_page.dart';
import 'network_page.dart';
import 'player_page.dart';
import 'settings_page.dart';
import 'store.dart';
import 'thumbnail.dart';
import 'ui_theme.dart';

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
        backgroundColor: MakuColors.pageBg(context),
        body: IndexedStack(
          index: _tab,
          children: [
            HomePage(key: _homeKey),
            const NetworkPage(),
            SettingsPage(key: _settingsKey),
          ],
        ),
        bottomNavigationBar: NavigationBarTheme(
          data: NavigationBarThemeData(
            backgroundColor: MakuColors.navBar(context),
            indicatorColor: MakuColors.accentSoft2(context),
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            labelTextStyle: WidgetStateProperty.resolveWith((states) {
              final selected = states.contains(WidgetState.selected);
              return TextStyle(
                fontSize: 10.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? MakuColors.accentStrong(context) : MakuColors.muted(context),
              );
            }),
            iconTheme: WidgetStateProperty.resolveWith((states) {
              final selected = states.contains(WidgetState.selected);
              return IconThemeData(
                size: 20,
                color: selected ? MakuColors.accentStrong(context) : MakuColors.muted(context),
              );
            }),
          ),
          child: NavigationBar(
            height: 68,
            selectedIndex: _tab,
            onDestinationSelected: _selectTab,
            destinations: const [
              NavigationDestination(
                icon: Icon(Icons.video_library_outlined),
                selectedIcon: Icon(Icons.video_library),
                label: '首页',
              ),
              NavigationDestination(
                icon: Icon(Icons.cloud_outlined),
                selectedIcon: Icon(Icons.cloud),
                label: '网络',
              ),
              NavigationDestination(
                icon: Icon(Icons.tune_outlined),
                selectedIcon: Icon(Icons.tune),
                label: '设置',
              ),
            ],
          ),
        ),
      ),
    );
  }
}

const Map<String, String> _kSortLabels = {
  'name': '名称 A → Z',
  'recent': '最近播放',
  'duration': '时长',
  'size': '大小',
};

/// One entry in the unified Home playback-history strip: either a local
/// library video or a recorded network playback.
class _RecentEntry {
  _RecentEntry.local(VideoItem v, this.updatedAt)
      : video = v,
        networkKey = null,
        network = null;
  _RecentEntry.network(String key, HistoryEntry entry)
      : video = null,
        networkKey = key,
        network = entry,
        updatedAt = entry.updatedAt;

  final VideoItem? video;
  final String? networkKey;
  final HistoryEntry? network;
  final int updatedAt;
}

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
    final videos = _videos;
    final folderOpen = _lib.folderView &&
        _openFolder != null &&
        videos != null &&
        videos.any((v) => _dirOf(v.path) == _openFolder);
    return PopScope(
      canPop: !(_lib.folderView && _openFolder != null),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _openFolder != null) setState(() => _openFolder = null);
      },
      child: Scaffold(
        backgroundColor: MakuColors.pageBg(context),
        body: SafeArea(
          bottom: false,
          child: folderOpen ? _buildFolderPage(context) : _buildMainPage(context),
        ),
      ),
    );
  }

  Widget _buildMainPage(BuildContext context) {
    return Column(
      children: [
        _buildHeader(context),
        if (_searching) _buildSearchBar(context),
        _buildChipRow(context),
        Expanded(child: _buildBody(context)),
      ],
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '本地媒体库',
                  style: TextStyle(
                    color: MakuColors.muted(context),
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.45,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '首页',
                  style: TextStyle(
                    color: MakuColors.text(context),
                    fontSize: 27,
                    fontWeight: FontWeight.w700,
                    height: 1.15,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Row(
              children: [
                _headerIconButton(
                  context,
                  icon: Icons.search,
                  tooltip: '搜索',
                  active: _searching,
                  onTap: _toggleSearch,
                ),
                const SizedBox(width: 8),
                _headerIconButton(
                  context,
                  icon: Icons.sort,
                  tooltip: '排序与筛选',
                  onTap: _showSortSheet,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _headerIconButton(
    BuildContext context, {
    required IconData icon,
    required String tooltip,
    required VoidCallback? onTap,
    bool active = false,
    bool small = false,
  }) {
    final size = small ? 32.0 : 38.0;
    final radius = small ? 10.0 : 13.0;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: active ? MakuColors.accentSoft(context) : MakuColors.card(context),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: active ? BorderSide.none : BorderSide(color: MakuColors.outline(context)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: size,
            height: size,
            child: Icon(
              icon,
              size: small ? 17 : 19,
              color: onTap == null
                  ? MakuColors.muted(context).withValues(alpha: 0.4)
                  : active
                      ? MakuColors.accentStrong(context)
                      : MakuColors.text(context),
            ),
          ),
        ),
      ),
    );
  }

  void _toggleSearch() {
    setState(() {
      _searching = !_searching;
      if (!_searching) {
        _searchCtrl.clear();
        _query = '';
      }
    });
  }

  Widget _buildSearchBar(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
      child: Row(
        children: [
          Expanded(
            child: Container(
              height: 38,
              decoration: BoxDecoration(
                color: MakuColors.card(context),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: MakuColors.outline(context)),
              ),
              child: Row(
                children: [
                  const SizedBox(width: 10),
                  Icon(Icons.search, size: 16, color: MakuColors.muted(context)),
                  const SizedBox(width: 6),
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      autofocus: true,
                      style: TextStyle(color: MakuColors.text(context), fontSize: 12.5),
                      decoration: InputDecoration(
                        hintText: '搜索视频名称或文件名…',
                        hintStyle: TextStyle(color: MakuColors.muted(context), fontSize: 12.5),
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(vertical: 10),
                      ),
                      onChanged: (v) => setState(() => _query = v),
                    ),
                  ),
                  const SizedBox(width: 4),
                ],
              ),
            ),
          ),
          const SizedBox(width: 7),
          _headerIconButton(
            context,
            icon: Icons.close,
            tooltip: '关闭搜索',
            small: true,
            onTap: _toggleSearch,
          ),
        ],
      ),
    );
  }

  Widget _buildChipRow(BuildContext context) {
    final compactGrid = _lib.viewMode == 'grid';
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
      child: Row(
        children: [
          _chipButton(
            context,
            label: _kSortLabels[_lib.sortKey] ?? _lib.sortKey,
            trailingIcon: Icons.expand_more,
            onTap: _showSortSheet,
          ),
          const SizedBox(width: 7),
          _chipButton(
            context,
            label: '只看收藏',
            leadingIcon: Icons.star_border,
            active: _lib.favoritesOnly,
            activeColor: MakuColors.star(context),
            onTap: () {
              setState(() => _lib.favoritesOnly = !_lib.favoritesOnly);
              MakuStore.instance.saveLibrary();
            },
          ),
          const Spacer(),
          _headerIconButton(
            context,
            icon: _lib.folderView ? Icons.folder : Icons.folder_outlined,
            tooltip: _lib.folderView ? '全部视频' : '文件夹视图',
            active: _lib.folderView,
            small: true,
            onTap: _toggleFolderView,
          ),
          const SizedBox(width: 7),
          _headerIconButton(
            context,
            icon: compactGrid ? Icons.view_list : Icons.grid_view,
            tooltip: compactGrid ? '列表视图' : '网格视图',
            active: compactGrid,
            small: true,
            onTap: _lib.folderView ? null : _toggleViewMode,
          ),
        ],
      ),
    );
  }

  Widget _chipButton(
    BuildContext context, {
    required String label,
    required VoidCallback? onTap,
    IconData? leadingIcon,
    IconData? trailingIcon,
    bool active = false,
    Color? activeColor,
  }) {
    final fg = active ? (activeColor ?? MakuColors.accentStrong(context)) : MakuColors.textSecondary(context);
    return Material(
      color: active
          ? (activeColor ?? MakuColors.accent(context)).withValues(alpha: MakuColors.isDark(context) ? 0.2 : 0.12)
          : MakuColors.card(context),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(999),
        side: BorderSide(color: active ? Colors.transparent : MakuColors.outline(context)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 30,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 11),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (leadingIcon != null) ...[
                  Icon(leadingIcon, size: 14, color: fg),
                  const SizedBox(width: 5),
                ],
                Text(label, style: TextStyle(color: fg, fontSize: 11.5, fontWeight: active ? FontWeight.w600 : FontWeight.w500)),
                if (trailingIcon != null) ...[
                  const SizedBox(width: 2),
                  Icon(trailingIcon, size: 14, color: fg),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _libraryHeader(BuildContext context, {required String title, required int count, required String label}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 10),
      child: Row(
        children: [
          Text(title, style: TextStyle(color: MakuColors.text(context), fontSize: 15, fontWeight: FontWeight.w700)),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(color: MakuColors.accentSoft(context), borderRadius: BorderRadius.circular(999)),
            child: Text('$count', style: TextStyle(color: MakuColors.accentStrong(context), fontSize: 10.5, fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()])),
          ),
          const Spacer(),
          Text(label, style: TextStyle(color: MakuColors.muted(context), fontSize: 11)),
        ],
      ),
    );
  }

  Widget _emptyState(BuildContext context, String message) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: MakuColors.outlineStrong(context)),
      ),
      child: Text(message, textAlign: TextAlign.center, style: TextStyle(color: MakuColors.muted(context), fontSize: 12.5)),
    );
  }

  Future<void> _showSortSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        Widget option(String key, String label) {
          final selected = _lib.sortKey == key;
          return InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              Navigator.of(ctx).pop();
              if (!mounted) return;
              setState(() => _lib.sortKey = key);
              MakuStore.instance.saveLibrary();
            },
            child: Container(
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: selected ? MakuColors.accentSoft(ctx) : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Icon(
                    selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                    size: 18,
                    color: selected ? MakuColors.accent(ctx) : MakuColors.outlineStrong(ctx),
                  ),
                  const SizedBox(width: 10),
                  Text(label, style: TextStyle(color: selected ? MakuColors.accentStrong(ctx) : MakuColors.text(ctx), fontSize: 13, fontWeight: selected ? FontWeight.w600 : FontWeight.w400)),
                ],
              ),
            ),
          );
        }

        return Container(
          decoration: BoxDecoration(
            color: MakuColors.card(ctx),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: MakuColors.outline(ctx))),
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(child: Container(width: 36, height: 4, decoration: BoxDecoration(color: MakuColors.outlineStrong(ctx), borderRadius: BorderRadius.circular(999)))),
                  const SizedBox(height: 10),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text('排序方式', style: TextStyle(color: MakuColors.text(ctx), fontSize: 15.5, fontWeight: FontWeight.w700)),
                  ),
                  const SizedBox(height: 6),
                  for (final e in _kSortLabels.entries) option(e.key, e.value),
                  Container(height: 1, margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 6), color: MakuColors.outline(ctx)),
                  InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      _refresh();
                    },
                    child: SizedBox(
                      height: 44,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: Row(
                          children: [
                            Icon(Icons.refresh, size: 18, color: MakuColors.muted(ctx)),
                            const SizedBox(width: 10),
                            Text('刷新媒体库', style: TextStyle(color: MakuColors.text(ctx), fontSize: 13)),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('加载视频失败：$_error', textAlign: TextAlign.center, style: TextStyle(color: MakuColors.muted(context))),
        ),
      );
    }
    final videos = _videos;
    if (videos == null) {
      return Center(child: CircularProgressIndicator(color: MakuColors.accent(context)));
    }
    if (videos.isEmpty) {
      return _emptyState(context, '没有找到视频');
    }
    final visible = _visibleVideos(videos);
    if (_lib.folderView) {
      final groups = <String, List<VideoItem>>{};
      for (final v in visible) {
        groups.putIfAbsent(_dirOf(v.path), () => []).add(v);
      }
      if (groups.isEmpty) {
        return Center(child: Text(_emptyMessage(), style: TextStyle(color: MakuColors.muted(context))));
      }
      final dirs = groups.keys.toList()..sort((a, b) => _compareFolders(a, b, groups));
      return LayoutBuilder(
        builder: (context, constraints) {
          final cols = ((constraints.maxWidth - 32) / 190).floor().clamp(2, 6);
          final cardW = (constraints.maxWidth - 32 - (cols - 1) * 11) / cols;
          return CustomScrollView(
            slivers: [
              SliverToBoxAdapter(child: _libraryHeader(context, title: '文件夹', count: dirs.length, label: '文件夹')),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    mainAxisSpacing: 11,
                    crossAxisSpacing: 11,
                    mainAxisExtent: cardW * 9 / 16 + 56,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (ctx, i) => _folderCard(ctx, dirs[i], groups[dirs[i]]!, videos),
                    childCount: dirs.length,
                  ),
                ),
              ),
            ],
          );
        },
      );
    }
    final recent =
        _query.trim().isEmpty ? _recentHistory(videos) : const <_RecentEntry>[];
    final grid = _lib.viewMode == 'grid';
    return LayoutBuilder(
      builder: (context, constraints) {
        final cols = ((constraints.maxWidth - 32) / 190).floor().clamp(2, 6);
        final cardW = (constraints.maxWidth - 32 - (cols - 1) * 11) / cols;
        return CustomScrollView(
          slivers: [
            if (recent.isNotEmpty) SliverToBoxAdapter(child: _buildRecentSection(context, recent, videos)),
            SliverToBoxAdapter(
              child: _libraryHeader(
                context,
                title: _lib.favoritesOnly ? '收藏视频' : '全部视频',
                count: visible.length,
                label: grid ? '网格' : '列表',
              ),
            ),
            if (visible.isEmpty)
              SliverToBoxAdapter(child: _emptyState(context, _emptyMessage()))
            else if (grid)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    mainAxisSpacing: 11,
                    crossAxisSpacing: 11,
                    mainAxisExtent: cardW * 9 / 16 + 68,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (ctx, i) => _videoGridCard(ctx, visible[i], videos),
                    childCount: visible.length,
                  ),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                sliver: SliverList.builder(
                  itemCount: visible.length,
                  itemBuilder: (ctx, i) => Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: _videoListCard(ctx, visible[i], videos),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildFolderPage(BuildContext context) {
    final videos = _videos!;
    final dir = _openFolder!;
    final folderAll = videos.where((v) => _dirOf(v.path) == dir).toList();
    final folderVideos = _visibleVideos(folderAll);
    final gridMode = _lib.viewMode == 'grid';
    final Widget content;
    if (folderVideos.isEmpty) {
      content = Center(
        child: Text(_emptyMessage(), style: TextStyle(color: MakuColors.muted(context))),
      );
    } else if (gridMode) {
      content = LayoutBuilder(
        builder: (ctx, constraints) {
          final cols = ((constraints.maxWidth - 32) / 190).floor().clamp(2, 6);
          final cardW = (constraints.maxWidth - 32 - (cols - 1) * 11) / cols;
          return GridView.builder(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 20),
            itemCount: folderVideos.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols,
              mainAxisSpacing: 11,
              crossAxisSpacing: 11,
              mainAxisExtent: cardW * 9 / 16 + 68,
            ),
            itemBuilder: (ctx, i) => _videoGridCard(ctx, folderVideos[i], videos),
          );
        },
      );
    } else {
      content = ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 2, 16, 20),
        itemCount: folderVideos.length,
        itemBuilder: (ctx, i) => Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: _videoListCard(ctx, folderVideos[i], videos),
        ),
      );
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 10, 8),
          child: Row(
            children: [
              IconButton(
                tooltip: '返回文件夹列表',
                icon: Icon(Icons.arrow_back, color: MakuColors.text(context), size: 21),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(width: 36, height: 36),
                style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                onPressed: () => setState(() => _openFolder = null),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _folderName(dir),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: MakuColors.text(context), fontSize: 18, fontWeight: FontWeight.w700, height: 1.2),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${folderVideos.length} 个视频 · $dir',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: MakuColors.muted(context), fontSize: 10.5),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              _headerIconButton(
                context,
                icon: gridMode ? Icons.view_list : Icons.grid_view,
                tooltip: gridMode ? '列表视图' : '网格视图',
                active: gridMode,
                small: true,
                onTap: _toggleViewMode,
              ),
            ],
          ),
        ),
        Expanded(child: content),
      ],
    );
  }

  Widget _folderCard(BuildContext context, String dir, List<VideoItem> items, List<VideoItem> all) {
    return Material(
      color: MakuColors.card(context),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(17),
        side: BorderSide(color: MakuColors.outline(context)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => setState(() => _openFolder = dir),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AspectRatio(
                aspectRatio: 16 / 9,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(11),
                  child: _folderCover(context, items, iconSize: 18),
                ),
              ),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _folderName(dir),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: MakuColors.text(context), fontSize: 12.5, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 2),
                    Text('${items.length} 个视频', style: TextStyle(color: MakuColors.muted(context), fontSize: 10.5)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  int _watchedSeconds(VideoItem v) {
    final entry = MakuStore.instance.history[v.path];
    final total = v.durationMs ~/ 1000;
    var watched = entry == null ? 0 : entry.position.floor();
    if (watched < 0) watched = 0;
    if (total > 0 && watched > total) watched = total;
    return watched;
  }

  String _thumbBadgeLabel(VideoItem v) {
    final total = v.durationMs ~/ 1000;
    if (total <= 0) return '';
    final watched = _watchedSeconds(v);
    final totalText = formatDuration(Duration(seconds: total));
    if (watched > 0) {
      return '${formatDuration(Duration(seconds: watched))} / $totalText';
    }
    return totalText;
  }

  Widget _starOverlay(BuildContext context, VideoItem v, bool fav) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _toggleFavorite(v.path),
      child: SizedBox(
        width: 28,
        height: 28,
        child: Icon(
          fav ? Icons.star_rounded : Icons.star_border_rounded,
          size: 18,
          color: fav ? MakuColors.star(context) : Colors.white,
          shadows: MakuColors.iconShadows(context),
        ),
      ),
    );
  }

  Widget _thumbBox(BuildContext context, VideoItem v, {double radius = 12, bool showPlay = false}) {
    final frac = _watchedFraction(v);
    final badge = _thumbBadgeLabel(v);
    final fav = _isFav(v.path);
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Stack(
        fit: StackFit.expand,
        children: [
          VideoThumbnail(
            path: v.path,
            portrait: v.height > v.width,
            iconSize: 24,
            strategy: _lib.thumbStrategy,
            position: _lib.thumbPosition,
          ),
          if (showPlay)
            Center(
              child: Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.42),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
                ),
                child: const Icon(Icons.play_arrow_rounded, size: 17, color: Colors.white),
              ),
            ),
          if (badge.isNotEmpty)
            Positioned(
              right: 5,
              bottom: 5,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.68),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  badge,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 9.5,
                    height: 1.35,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          if (frac > 0)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: SizedBox(
                height: 3,
                child: Stack(
                  children: [
                    ColoredBox(color: Colors.white.withValues(alpha: 0.22)),
                    FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: frac,
                      child: const ColoredBox(color: Color(0xFFD7DBFF)),
                    ),
                  ],
                ),
              ),
            ),
          Positioned(
            top: 2,
            right: 2,
            child: _starOverlay(context, v, fav),
          ),
        ],
      ),
    );
  }

  Widget _videoListCard(BuildContext context, VideoItem v, List<VideoItem> all) {
    final watched = _watchedSeconds(v);
    final total = v.durationMs ~/ 1000;
    final res = v.width > 0 && v.height > 0 ? '${v.width}×${v.height}' : null;
    final baseStyle = TextStyle(color: MakuColors.muted(context), fontSize: 10.5, height: 1.45, fontFeatures: const [FontFeature.tabularFigures()]);
    final spans = <InlineSpan>[];
    if (watched > 0 && total > 0) {
      spans.add(TextSpan(
        text: '${formatDuration(Duration(seconds: watched))} / ${formatDuration(Duration(seconds: total))}',
        style: TextStyle(color: MakuColors.accentStrong(context), fontWeight: FontWeight.w600),
      ));
      spans.add(TextSpan(text: ' · ', style: baseStyle));
    }
    spans.add(TextSpan(text: formatBytes(v.sizeBytes), style: baseStyle));
    if (res != null) {
      spans.add(TextSpan(text: ' · ', style: baseStyle));
      spans.add(TextSpan(text: res, style: baseStyle));
    }
    return Material(
      color: MakuColors.card(context),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: MakuColors.outline(context)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openPlayer(v, all),
        onLongPress: () => _showVideoInfo(v),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            children: [
              SizedBox(width: 116, height: 116 * 9 / 16, child: _thumbBox(context, v, radius: 12)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      v.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: MakuColors.text(context), fontSize: 13, fontWeight: FontWeight.w600, height: 1.36),
                    ),
                    const SizedBox(height: 5),
                    Text.rich(TextSpan(children: spans), maxLines: 2, overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _videoGridCard(BuildContext context, VideoItem v, List<VideoItem> all) {
    final res = v.width > 0 && v.height > 0 ? '${v.width}×${v.height}' : null;
    return Material(
      color: MakuColors.card(context),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(17),
        side: BorderSide(color: MakuColors.outline(context)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openPlayer(v, all),
        onLongPress: () => _showVideoInfo(v),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AspectRatio(aspectRatio: 16 / 9, child: _thumbBox(context, v, radius: 11, showPlay: true)),
              const SizedBox(height: 7),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      v.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: MakuColors.text(context), fontSize: 12, fontWeight: FontWeight.w600, height: 1.36),
                    ),
                    Text(
                      res == null ? formatBytes(v.sizeBytes) : '${formatBytes(v.sizeBytes)} · $res',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: MakuColors.muted(context), fontSize: 10.5, fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRecentSection(BuildContext context, List<_RecentEntry> recent, List<VideoItem> all) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 2, 18, 10),
          child: Row(
            children: [
              Text('播放历史', style: TextStyle(color: MakuColors.text(context), fontSize: 15, fontWeight: FontWeight.w700)),
              const Spacer(),
              Text('${recent.length} 条', style: TextStyle(color: MakuColors.muted(context), fontSize: 11)),
            ],
          ),
        ),
        SizedBox(
          height: 96,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            itemCount: recent.length,
            separatorBuilder: (context, index) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final item = recent[index];
              if (item.video != null) {
                return _recentCard(context, item.video!, all);
              }
              return _networkRecentCard(context, item.networkKey!, item.network!);
            },
          ),
        ),
        const SizedBox(height: 2),
      ],
    );
  }

  Widget _recentCard(BuildContext context, VideoItem v, List<VideoItem> all) {
    final frac = _watchedFraction(v);
    final watched = _watchedSeconds(v);
    final total = v.durationMs ~/ 1000;
    final timeText = total > 0
        ? '${formatDuration(Duration(seconds: watched))} / ${formatDuration(Duration(seconds: total))}'
        : formatDuration(Duration(seconds: watched));
    return SizedBox(
      width: 100,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _openPlayer(v, all),
        onLongPress: () => _removeRecent(v.path),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 100,
              height: 100 * 9 / 16,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(11),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    VideoThumbnail(
                      path: v.path,
                      portrait: v.height > v.width,
                      iconSize: 20,
                      strategy: _lib.thumbStrategy,
                      position: _lib.thumbPosition,
                    ),
                    if (frac > 0)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: SizedBox(
                          height: 3,
                          child: Stack(
                            children: [
                              ColoredBox(color: Colors.white.withValues(alpha: 0.22)),
                              FractionallySizedBox(
                                alignment: Alignment.centerLeft,
                                widthFactor: frac,
                                child: const ColoredBox(color: Color(0xFFD7DBFF)),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 5),
            Text(
              v.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: MakuColors.text(context), fontSize: 10.5, fontWeight: FontWeight.w600, height: 1.3),
            ),
            const SizedBox(height: 2),
            Row(
              children: [
                Expanded(
                  child: Text(
                    timeText,
                    maxLines: 1,
                    overflow: TextOverflow.clip,
                    softWrap: false,
                    style: TextStyle(color: MakuColors.accentStrong(context), fontSize: 9, fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
                ),
                const SizedBox(width: 4),
                Text(
                  '${(frac * 100).round()}%',
                  style: TextStyle(color: MakuColors.muted(context), fontSize: 9, fontFeatures: const [FontFeature.tabularFigures()]),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }


  IconData _networkKindIcon(String kind) => switch (kind) {
        'direct' => Icons.link,
        'iptv' => Icons.live_tv_outlined,
        'webdav' => Icons.cloud_outlined,
        'ftp' => Icons.dns_outlined,
        'smb' => Icons.lan_outlined,
        _ => Icons.public,
      };

  String _networkKindLabel(String kind) => switch (kind) {
        'direct' => '直链',
        'iptv' => 'IPTV',
        'webdav' => 'WebDAV',
        'ftp' => 'FTP',
        'smb' => 'SMB',
        _ => '网络',
      };

  List<Color> _networkKindColors(String kind) => switch (kind) {
        'webdav' => const [Color(0xFF2A9486), Color(0xFF67C9B8)],
        'ftp' => const [Color(0xFFBD713A), Color(0xFFEBA561)],
        'iptv' => const [Color(0xFFB3477E), Color(0xFFE77CA6)],
        'smb' => const [Color(0xFF4E5FC9), Color(0xFF8896F0)],
        _ => const [Color(0xFF5868D4), Color(0xFF8796F2)],
      };

  Widget _networkRecentCard(BuildContext context, String key, HistoryEntry entry) {
    final kindLabel = _networkKindLabel(entry.kind);
    final total = entry.duration > 0 ? entry.duration.floor() : 0;
    final watched = entry.position.floor().clamp(0, total > 0 ? total : 1 << 30);
    final frac = total > 0 ? (watched / total).clamp(0.0, 1.0) : 0.0;
    final title = entry.title.isNotEmpty
        ? entry.title
        : (entry.url.isNotEmpty ? urlDisplayName(entry.url) : kindLabel);
    final timeText = total > 0
        ? '${formatDuration(Duration(seconds: watched))} / ${formatDuration(Duration(seconds: total))}'
        : kindLabel;
    final rightText = total > 0
        ? '${(frac * 100).round()}%'
        : (entry.kind == 'iptv' ? '直播' : '');
    final thumb = entry.thumbnailPath;
    final hasThumb = thumb.isNotEmpty && File(thumb).existsSync();
    return SizedBox(
      width: 100,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _openNetworkHistory(key, entry),
        onLongPress: () => _removeNetworkRecent(key),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 100,
              height: 100 * 9 / 16,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(11),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: _networkKindColors(entry.kind),
                        ),
                      ),
                    ),
                    Center(
                      child: Icon(
                        _networkKindIcon(entry.kind),
                        color: Colors.white.withValues(alpha: 0.92),
                        size: 22,
                      ),
                    ),
                    if (hasThumb)
                      Positioned.fill(
                        child: Image.file(
                          File(thumb),
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                          errorBuilder: (_, _, _) => const SizedBox.shrink(),
                        ),
                      ),
                    Positioned(
                      left: 6,
                      top: 5,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.5),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          kindLabel,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 8,
                            fontWeight: FontWeight.w700,
                            height: 1.0,
                          ),
                        ),
                      ),
                    ),
                    if (frac > 0)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: SizedBox(
                          height: 3,
                          child: Stack(
                            children: [
                              ColoredBox(color: Colors.white.withValues(alpha: 0.22)),
                              FractionallySizedBox(
                                alignment: Alignment.centerLeft,
                                widthFactor: frac,
                                child: const ColoredBox(color: Color(0xFFD7DBFF)),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 5),
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: MakuColors.text(context), fontSize: 10.5, fontWeight: FontWeight.w600, height: 1.3),
            ),
            const SizedBox(height: 2),
            Row(
              children: [
                Expanded(
                  child: Text(
                    timeText,
                    maxLines: 1,
                    overflow: TextOverflow.clip,
                    softWrap: false,
                    style: TextStyle(color: MakuColors.accentStrong(context), fontSize: 9, fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
                ),
                if (rightText.isNotEmpty) ...[
                  const SizedBox(width: 4),
                  Text(
                    rightText,
                    style: TextStyle(color: MakuColors.muted(context), fontSize: 9, fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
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

  /// Unified playback history (newest first): local library videos that
  /// still exist plus network playbacks that can still be resolved.
  List<_RecentEntry> _recentHistory(List<VideoItem> videos) {
    final byPath = {for (final v in videos) v.path: v};
    final items = <_RecentEntry>[];
    for (final e in MakuStore.instance.history.entries) {
      if (e.value.updatedAt <= 0 && e.value.position <= 1) continue;
      final v = byPath[e.key];
      if (v == null) continue;
      items.add(_RecentEntry.local(v, e.value.updatedAt));
    }
    for (final e in MakuStore.instance.networkHistory.entries) {
      if (e.value.updatedAt <= 0 || !_networkEntryResolvable(e.value)) continue;
      items.add(_RecentEntry.network(e.key, e.value));
    }
    items.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return items.take(12).toList();
  }

  bool _networkEntryResolvable(HistoryEntry e) {
    switch (e.kind) {
      case 'direct':
      case 'iptv':
        return e.url.trim().isNotEmpty;
      case 'webdav':
      case 'ftp':
      case 'smb':
        return e.sourceId.isNotEmpty &&
            e.relPath.isNotEmpty &&
            MakuStore.instance.networkSources
                .any((s) => s.id == e.sourceId && s.type == e.kind);
      default:
        return false;
    }
  }

  Future<void> _removeRecent(String path) async {
    await MakuStore.instance.removeHistory(path);
    if (mounted) setState(() {});
  }

  Future<void> _removeNetworkRecent(String key) async {
    await MakuStore.instance.removeNetworkHistory(key);
    if (mounted) setState(() {});
  }

  /// Resolves and replays a network history entry using the saved source's
  /// current credentials/address (for WebDAV/FTP/SMB) so old credentials or
  /// expired resolved URLs never break replay.
  Future<void> _openNetworkHistory(String key, HistoryEntry e) async {
    final messenger = ScaffoldMessenger.of(context);
    NetworkSource? source;
    if (e.kind == 'webdav' || e.kind == 'ftp' || e.kind == 'smb') {
      for (final s in MakuStore.instance.networkSources) {
        if (s.id == e.sourceId && s.type == e.kind) {
          source = s;
          break;
        }
      }
      if (source == null) {
        await MakuStore.instance.removeNetworkHistory(key);
        if (!mounted) return;
        setState(() {});
        messenger.showSnackBar(
          const SnackBar(content: Text('来源已不存在，已移除这条历史记录')),
        );
        return;
      }
    }
    String url;
    try {
      if (e.kind == 'webdav') {
        url = WebDavClient(
          source!.url,
          username: source.username,
          password: source.password,
        ).playUrl(e.relPath);
      } else if (e.kind == 'ftp') {
        url = ftpPlayUrl(source!, e.relPath);
      } else if (e.kind == 'smb') {
        url = await MakuMpv.instance.smbPlayUrl(
          url: source!.url,
          username: source.username,
          password: source.password,
          path: e.relPath,
        );
      } else {
        url = e.url;
      }
    } catch (err) {
      if (mounted) {
        messenger.showSnackBar(SnackBar(content: Text('无法播放：$err')));
      }
      return;
    }
    if (url.isEmpty) {
      if (mounted) {
        messenger.showSnackBar(const SnackBar(content: Text('无法播放：网络地址为空')));
      }
      return;
    }
    if (isLocalNetworkUrl(url) &&
        !await MakuMpv.instance.ensureLocalNetworkAccess()) {
      if (mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('需要「本地网络」权限才能播放这条网络记录，请在系统设置中允许后重试')),
        );
      }
      return;
    }
    if (!mounted) return;
    final title = e.title.isNotEmpty ? e.title : urlDisplayName(url);
    final item = VideoItem(
      path: url,
      name: title,
      durationMs: 0,
      sizeBytes: 0,
      width: 0,
      height: 0,
      userAgent: e.userAgent,
      referrer: e.referrer,
      sourceType: e.kind,
      sourceId: e.sourceId,
      sourcePath: e.relPath,
    );
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerPage(path: url, title: title, playlist: [item]),
      ),
    );
    if (e.kind == 'smb') {
      try {
        await MakuMpv.instance.smbClear();
      } catch (_) {}
    }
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
