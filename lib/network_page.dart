import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'format.dart';
import 'iptv_page.dart';
import 'mpv.dart';
import 'net_browser_page.dart';
import 'player_page.dart';
import 'store.dart';

const Map<String, String> _kTypeLabels = {
  'iptv': 'IPTV 链接',
  'webdav': 'WebDAV',
  'ftp': 'FTP',
  'smb': 'SMB',
};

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
    if (mounted) setState(() {});
  }

  /// Opens the add dialog (or the edit dialog when [initial] is given) and
  /// saves the resulting source into the list.
  Future<void> _showSourceDialog({NetworkSource? initial}) async {
    final src = await showDialog<NetworkSource>(
      context: context,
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
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final sources = MakuStore.instance.networkSources;
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('网络'),
        actions: [
          // U+2295 CIRCLED PLUS from the bundled MiSans font: the ring and
          // the cross are one glyph, so their strokes/sizes always match.
          IconButton(
            tooltip: '添加网络源',
            icon: const Text(
              '⊕',
              style: TextStyle(fontFamily: 'MiSans', fontSize: 26, height: 1.0),
            ),
            onPressed: () => _showSourceDialog(),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
            child: Text('链接播放', style: Theme.of(context).textTheme.titleMedium),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Text(
              '粘贴视频直链（http/https/rtsp/rtmp/ftp 等）直接播放',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _linkCtrl,
                    keyboardType: TextInputType.url,
                    decoration: InputDecoration(
                      hintText: 'https://example.com/video.mp4',
                      border: const OutlineInputBorder(),
                      isDense: true,
                      suffixIcon: IconButton(
                        tooltip: '粘贴',
                        icon: const Icon(Icons.content_paste, size: 20),
                        onPressed: () => _pasteFromClipboard(force: true),
                      ),
                    ),
                    onTap: _pasteFromClipboard,
                    onSubmitted: (_) => _playLink(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: _playLink,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('播放'),
                ),
              ],
            ),
          ),
          const Divider(height: 24),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Row(
              children: [
                Text('网络协议 / IPTV', style: Theme.of(context).textTheme.titleMedium),
                const Spacer(),
                Text(
                  '${sources.length} 个',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          if (sources.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Text(
                '还没有添加网络源，点右上角 + 添加 SMB / FTP / WebDAV 或 IPTV 链接',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ),
          for (final s in sources)
            ListTile(
              leading: Icon(_typeIcon(s.type)),
              title: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                '${_kTypeLabels[s.type] ?? s.type} · ${s.url}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => _openSource(s),
              onLongPress: () => _showSourceMenu(s),
            ),
        ],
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
  String _type = 'iptv';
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
    return AlertDialog(
      title: Text(_editing ? '编辑网络源' : '添加网络源'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_editing)
              Row(
                children: [
                  Icon(_typeIcon(_type), size: 20),
                  const SizedBox(width: 8),
                  Text(
                    '类型：${_kTypeLabels[_type] ?? _type}',
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                ],
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final e in _kTypeLabels.entries)
                    ChoiceChip(
                      label: Text(e.value),
                      selected: _type == e.key,
                      onSelected: (_) => setState(() => _type = e.key),
                    ),
                ],
              ),
            const SizedBox(height: 12),
            TextField(
              controller: _nameCtrl,
              decoration: const InputDecoration(
                labelText: '名称（可选）',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _urlCtrl,
              keyboardType: TextInputType.url,
              onChanged: (_) => setState(() => _urlError = null),
              decoration: InputDecoration(
                labelText: '地址',
                hintText: _kUrlHints[_type],
                errorText: _urlError,
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
            if (needsAuth) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _userCtrl,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: '用户名（可选）',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _passCtrl,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: '密码（可选）',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              if (_type == 'webdav' &&
                  _urlCtrl.text.trim().toLowerCase().startsWith('http://') &&
                  _userCtrl.text.trim().isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  '注意：明文 HTTP 下 Basic 认证的账号密码可能被局域网内他人截获，能用 HTTPS 请改用 HTTPS。',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.error,
                      ),
                ),
              ],
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('取消')),
        FilledButton(onPressed: _save, child: const Text('保存')),
      ],
    );
  }
}
