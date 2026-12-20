import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'format.dart';
import 'mpv.dart';

/// First-level settings page for player screenshots: storage location at the
/// top, a thumbnail grid of saved screenshots, long-press to multi-select and
/// delete.
class ScreenshotsPage extends StatefulWidget {
  const ScreenshotsPage({super.key});

  @override
  State<ScreenshotsPage> createState() => _ScreenshotsPageState();
}

class _ScreenshotsPageState extends State<ScreenshotsPage> {
  bool _loading = true;
  String? _error;
  String _dir = '';
  List<ScreenshotItem> _items = const [];

  bool _selectionMode = false;
  final Set<String> _selected = {};
  bool _deleting = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (mounted) setState(() => _loading = true);
    try {
      final dir = await MakuMpv.instance.screenshotDir();
      final items = await MakuMpv.instance.listScreenshots();
      if (!mounted) return;
      final existing = items.map((e) => e.path).toSet();
      setState(() {
        _dir = dir;
        _items = items;
        _loading = false;
        _error = null;
        _selected.removeWhere((p) => !existing.contains(p));
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  void _enterSelection(ScreenshotItem item) {
    setState(() {
      _selectionMode = true;
      _selected.add(item.path);
    });
  }

  void _exitSelection() {
    setState(() {
      _selectionMode = false;
      _selected.clear();
    });
  }

  void _toggle(ScreenshotItem item) {
    setState(() {
      if (!_selected.remove(item.path)) _selected.add(item.path);
    });
  }

  void _toggleSelectAll() {
    setState(() {
      if (_selected.length == _items.length) {
        _selected.clear();
      } else {
        _selected
          ..clear()
          ..addAll(_items.map((e) => e.path));
      }
    });
  }

  Future<void> _confirmDelete() async {
    if (_selected.isEmpty || _deleting) return;
    final targets = _items.where((e) => _selected.contains(e.path)).toList();
    final cs = Theme.of(context).colorScheme;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除 ${targets.length} 张截图？'),
        content: const Text('删除后无法恢复，截图会从相册的 Pictures/Maku 中一并移除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: cs.error),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _deleting = true);
    try {
      final deleted = await MakuMpv.instance.deleteScreenshots(targets);
      if (!mounted) return;
      final failed = targets.length - deleted;
      setState(() {
        _deleting = false;
        _selectionMode = false;
        _selected.clear();
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            failed == 0 ? '已删除 $deleted 张截图' : '已删除 $deleted 张，$failed 张删除失败',
          ),
        ),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _deleting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('删除失败：$e')),
      );
    }
  }

  String _formatTime(ScreenshotItem item) {
    var ms = item.dateMs;
    if (ms <= 0) {
      final m = RegExp(r'Maku_(\d{4})(\d{2})(\d{2})_(\d{2})(\d{2})(\d{2})')
          .firstMatch(item.name);
      if (m != null) {
        ms = DateTime(
          int.parse(m[1]!),
          int.parse(m[2]!),
          int.parse(m[3]!),
          int.parse(m[4]!),
          int.parse(m[5]!),
          int.parse(m[6]!),
        ).millisecondsSinceEpoch;
      }
    }
    if (ms <= 0) return item.name;
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} '
        '${two(d.hour)}:${two(d.minute)}:${two(d.second)}';
  }

  Widget _placeholder() {
    final cs = Theme.of(context).colorScheme;
    return ColoredBox(
      color: cs.surfaceContainerHighest,
      child: Center(
        child: Icon(Icons.broken_image_outlined, color: cs.onSurfaceVariant),
      ),
    );
  }

  /// Thumbnail shown in the grid: the native-cached JPEG (or the full PNG as
  /// a fallback, decoded downscaled by Flutter).
  Widget _thumb(ScreenshotItem item) {
    final thumb = item.thumbPath;
    if (thumb.isNotEmpty) {
      return Image.file(
        File(thumb),
        fit: BoxFit.cover,
        cacheWidth: 480,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _placeholder(),
      );
    }
    if (item.path.isNotEmpty) {
      return Image.file(
        File(item.path),
        fit: BoxFit.cover,
        cacheWidth: 480,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _placeholder(),
      );
    }
    return _placeholder();
  }

  Widget _previewImage(ScreenshotItem item, BoxFit fit) {
    Widget fallback() {
      if (item.thumbPath.isNotEmpty) {
        return Image.file(
          File(item.thumbPath),
          fit: fit,
          cacheWidth: 720,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _placeholder(),
        );
      }
      return _placeholder();
    }

    if (item.path.isEmpty) return fallback();
    return Image.file(
      File(item.path),
      fit: fit,
      cacheWidth: 1600,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => fallback(),
    );
  }

  void _showPreview(ScreenshotItem item) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(16),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: _previewImage(item, BoxFit.contain),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${_formatTime(item)} · ${formatBytes(item.sizeBytes)}',
                          style: const TextStyle(color: Colors.white, fontSize: 13),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          item.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white60, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _locationCard(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final totalBytes = _items.fold<int>(0, (sum, e) => sum + e.sizeBytes);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.folder_outlined, size: 20, color: cs.primary),
                const SizedBox(width: 8),
                Text(
                  '截图存放位置',
                  style: theme.textTheme.labelLarge?.copyWith(color: cs.primary),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SelectableText(
              _dir.isEmpty ? 'Pictures/Maku' : _dir,
              style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w500),
            ),
            const SizedBox(height: 6),
            Text(
              '受 Android 分区存储限制，截图固定保存在 Maku 自己的相册目录（Pictures/Maku），无需额外存储权限，也可在系统相册中查看。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
                height: 1.4,
              ),
            ),
            if (_items.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                '共 ${_items.length} 张 · ${formatBytes(totalBytes)}',
                style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _emptyState(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 24),
      child: Column(
        children: [
          Icon(Icons.photo_camera_outlined, size: 48, color: cs.onSurfaceVariant),
          const SizedBox(height: 12),
          Text('还没有截图', style: theme.textTheme.titleMedium),
          const SizedBox(height: 6),
          Text(
            '在播放器中点击右上角的相机按钮即可截图',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _grid(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        const spacing = 10.0;
        final cols = (constraints.maxWidth / 172).floor().clamp(2, 6);
        final cellW = (constraints.maxWidth - spacing * (cols - 1)) / cols;
        final extent = cellW * 9 / 16 + 4 + 36;
        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: _items.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            crossAxisSpacing: spacing,
            mainAxisSpacing: spacing,
            mainAxisExtent: extent,
          ),
          itemBuilder: (context, index) {
            final item = _items[index];
            final selected = _selected.contains(item.path);
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                if (_selectionMode) {
                  _toggle(item);
                } else {
                  _showPreview(item);
                }
              },
              onLongPress: () {
                if (_selectionMode) {
                  _toggle(item);
                } else {
                  _enterSelection(item);
                }
              },
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Stack(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: AspectRatio(
                          aspectRatio: 16 / 9,
                          child: _thumb(item),
                        ),
                      ),
                      if (_selectionMode)
                        Positioned.fill(
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: selected
                                    ? cs.primary.withValues(alpha: 0.28)
                                    : Colors.black.withValues(alpha: 0.3),
                                borderRadius: BorderRadius.circular(10),
                                border: selected
                                    ? Border.all(color: cs.primary, width: 2.5)
                                    : null,
                              ),
                            ),
                          ),
                        ),
                      if (_selectionMode)
                        Positioned(
                          right: 6,
                          top: 6,
                          child: Icon(
                            selected
                                ? Icons.check_circle
                                : Icons.radio_button_unchecked,
                            size: 24,
                            color: selected ? cs.primary : Colors.white,
                            shadows: const [
                              Shadow(color: Colors.black54, blurRadius: 4),
                            ],
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _formatTime(item),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                  Text(
                    formatBytes(item.sizeBytes),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final allSelected = _items.isNotEmpty && _selected.length == _items.length;
    return PopScope(
      canPop: !_selectionMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selectionMode) _exitSelection();
      },
      child: Scaffold(
        appBar: _selectionMode
            ? AppBar(
                leading: IconButton(
                  tooltip: '退出多选',
                  icon: const Icon(Icons.close),
                  onPressed: _exitSelection,
                ),
                title: Text('已选择 ${_selected.length} 项'),
                actions: [
                  TextButton(
                    onPressed: _deleting ? null : _toggleSelectAll,
                    child: Text(allSelected ? '取消全选' : '全选'),
                  ),
                  IconButton(
                    tooltip: '删除',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: _selected.isEmpty || _deleting ? null : _confirmDelete,
                  ),
                ],
              )
            : AppBar(
                title: const Text('截图'),
                actions: [
                  IconButton(
                    tooltip: '刷新',
                    icon: const Icon(Icons.refresh),
                    onPressed: _loading || _deleting ? null : _load,
                  ),
                ],
              ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            _locationCard(context),
            const SizedBox(height: 16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text('已保存的截图', style: theme.textTheme.titleSmall),
                const Spacer(),
                if (_items.isNotEmpty)
                  Text(
                    '长按可多选删除',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            if (_deleting) const LinearProgressIndicator(),
            if (_loading && _items.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 48),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null && _items.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 48),
                child: Column(
                  children: [
                    Text(
                      '读取截图失败：$_error',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(color: cs.error),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton(onPressed: _load, child: const Text('重试')),
                  ],
                ),
              )
            else if (_items.isEmpty)
              _emptyState(context)
            else
              _grid(context),
          ],
        ),
      ),
    );
  }
}
