import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'format.dart';
import 'iptv_page.dart';
import 'mpv.dart';
import 'net_browser_page.dart';
import 'player_page.dart';
import 'store.dart';
import 'ui_theme.dart';

const Map<String, String> _kTypeLabels = {
  'smb': 'SMB',
  'webdav': 'WebDAV',
  'ftp': 'FTP',
  'iptv': 'IPTV',
};

const List<String> _kTypeOrder = ['smb', 'webdav', 'ftp', 'iptv'];

LinearGradient _typeGradient(String type) {
  return switch (type) {
    'webdav' => const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF2A9486), Color(0xFF67C9B8)],
      ),
    'ftp' => const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFFBD713A), Color(0xFFEBA561)],
      ),
    'iptv' => const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFFB3477E), Color(0xFFE77CA6)],
      ),
    _ => const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF5868D4), Color(0xFF8796F2)],
      ),
  };
}

const Map<String, String> _kUrlHints = {
  'iptv': 'http://example.com/iptv.m3u',
  'webdav': 'http://192.168.1.10:5244/dav',
  'ftp': 'ftp://192.168.1.10:21/',
  'smb': 'smb://192.168.1.10/share',
};

IconData _typeIcon(String type) {
  switch (type) {
    case 'iptv':
      return Icons.live_tv_outlined;
    case 'webdav':
      return Icons.cloud_outlined;
    case 'ftp':
      return Icons.dns_outlined;
    case 'smb':
      return Icons.lan_outlined;
    default:
      return Icons.public;
  }
}

/// Network & links page: direct link playback, plus saved IPTV / WebDAV /
/// FTP / SMB sources.
class NetworkPage extends StatefulWidget {
  const NetworkPage({super.key});

  @override
  State<NetworkPage> createState() => _NetworkPageState();
}

class _NetworkPageState extends State<NetworkPage> {
  final TextEditingController _linkCtrl = TextEditingController();
  String _filterType = 'all';

  @override
  void dispose() {
    _linkCtrl.dispose();
    super.dispose();
  }

  void _snack(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  /// Tapping the link field pulls the clipboard text (e.g. a copied video
  /// link) into it automatically; the paste icon always pastes.
  Future<void> _pasteFromClipboard({bool force = false}) async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text?.trim() ?? '';
      if (text.isEmpty) return;
      final current = _linkCtrl.text.trim();
      if (!force) {
        if (current == text) return;
        // Keep an already-entered link; only auto-fill an empty / non-URL field.
        if (current.isNotEmpty && current.contains('://')) return;
      }
      _linkCtrl.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    } catch (_) {}
  }

  /// Plays a direct video link (http/https/rtsp/rtmp/ftp/... URL).
  Future<void> _playLink() async {
    final url = _linkCtrl.text.trim();
    if (url.isEmpty || !url.contains('://')) {
      _snack('请输入完整的视频链接（含 http:// 等前缀）');
      return;
    }
    if (isLocalNetworkUrl(url) &&
        !await MakuMpv.instance.ensureLocalNetworkAccess()) {
      _snack('需要「本地网络」权限才能访问局域网地址，请在系统设置中允许后重试');
      return;
    }
    if (!mounted) return;
    final title = urlDisplayName(url);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerPage(
          path: url,
          title: title,
          playlist: [
            VideoItem(
              path: url,
              name: title,
              durationMs: 0,
              sizeBytes: 0,
              width: 0,
              height: 0,
              sourceType: 'direct',
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openSource(NetworkSource s) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => s.type == 'iptv'
            ? IptvPage(source: s)
            : NetBrowserPage(source: s),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _removeSource(NetworkSource s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除网络源'),
        content: Text('删除“${s.name}”？'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('删除')),
        ],
      ),
    );
    if (ok != true) return;
    MakuStore.instance.networkSources.removeWhere((x) => x.id == s.id);
    await MakuStore.instance.saveNetwork();
    await MakuStore.instance.removeNetworkHistoryForSource(s.id);
    if (mounted) setState(() {});
  }

  /// Opens the add dialog (or the edit dialog when [initial] is given) and
  /// saves the resulting source into the list.
  Future<void> _showSourceDialog({NetworkSource? initial}) async {
    final src = await showModalBottomSheet<NetworkSource>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _AddSourceDialog(initial: initial),
    );
    if (src == null) return;
    final list = MakuStore.instance.networkSources;
    final i = initial == null ? -1 : list.indexWhere((x) => x.id == initial.id);
    if (i >= 0) {
      list[i] = src;
    } else {
      list.add(src);
    }
    await MakuStore.instance.saveNetwork();
    await MakuStore.instance.pruneNetworkHistory();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final sources = MakuStore.instance.networkSources;
    final filtered = _filterType == 'all'
        ? sources
        : sources.where((s) => s.type == _filterType).toList();
    return Scaffold(
      backgroundColor: MakuColors.pageBg(context),
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 10, 18, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '链接与远程来源',
                          style: TextStyle(
                            color: MakuColors.muted(context),
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.45,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '网络',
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
                    child: Material(
                      color: MakuColors.accent(context),
                      borderRadius: BorderRadius.circular(12),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => _showSourceDialog(),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.add, size: 16, color: MakuColors.onAccent(context)),
                              const SizedBox(width: 4),
                              Text(
                                '添加源',
                                style: TextStyle(
                                  color: MakuColors.onAccent(context),
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                children: [
                  _linkCard(context),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Text(
                        '已保存的网络源',
                        style: TextStyle(
                          color: MakuColors.text(context),
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: MakuColors.accentSoft(context),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '${filtered.length}',
                          style: TextStyle(
                            color: MakuColors.accentStrong(context),
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _typeChip(context, 'all', '全部'),
                      for (final t in _kTypeOrder) _typeChip(context, t, _kTypeLabels[t] ?? t),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (filtered.isEmpty)
                    Container(
                      margin: const EdgeInsets.only(top: 4),
                      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 18),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: MakuColors.outlineStrong(context)),
                      ),
                      child: Text(
                        sources.isEmpty
                            ? '还没有添加网络源，点右上角「添加源」添加 SMB / FTP / WebDAV 或 IPTV 链接'
                            : '这个分类下还没有网络源',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: MakuColors.muted(context), fontSize: 12.5),
                      ),
                    )
                  else
                    for (final s in filtered) ...[
                      _sourceCard(context, s),
                      const SizedBox(height: 9),
                    ],
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: MakuColors.accentSoft(context),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.info_outline, size: 15, color: MakuColors.accentStrong(context)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '长按网络源可修改或删除；局域网来源需要「本地网络」权限。',
                            style: TextStyle(
                              color: MakuColors.accentStrong(context),
                              fontSize: 10.5,
                              height: 1.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _linkCard(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(15, 15, 15, 16),
      decoration: MakuColors.cardDecoration(context, radius: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              MakuIconBadge(Icons.link, size: 30),
              const SizedBox(width: 9),
              Text(
                '链接播放',
                style: TextStyle(
                  color: MakuColors.text(context),
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '粘贴视频直链（http / https / rtsp / rtmp / ftp 等）直接播放',
            style: TextStyle(color: MakuColors.muted(context), fontSize: 11.5, height: 1.45),
          ),
          const SizedBox(height: 11),
          Row(
            children: [
              Expanded(
                child: Container(
                  height: 42,
                  decoration: BoxDecoration(
                    color: MakuColors.cardAlt(context),
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(color: MakuColors.outline(context)),
                  ),
                  child: Row(
                    children: [
                      const SizedBox(width: 10),
                      Icon(Icons.link, size: 16, color: MakuColors.muted(context)),
                      const SizedBox(width: 6),
                      Expanded(
                        child: TextField(
                          controller: _linkCtrl,
                          keyboardType: TextInputType.url,
                          style: TextStyle(color: MakuColors.text(context), fontSize: 12.5),
                          decoration: InputDecoration(
                            hintText: 'https://example.com/video.mp4',
                            hintStyle: TextStyle(color: MakuColors.muted(context), fontSize: 12),
                            border: InputBorder.none,
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(vertical: 12),
                          ),
                          onTap: _pasteFromClipboard,
                          onSubmitted: (_) => _playLink(),
                        ),
                      ),
                      IconButton(
                        tooltip: '粘贴',
                        icon: const Icon(Icons.content_paste, size: 17),
                        color: MakuColors.muted(context),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                        style: IconButton.styleFrom(
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () => _pasteFromClipboard(force: true),
                      ),
                      const SizedBox(width: 4),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 7),
              SizedBox(
                height: 42,
                child: FilledButton.icon(
                  onPressed: _playLink,
                  icon: const Icon(Icons.play_arrow, size: 16),
                  label: const Text('播放', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                  style: FilledButton.styleFrom(
                    backgroundColor: MakuColors.accent(context),
                    foregroundColor: MakuColors.onAccent(context),
                    padding: const EdgeInsets.symmetric(horizontal: 13),
                    minimumSize: const Size(0, 42),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _typeChip(BuildContext context, String type, String label) {
    final active = _filterType == type;
    return Material(
      color: active ? MakuColors.accentSoft(context) : MakuColors.card(context),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(999),
        side: BorderSide(
          color: active ? Colors.transparent : MakuColors.outline(context),
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: () => setState(() => _filterType = type),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Text(
            label,
            style: TextStyle(
              color: active ? MakuColors.accentStrong(context) : MakuColors.textSecondary(context),
              fontSize: 11,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  Widget _sourceCard(BuildContext context, NetworkSource s) {
    return Material(
      color: MakuColors.card(context),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(17),
        side: BorderSide(color: MakuColors.outline(context)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openSource(s),
        onLongPress: () => _showSourceMenu(s),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  gradient: _typeGradient(s.type),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(_typeIcon(s.type), size: 19, color: Colors.white),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            s.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: MakuColors.text(context),
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                          decoration: BoxDecoration(
                            color: MakuColors.accentSoft(context),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            _kTypeLabels[s.type] ?? s.type,
                            style: TextStyle(
                              color: MakuColors.accentStrong(context),
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.2,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      s.url,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: MakuColors.muted(context), fontSize: 10.5),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(Icons.chevron_right, size: 17, color: MakuColors.muted(context).withValues(alpha: 0.6)),
            ],
          ),
        ),
      ),
    );
  }

  /// Long-press menu for a saved source: 修改 / 删除.
  Future<void> _showSourceMenu(NetworkSource s) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) {
        final sheetCs = Theme.of(ctx).colorScheme;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                child: Row(
                  children: [
                    Icon(_typeIcon(s.type)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        s.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(ctx).textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
              ),
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('修改'),
                onTap: () => Navigator.of(ctx).pop('edit'),
              ),
              ListTile(
                leading: Icon(Icons.delete_outline, color: sheetCs.error),
                title: Text('删除', style: TextStyle(color: sheetCs.error)),
                onTap: () => Navigator.of(ctx).pop('delete'),
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (!mounted) return;
    if (action == 'edit') {
      await _showSourceDialog(initial: s);
    } else if (action == 'delete') {
      await _removeSource(s);
    }
  }
}

/// "添加网络源" / "编辑网络源" dialog. Owns its text controllers so they are
/// disposed with the dialog route (after its exit transition) rather than
/// while the fields are still listening.
class _AddSourceDialog extends StatefulWidget {
  const _AddSourceDialog({this.initial});

  /// When non-null the dialog edits this source instead of adding a new one.
  final NetworkSource? initial;

  @override
  State<_AddSourceDialog> createState() => _AddSourceDialogState();
}

class _AddSourceDialogState extends State<_AddSourceDialog> {
  String _type = 'smb';
  String? _urlError;
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _urlCtrl = TextEditingController();
  final TextEditingController _userCtrl = TextEditingController();
  final TextEditingController _passCtrl = TextEditingController();

  bool get _editing => widget.initial != null;

  @override
  void initState() {
    super.initState();
    final src = widget.initial;
    if (src != null) {
      if (_kTypeLabels.containsKey(src.type)) _type = src.type;
      _nameCtrl.text = src.name;
      _urlCtrl.text = src.url;
      _userCtrl.text = src.username;
      _passCtrl.text = src.password;
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _urlCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  void _save() {
    final url = _urlCtrl.text.trim();
    if (url.isEmpty || !url.contains('://')) {
      setState(() => _urlError = '地址格式不正确（需包含 ://）');
      return;
    }
    final uri = Uri.tryParse(url);
    final name = _nameCtrl.text.trim().isEmpty
        ? (uri?.host.isNotEmpty == true ? uri!.host : url)
        : _nameCtrl.text.trim();
    Navigator.of(context).pop(NetworkSource(
      id: widget.initial?.id ?? DateTime.now().microsecondsSinceEpoch.toString(),
      type: _type,
      name: name,
      url: url,
      username: _userCtrl.text.trim(),
      password: _passCtrl.text,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final needsAuth = _type != 'iptv';
    final textColor = MakuColors.text(context);
    final muted = MakuColors.muted(context);

    OutlineInputBorder border(Color color, [double width = 1]) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: color, width: width),
        );
    InputDecoration deco(String label, {String? hint, String? error}) => InputDecoration(
          labelText: label,
          hintText: hint,
          errorText: error,
          filled: true,
          fillColor: MakuColors.cardAlt(context),
          isDense: true,
          labelStyle: TextStyle(color: muted, fontSize: 12),
          hintStyle: TextStyle(color: muted, fontSize: 12),
          contentPadding: const EdgeInsets.symmetric(horizontal: 11, vertical: 12),
          enabledBorder: border(MakuColors.outline(context)),
          border: border(MakuColors.outline(context)),
          focusedBorder: border(MakuColors.accent(context), 1.4),
        );

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Container(
        decoration: BoxDecoration(
          color: MakuColors.card(context),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(top: BorderSide(color: MakuColors.outline(context))),
        ),
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.86),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: MakuColors.outlineStrong(context),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    _editing ? '编辑网络源' : '添加网络源',
                    style: TextStyle(
                      color: textColor,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                if (_editing)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                    child: Row(
                      children: [
                        Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            gradient: _typeGradient(_type),
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: Icon(_typeIcon(_type), size: 15, color: Colors.white),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '类型：${_kTypeLabels[_type] ?? _type}',
                          style: TextStyle(
                            color: textColor,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Row(
                      children: [
                        for (var i = 0; i < _kTypeOrder.length; i++) ...[
                          if (i > 0) const SizedBox(width: 7),
                          Expanded(child: _protocolTile(context, _kTypeOrder[i])),
                        ],
                      ],
                    ),
                  ),
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: TextField(
                    controller: _nameCtrl,
                    style: TextStyle(color: textColor, fontSize: 12.5),
                    decoration: deco('名称（可选）', hint: '例如：客厅电脑 / 直播源'),
                  ),
                ),
                const SizedBox(height: 9),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: TextField(
                    controller: _urlCtrl,
                    keyboardType: TextInputType.url,
                    style: TextStyle(color: textColor, fontSize: 12.5),
                    onChanged: (_) => setState(() => _urlError = null),
                    decoration: deco('地址', hint: _kUrlHints[_type], error: _urlError),
                  ),
                ),
                if (needsAuth) ...[
                  const SizedBox(height: 9),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: TextField(
                      controller: _userCtrl,
                      style: TextStyle(color: textColor, fontSize: 12.5),
                      onChanged: (_) => setState(() {}),
                      decoration: deco('用户名（可选）'),
                    ),
                  ),
                  const SizedBox(height: 9),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: TextField(
                      controller: _passCtrl,
                      obscureText: true,
                      style: TextStyle(color: textColor, fontSize: 12.5),
                      decoration: deco('密码（可选）'),
                    ),
                  ),
                  if (_type == 'webdav' &&
                      _urlCtrl.text.trim().toLowerCase().startsWith('http://') &&
                      _userCtrl.text.trim().isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        '注意：明文 HTTP 下 Basic 认证的账号密码可能被局域网内他人截获，能用 HTTPS 请改用 HTTPS。',
                        style: TextStyle(color: MakuColors.warning(context), fontSize: 10.5, height: 1.5),
                      ),
                    ),
                  ],
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 40,
                        child: OutlinedButton(
                          onPressed: () => Navigator.of(context).pop(),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: textColor,
                            side: BorderSide(color: MakuColors.outlineStrong(context)),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: const Text('取消'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: SizedBox(
                        height: 40,
                        child: FilledButton(
                          onPressed: _save,
                          style: FilledButton.styleFrom(
                            backgroundColor: MakuColors.accent(context),
                            foregroundColor: MakuColors.onAccent(context),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: const Text(
                            '保存',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _protocolTile(BuildContext context, String type) {
    final active = _type == type;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(() {
        _type = type;
        _urlError = null;
      }),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
        decoration: BoxDecoration(
          color: active ? MakuColors.accentSoft(context) : MakuColors.cardAlt(context),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: active ? MakuColors.accent(context) : MakuColors.outline(context),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                gradient: _typeGradient(type),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(_typeIcon(type), size: 15, color: Colors.white),
            ),
            const SizedBox(height: 5),
            Text(
              _kTypeLabels[type] ?? type,
              maxLines: 1,
              style: TextStyle(
                color: active ? MakuColors.accentStrong(context) : MakuColors.textSecondary(context),
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
