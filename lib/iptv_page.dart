import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'format.dart';
import 'http_body.dart';
import 'mpv.dart';
import 'player_page.dart';
import 'store.dart';

/// One channel entry from an IPTV playlist.
class IptvChannel {
  const IptvChannel({
    required this.name,
    required this.url,
    this.group = '',
    this.userAgent = '',
    this.referrer = '',
  });

  final String name;
  final String url;
  final String group;

  /// Optional HTTP headers requested by the playlist (`http-user-agent` /
  /// `http-referrer` attributes or `#EXTVLCOPT` lines).
  final String userAgent;
  final String referrer;
}

/// Parses an IPTV playlist: M3U (`#EXTINF` + URL lines) or the common
/// `频道名,链接` text format with `分组,#genre#` headers.
List<IptvChannel> parseIptv(String text) {
  final lines = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
  final out = <IptvChannel>[];
  String? pendingName;
  String pendingUa = '';
  String pendingRef = '';
  String group = '';

  final groupRe = RegExp(r'group-title="([^"]*)"', caseSensitive: false);
  final tvgNameRe = RegExp(r'tvg-name="([^"]*)"', caseSensitive: false);
  final uaRe = RegExp(r'http-user-agent="([^"]*)"', caseSensitive: false);
  final refRe = RegExp(r'http-referrer="([^"]*)"', caseSensitive: false);

  for (final raw in lines) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#EXTINF')) {
      final gm = groupRe.firstMatch(line);
      if (gm != null) group = gm.group(1)!.trim();
      final um = uaRe.firstMatch(line);
      if (um != null) pendingUa = um.group(1)!.trim();
      final rm = refRe.firstMatch(line);
      if (rm != null) pendingRef = rm.group(1)!.trim();
      final comma = line.lastIndexOf(',');
      var name = comma >= 0 ? line.substring(comma + 1).trim() : '';
      if (name.isEmpty) {
        final tm = tvgNameRe.firstMatch(line);
        if (tm != null) name = tm.group(1)!.trim();
      }
      pendingName = name.isEmpty ? null : name;
      continue;
    }
    if (line.startsWith('#EXTVLCOPT:')) {
      final opt = line.substring(11).trim();
      if (opt.toLowerCase().startsWith('http-user-agent=')) {
        pendingUa = opt.substring(16).trim();
      } else if (opt.toLowerCase().startsWith('http-referrer=')) {
        pendingRef = opt.substring(14).trim();
      }
      continue;
    }
    if (line.startsWith('#EXTGRP:')) {
      group = line.substring(8).trim();
      continue;
    }
    if (line.startsWith('#')) {
      // Text playlists use `分组,#genre#` lines.
      if (line.endsWith('#genre#')) {
        group = line
            .substring(0, line.length - '#genre#'.length)
            .replaceAll(RegExp(r'[,\s]+$'), '')
            .trim();
      }
      continue;
    }
    if (!line.contains('://')) continue;

    String url = line;
    String? name = pendingName;
    if (name == null && line.contains(',')) {
      final i = line.indexOf(',');
      final nm = line.substring(0, i).trim();
      final u = line.substring(i + 1).trim();
      if (u.contains('://')) {
        url = u;
        if (nm.isNotEmpty) name = nm;
      }
    }
    out.add(IptvChannel(
      name: name ?? urlDisplayName(url),
      url: url,
      group: group,
      userAgent: pendingUa,
      referrer: pendingRef,
    ));
    pendingName = null;
    pendingUa = '';
    pendingRef = '';
  }
  return out;
}

/// Downloads an IPTV playlist and parses its channels.
Future<List<IptvChannel>> fetchIptv(String url) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final req = await client.getUrl(Uri.parse(url));
    req.headers.set(HttpHeaders.userAgentHeader, 'Maku/1.0');
    final resp = await req.close().timeout(const Duration(seconds: 25));
    if (resp.statusCode >= 400) {
      throw 'HTTP ${resp.statusCode}';
    }
    // Hard cap + overall deadline: an oversized or slow-trickling playlist
    // must not be able to exhaust memory or keep the request alive forever.
    final text = await readLimitedBody(
      resp,
      maxBytes: 4 * 1024 * 1024,
      timeout: const Duration(seconds: 20),
    );
    return parseIptv(text);
  } finally {
    client.close(force: true);
  }
}

/// IPTV channel list for one saved playlist source.
class IptvPage extends StatefulWidget {
  const IptvPage({super.key, required this.source});

  final NetworkSource source;

  @override
  State<IptvPage> createState() => _IptvPageState();
}

class _IptvPageState extends State<IptvPage> {
  List<IptvChannel>? _channels;
  String? _error;
  String _query = '';
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _channels = null;
      _error = null;
    });
    try {
      if (isLocalNetworkUrl(widget.source.url) &&
          !await MakuMpv.instance.ensureLocalNetworkAccess()) {
        throw '需要「本地网络」权限才能访问局域网地址，请在系统设置中允许后重试';
      }
      final list = await fetchIptv(widget.source.url);
      if (!mounted) return;
      setState(() => _channels = list);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  List<IptvChannel> _visible() {
    final all = _channels ?? const <IptvChannel>[];
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return all;
    return all
        .where((c) =>
            c.name.toLowerCase().contains(q) || c.group.toLowerCase().contains(q))
        .toList();
  }

  Future<void> _play(IptvChannel ch) async {
    if (isLocalNetworkUrl(ch.url) &&
        !await MakuMpv.instance.ensureLocalNetworkAccess()) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('需要「本地网络」权限才能播放局域网频道')),
      );
      return;
    }
    if (!mounted) return;
    final all = _channels ?? const <IptvChannel>[];
    final items = <VideoItem>[
      for (final c in all)
        VideoItem(
          path: c.url,
          name: c.name,
          durationMs: 0,
          sizeBytes: 0,
          width: 0,
          height: 0,
          userAgent: c.userAgent,
          referrer: c.referrer,
          sourceType: 'iptv',
          sourceId: widget.source.id,
        ),
    ];
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerPage(path: ch.url, title: ch.name, playlist: items),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.source.name.isEmpty ? 'IPTV' : widget.source.name),
        actions: [
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh),
            onPressed: _load,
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
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('加载失败：$_error', textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    final channels = _channels;
    if (channels == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (channels.isEmpty) {
      return const Center(child: Text('没有找到频道'));
    }
    final visible = _visible();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: TextField(
            controller: _searchCtrl,
            decoration: const InputDecoration(
              hintText: '搜索频道…',
              prefixIcon: Icon(Icons.search),
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: (v) => setState(() => _query = v),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              '共 ${channels.length} 个频道',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ),
        Expanded(
          child: visible.isEmpty
              ? const Center(child: Text('没有匹配的频道'))
              : ListView.separated(
                  itemCount: visible.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final c = visible[index];
                    return ListTile(
                      dense: true,
                      leading: const Icon(Icons.live_tv_outlined),
                      title: Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                        c.group.isEmpty ? c.url : '${c.group} · ${c.url}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => _play(c),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
