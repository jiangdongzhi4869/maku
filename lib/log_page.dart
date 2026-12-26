import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'mpv.dart';
import 'ui_theme.dart';

/// In-app viewer for warnings / errors from the built-in playback modules
/// (mpv, Vulkan renderer, subtitle layer, player session).
class LogsPage extends StatefulWidget {
  const LogsPage({super.key});

  @override
  State<LogsPage> createState() => _LogsPageState();
}

class _LogsPageState extends State<LogsPage> {
  List<AppLogEntry>? _logs;
  String _filter = 'all'; // all | W | E

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    List<AppLogEntry> logs;
    try {
      logs = await MakuMpv.instance.getLogs();
    } catch (e) {
      logs = _logs ?? const [];
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('读取日志失败：$e')),
        );
      }
    }
    if (!mounted) return;
    setState(() => _logs = logs);
  }

  static String _two(int n) => n.toString().padLeft(2, '0');

  static String _formatTime(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${_two(d.month)}-${_two(d.day)} ${_two(d.hour)}:${_two(d.minute)}:${_two(d.second)}';
  }

  static const Map<String, String> _kModuleLabels = {
    'mpv': 'mpv',
    'renderer': '渲染器',
    'subtitle': '字幕层',
    'session': '播放会话',
    'vulkan': 'Vulkan',
    'engine': 'MpvEngine',
    'player': '播放器',
  };

  static String _moduleLabel(String module) => _kModuleLabels[module] ?? module;

  static String _line(AppLogEntry e) =>
      '${_formatTime(e.timeMs)} [${e.isError ? '错误' : '警告'}] ${_moduleLabel(e.module)}  ${e.message}';

  List<AppLogEntry> _visible() {
    final all = _logs ?? const <AppLogEntry>[];
    if (_filter == 'all') return all;
    return all.where((e) => e.level == _filter).toList(growable: false);
  }

  Future<void> _copy(String text, String done) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(done)));
  }

  Future<void> _copyAll() async {
    final all = _logs ?? const <AppLogEntry>[];
    if (all.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('暂无日志')));
      return;
    }
    await _copy(all.map(_line).join('\n'), '已复制全部日志');
  }

  Future<void> _confirmClear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空全部日志？'),
        content: const Text('所有警告和错误日志都会删除，无法恢复。'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('清空')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await MakuMpv.instance.clearLogs();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('清空失败：$e')));
      }
      return;
    }
    await _load();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('日志已清空')));
    }
  }

  Color _levelColor(BuildContext context, bool isError) {
    if (isError) return Theme.of(context).colorScheme.error;
    return MakuColors.isDark(context) ? const Color(0xFFF0BE6B) : const Color(0xFF9A6400);
  }

  Widget _filterChip(String value, String label) {
    return ChoiceChip(
      label: Text(label),
      selected: _filter == value,
      onSelected: (_) => setState(() => _filter = value),
      visualDensity: VisualDensity.compact,
    );
  }

  Widget _entry(BuildContext context, AppLogEntry e) {
    final color = _levelColor(context, e.isError);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 9, 2, 11),
      decoration: BoxDecoration(
        color: MakuColors.card(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: MakuColors.outline(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  e.isError ? '错误' : '警告',
                  style: TextStyle(
                    color: color,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                _formatTime(e.timeMs),
                style: TextStyle(
                  color: MakuColors.muted(context),
                  fontSize: 10.5,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  _moduleLabel(e.module),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: MakuColors.accentStrong(context),
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const Spacer(),
              SizedBox(
                width: 30,
                height: 30,
                child: IconButton(
                  padding: EdgeInsets.zero,
                  iconSize: 16,
                  icon: Icon(Icons.copy_rounded, color: MakuColors.muted(context)),
                  tooltip: '复制这条',
                  onPressed: () => _copy(_line(e), '已复制'),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 4, right: 34),
            child: SelectableText(
              e.message,
              style: TextStyle(
                color: MakuColors.text(context),
                fontSize: 12,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final all = _logs ?? const <AppLogEntry>[];
    final nW = all.where((e) => !e.isError).length;
    final nE = all.length - nW;
    final visible = _visible();
    final muted = MakuColors.muted(context);
    return Scaffold(
      backgroundColor: MakuColors.pageBg(context),
      appBar: AppBar(
        title: const Text('错误日志'),
        backgroundColor: MakuColors.pageBg(context),
        scrolledUnderElevation: 0,
        actions: [
          IconButton(tooltip: '刷新', icon: const Icon(Icons.refresh), onPressed: _load),
          IconButton(
            tooltip: '复制全部',
            icon: const Icon(Icons.copy_all_outlined),
            onPressed: _copyAll,
          ),
          IconButton(
            tooltip: '清空',
            icon: const Icon(Icons.delete_outline),
            onPressed: all.isEmpty ? null : _confirmClear,
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                _filterChip('all', '全部 ${all.length}'),
                _filterChip('W', '警告 $nW'),
                _filterChip('E', '错误 $nE'),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
            child: Text(
              '内置模块（mpv / 渲染器 / 字幕层）的警告与错误；警告保留 14 天，严重错误长期保留（总数上限 2000 条）。',
              style: TextStyle(color: muted, fontSize: 10.5, height: 1.35),
            ),
          ),
          Expanded(
            child: _logs == null
                ? const Center(child: CircularProgressIndicator())
                : visible.isEmpty
                    ? Center(
                        child: Text(
                          _filter == 'W' ? '暂无警告' : '暂无错误日志',
                          style: TextStyle(color: muted, fontSize: 12.5),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 2, 16, 20),
                        itemCount: visible.length,
                        separatorBuilder: (context, index) => const SizedBox(height: 8),
                        itemBuilder: (context, index) => _entry(context, visible[index]),
                      ),
          ),
        ],
      ),
    );
  }
}
