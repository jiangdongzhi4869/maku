import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'format.dart';
import 'mpv.dart';
import 'player_page.dart';
import 'store.dart';

/// One entry (folder or file) in a network directory listing.
class NetEntry {
  const NetEntry({
    required this.name,
    required this.isDir,
    required this.path,
    this.size = 0,
  });

  final String name;
  final bool isDir;

  /// Path relative to the source root (no leading/trailing slash).
  final String path;
  final int size;
}

String _joinRel(String dir, String name) => dir.isEmpty ? name : '$dir/$name';

int _compareEntries(NetEntry a, NetEntry b) {
  if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
  return a.name.toLowerCase().compareTo(b.name.toLowerCase());
}

String _unescapeXml(String s) => s
    .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
      final v = int.tryParse(m.group(1)!, radix: 16);
      return v == null ? m.group(0)! : String.fromCharCode(v);
    })
    .replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
      final v = int.tryParse(m.group(1)!);
      return v == null ? m.group(0)! : String.fromCharCode(v);
    })
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');

/// Reads a response body with a hard byte cap and an overall time limit.
Future<String> _readLimitedBody(
  Stream<List<int>> stream, {
  int maxBytes = 16 * 1024 * 1024,
  Duration timeout = const Duration(seconds: 20),
}) async {
  final builder = BytesBuilder(copy: false);
  final sw = Stopwatch()..start();
  await for (final chunk in stream.timeout(timeout)) {
    builder.add(chunk);
    if (builder.length > maxBytes) throw '响应过大（超过 ${maxBytes ~/ (1024 * 1024)} MB）';
    if (sw.elapsed > timeout) throw '响应超时';
  }
  return utf8.decode(builder.takeBytes(), allowMalformed: true);
}

/// Minimal WebDAV client: PROPFIND directory listings over HTTP(S).
class WebDavClient {
  WebDavClient(this.baseUrl, {this.username = '', this.password = ''});

  final String baseUrl;
  final String username;
  final String password;

  Uri _baseUri() {
    final u = Uri.parse(baseUrl.trim());
    final p = u.path.endsWith('/') ? u.path : '${u.path}/';
    return u.replace(path: p);
  }

  String? get _authHeader {
    if (username.isEmpty) return null;
    return 'Basic ${base64Encode(utf8.encode('$username:$password'))}';
  }

  Uri _targetUri(String relDir) {
    final base = _baseUri();
    if (relDir.isEmpty) return base;
    final enc = relDir
        .split('/')
        .where((s) => s.isNotEmpty)
        .map(Uri.encodeComponent)
        .join('/');
    return base.replace(path: '${base.path}$enc/');
  }

  Future<List<NetEntry>> list(String relDir) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.openUrl('PROPFIND', _targetUri(relDir));
      req.headers.set('Depth', '1');
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/xml; charset=utf-8');
      final auth = _authHeader;
      if (auth != null) req.headers.set(HttpHeaders.authorizationHeader, auth);
      req.write('<?xml version="1.0" encoding="utf-8"?>'
          '<d:propfind xmlns:d="DAV:"><d:prop>'
          '<d:resourcetype/><d:getcontentlength/>'
          '</d:prop></d:propfind>');
      final resp = await req.close().timeout(const Duration(seconds: 20));
      final body = await _readLimitedBody(resp).timeout(const Duration(seconds: 25));
      if (resp.statusCode != 207 && resp.statusCode != 200) {
        throw 'HTTP ${resp.statusCode}';
      }
      return _parseMultiStatus(body, relDir);
    } finally {
      client.close(force: true);
    }
  }

  List<NetEntry> _parseMultiStatus(String xml, String relDir) {
    final base = _baseUri();
    final baseSegs = base.pathSegments.where((s) => s.isNotEmpty).toList();
    final dirSegs = relDir.isEmpty
        ? <String>[]
        : relDir.split('/').where((s) => s.isNotEmpty).toList();
    final out = <NetEntry>[];
    final respRe = RegExp(
        r'<(?:[A-Za-z0-9_-]+:)?response\b[^>]*>([\s\S]*?)</(?:[A-Za-z0-9_-]+:)?response>',
        caseSensitive: false);
    final hrefRe = RegExp(
        r'<(?:[A-Za-z0-9_-]+:)?href\b[^>]*>([\s\S]*?)</(?:[A-Za-z0-9_-]+:)?href>',
        caseSensitive: false);
    final collRe = RegExp(r'<(?:[A-Za-z0-9_-]+:)?collection\b', caseSensitive: false);
    final lenRe = RegExp(
        r'<(?:[A-Za-z0-9_-]+:)?getcontentlength\b[^>]*>([\s\S]*?)</',
        caseSensitive: false);
    for (final m in respRe.allMatches(xml)) {
      final block = m.group(1)!;
      final hm = hrefRe.firstMatch(block);
      if (hm == null) continue;
      final rawHref = _unescapeXml(hm.group(1)!.trim());
      Uri? href;
      try {
        href = Uri.parse(rawHref);
      } catch (_) {
        continue;
      }
      final segs = href.pathSegments.where((s) => s.isNotEmpty).toList();
      if (segs.length < baseSegs.length) continue;
      var under = true;
      for (var i = 0; i < baseSegs.length; i++) {
        if (segs[i] != baseSegs[i]) {
          under = false;
          break;
        }
      }
      if (!under) continue;
      final tail = segs.sublist(baseSegs.length);
      // Depth 1: only direct children of the requested directory.
      if (tail.length != dirSegs.length + 1) continue;
      var direct = true;
      for (var i = 0; i < dirSegs.length; i++) {
        if (tail[i] != dirSegs[i]) {
          direct = false;
          break;
        }
      }
      if (!direct) continue;
      final name = tail.last;
      final isDir = collRe.hasMatch(block) || rawHref.endsWith('/');
      var size = 0;
      final lm = lenRe.firstMatch(block);
      if (lm != null) size = int.tryParse(lm.group(1)!.trim()) ?? 0;
      out.add(NetEntry(name: name, isDir: isDir, path: _joinRel(relDir, name), size: size));
    }
    out.sort(_compareEntries);
    return out;
  }

  /// URL mpv can open for the file at [relPath] (credentials embedded).
  String playUrl(String relPath) {
    final base = _baseUri();
    final enc = relPath
        .split('/')
        .where((s) => s.isNotEmpty)
        .map(Uri.encodeComponent)
        .join('/');
    String? userInfo;
    if (username.isNotEmpty) {
      userInfo = password.isEmpty
          ? Uri.encodeComponent(username)
          : '${Uri.encodeComponent(username)}:${Uri.encodeComponent(password)}';
    }
    return Uri(
      scheme: base.scheme,
      userInfo: userInfo,
      host: base.host,
      port: base.hasPort ? base.port : null,
      path: '${base.path}$enc',
    ).toString();
  }
}

/// Minimal FTP client (PASV, MLSD/LIST) used for browsing directories.
class FtpClient {
  FtpClient({required this.host, this.port = 21, this.username = '', this.password = ''});

  final String host;
  final int port;
  final String username;
  final String password;

  Socket? _ctrl;
  final List<int> _byteBuf = [];
  final List<String> _lines = [];
  final List<Completer<void>> _waiters = [];
  String _reply = '';
  bool _closed = false;
  String? _closeError;

  Future<void> connect() async {
    final s = await Socket.connect(host, port, timeout: const Duration(seconds: 15));
    _ctrl = s;
    s.listen(_onData, onError: _onError, onDone: _onDone);
    final code = await _readReply();
    if (code != 220) throw 'FTP 连接失败 ($code)';
    final user = username.isEmpty ? 'anonymous' : username;
    final pass = password.isEmpty ? 'anonymous@' : password;
    await _send('USER $user');
    final c2 = await _readReply();
    if (c2 == 331 || c2 == 332) {
      await _send('PASS $pass');
      final c3 = await _readReply();
      if (c3 != 230 && c3 != 202) throw 'FTP 登录失败 ($c3)';
    } else if (c2 != 230) {
      throw 'FTP 登录失败 ($c2)';
    }
    await _send('TYPE I');
    final c4 = await _readReply();
    if (c4 != 200) throw 'FTP TYPE I 失败 ($c4)';
  }

  Future<void> close() async {
    try {
      await _send('QUIT');
    } catch (_) {}
    _ctrl?.destroy();
    _ctrl = null;
    _closed = true;
    _wake();
  }

  void _wake() {
    while (_waiters.isNotEmpty) {
      _waiters.removeAt(0).complete();
    }
  }

  void _onDone() {
    _closed = true;
    _wake();
  }

  void _onError(Object e) {
    _closed = true;
    _closeError = '$e';
    _wake();
  }

  void _onData(List<int> data) {
    // Keep raw bytes: a multi-byte UTF-8 character may span TCP chunks, so
    // decode only complete lines (delimited by 0x0A).
    _byteBuf.addAll(data);
    if (_byteBuf.length > 1024 * 1024) {
      _byteBuf.clear();
      _closed = true;
      _closeError = 'FTP 响应过长';
      _wake();
      return;
    }
    var start = 0;
    for (var i = 0; i < _byteBuf.length; i++) {
      if (_byteBuf[i] != 0x0A) continue;
      var end = i;
      if (end > start && _byteBuf[end - 1] == 0x0D) end--;
      _lines.add(utf8.decode(_byteBuf.sublist(start, end), allowMalformed: true));
      start = i + 1;
    }
    if (start > 0) _byteBuf.removeRange(0, start);
    _wake();
  }

  Future<String> _readLine() async {
    while (_lines.isEmpty) {
      if (_closed) {
        throw 'FTP 连接已断开${_closeError == null ? '' : '：$_closeError'}';
      }
      final c = Completer<void>();
      _waiters.add(c);
      try {
        await c.future.timeout(const Duration(seconds: 20));
      } on TimeoutException {
        _waiters.remove(c);
        rethrow;
      }
    }
    return _lines.removeAt(0);
  }

  Future<int> _readReply() async {
    var text = '';
    var code = 0;
    while (true) {
      final line = await _readLine();
      text += '$line\n';
      final m = RegExp(r'^(\d{3})([ -])').firstMatch(line);
      if (m == null) continue;
      code = int.parse(m.group(1)!);
      if (m.group(2) == ' ') break;
    }
    _reply = text.trim();
    return code;
  }

  Future<void> _send(String cmd) async {
    final s = _ctrl;
    if (s == null) throw 'FTP 未连接';
    s.write('$cmd\r\n');
    await s.flush();
  }

  Future<Socket> _enterPassive() async {
    await _send('PASV');
    final code = await _readReply();
    if (code != 227) throw 'PASV 失败 ($code)';
    final m = RegExp(r'\((\d+),(\d+),(\d+),(\d+),(\d+),(\d+)\)').firstMatch(_reply);
    if (m == null) throw 'PASV 响应无法解析';
    var h = '${m.group(1)}.${m.group(2)}.${m.group(3)}.${m.group(4)}';
    if (h == '0.0.0.0') h = host;
    final p = int.parse(m.group(5)!) * 256 + int.parse(m.group(6)!);
    return Socket.connect(h, p, timeout: const Duration(seconds: 15));
  }

  String _absPath(String basePath, String relDir) {
    var b = basePath;
    if (b.isEmpty) b = '/';
    if (!b.startsWith('/')) b = '/$b';
    if (relDir.isEmpty) return b;
    return b.endsWith('/') ? '$b$relDir' : '$b/$relDir';
  }

  Future<List<NetEntry>> list(String relDir, {String basePath = '/'}) async {
    final absPath = _absPath(basePath, relDir);
    try {
      final text = await _listing('MLSD', absPath);
      return _parseMlsd(text, relDir);
    } catch (_) {
      final text = await _listing('LIST', absPath);
      return _parseUnixList(text, relDir);
    }
  }

  Future<String> _listing(String verb, String absPath) async {
    final data = await _enterPassive();
    await _send('$verb $absPath');
    final code = await _readReply();
    if (code != 150 && code != 125) {
      data.destroy();
      throw 'FTP $verb 失败 ($code)';
    }
    final bytes = <int>[];
    await for (final chunk in data.timeout(const Duration(seconds: 30))) {
      if (bytes.length + chunk.length > 16 * 1024 * 1024) {
        data.destroy();
        throw 'FTP 列表过大';
      }
      bytes.addAll(chunk);
    }
    final finalCode = await _readReply();
    if (finalCode != 226 && finalCode != 250) throw 'FTP 列表未完成 ($finalCode)';
    return utf8.decode(bytes, allowMalformed: true);
  }

  List<NetEntry> _parseMlsd(String text, String relDir) {
    final out = <NetEntry>[];
    for (final raw in text.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final sp = line.indexOf(' ');
      if (sp < 0) continue;
      final facts = line.substring(0, sp).toLowerCase();
      final name = line.substring(sp + 1).trim();
      if (name.isEmpty) continue;
      if (facts.contains('type=cdir') || facts.contains('type=pdir')) continue;
      final isDir = facts.contains('type=dir');
      final m = RegExp(r'size=(\d+)').firstMatch(facts);
      final size = m == null ? 0 : int.parse(m.group(1)!);
      out.add(NetEntry(name: name, isDir: isDir, path: _joinRel(relDir, name), size: size));
    }
    out.sort(_compareEntries);
    return out;
  }

  List<NetEntry> _parseUnixList(String text, String relDir) {
    final out = <NetEntry>[];
    for (final raw in text.split('\n')) {
      final line = raw.trimRight();
      if (line.isEmpty) continue;
      final cols = line.split(RegExp(r'\s+'));
      if (cols.length < 9) continue;
      final first = cols[0];
      if (first.isEmpty || !'dl-'.contains(first[0])) continue;
      final isDir = first.startsWith('d');
      final size = int.tryParse(cols[4]) ?? 0;
      final name = cols.sublist(8).join(' ');
      if (name == '.' || name == '..') continue;
      out.add(NetEntry(name: name, isDir: isDir, path: _joinRel(relDir, name), size: size));
    }
    out.sort(_compareEntries);
    return out;
  }
}

/// Base path component of an FTP source URL, e.g. `ftp://h/pub/` -> `/pub/`.
String ftpBasePath(String url) {
  final u = Uri.tryParse(url.trim());
  var p = (u == null || u.path.isEmpty) ? '/' : u.path;
  if (!p.startsWith('/')) p = '/$p';
  if (!p.endsWith('/')) p = '$p/';
  return p;
}

/// Player URL for an FTP file: `ftp://user:pass@host:port/<base><rel>`.
String ftpPlayUrl(NetworkSource s, String relPath) {
  final u = Uri.tryParse(s.url.trim());
  final host = u?.host ?? '';
  final port = (u != null && u.hasPort) ? u.port : null;
  final base = ftpBasePath(s.url);
  final enc = relPath
      .split('/')
      .where((x) => x.isNotEmpty)
      .map(Uri.encodeComponent)
      .join('/');
  var user = s.username;
  var pass = s.password;
  if (user.isEmpty && u != null && u.userInfo.isNotEmpty) {
    final parts = u.userInfo.split(':');
    user = Uri.decodeComponent(parts[0]);
    if (parts.length > 1) pass = Uri.decodeComponent(parts.sublist(1).join(':'));
  }
  String? userInfo;
  if (user.isNotEmpty) {
    userInfo = pass.isEmpty
        ? Uri.encodeComponent(user)
        : '${Uri.encodeComponent(user)}:${Uri.encodeComponent(pass)}';
  }
  return Uri(scheme: 'ftp', userInfo: userInfo, host: host, port: port, path: '$base$enc')
      .toString();
}

/// Browses a WebDAV / FTP / SMB source and plays its video files.
class NetBrowserPage extends StatefulWidget {
  const NetBrowserPage({super.key, required this.source});

  final NetworkSource source;

  @override
  State<NetBrowserPage> createState() => _NetBrowserPageState();
}

class _NetBrowserPageState extends State<NetBrowserPage> {
  String _relDir = '';
  List<NetEntry>? _entries;
  String? _error;
  int _loadSeq = 0;

  NetworkSource get _src => widget.source;

  @override
  void initState() {
    super.initState();
    _load('');
  }

  @override
  void dispose() {
    _loadSeq++;
    if (_src.type == 'smb') {
      unawaited(MakuMpv.instance.smbClear().catchError((_) {}));
    }
    super.dispose();
  }

  Future<List<NetEntry>> _list(String relDir) async {
    switch (_src.type) {
      case 'webdav':
        return WebDavClient(_src.url, username: _src.username, password: _src.password)
            .list(relDir);
      case 'ftp':
        final u = Uri.tryParse(_src.url.trim());
        var user = _src.username;
        var pass = _src.password;
        if (user.isEmpty && u != null && u.userInfo.isNotEmpty) {
          final parts = u.userInfo.split(':');
          user = Uri.decodeComponent(parts[0]);
          if (parts.length > 1) pass = Uri.decodeComponent(parts.sublist(1).join(':'));
        }
        final ftp = FtpClient(
          host: u?.host ?? '',
          port: (u != null && u.hasPort) ? u.port : 21,
          username: user,
          password: pass,
        );
        await ftp.connect();
        try {
          return await ftp.list(relDir, basePath: ftpBasePath(_src.url));
        } finally {
          await ftp.close();
        }
      case 'smb':
        final raw = await MakuMpv.instance.smbList(
          url: _src.url,
          username: _src.username,
          password: _src.password,
          path: relDir,
        );
        return raw
            .map((m) => NetEntry(
                  name: (m['name'] as String?) ?? '',
                  isDir: m['dir'] == true,
                  path: _joinRel(relDir, (m['name'] as String?) ?? ''),
                  size: (m['size'] as num?)?.toInt() ?? 0,
                ))
            .where((e) => e.name.isNotEmpty)
            .toList()
          ..sort(_compareEntries);
      default:
        throw '不支持的协议：${_src.type}';
    }
  }

  Future<void> _load(String relDir) async {
    final seq = ++_loadSeq;
    setState(() {
      _relDir = relDir;
      _entries = null;
      _error = null;
    });
    try {
      if (isLocalNetworkUrl(_src.url) &&
          !await MakuMpv.instance.ensureLocalNetworkAccess()) {
        throw '需要「本地网络」权限才能访问局域网设备，请在系统设置中允许后重试';
      }
      if (_src.type == 'smb') {
        // Drop tokens from the previous listing before registering new ones.
        try {
          await MakuMpv.instance.smbClear();
        } catch (_) {}
      }
      final list = await _list(relDir);
      if (!mounted || seq != _loadSeq) return;
      setState(() => _entries = list);
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      setState(() => _error = '$e');
    }
  }

  Future<String> _playUrlFor(NetEntry e) async {
    switch (_src.type) {
      case 'webdav':
        return WebDavClient(_src.url, username: _src.username, password: _src.password)
            .playUrl(e.path);
      case 'ftp':
        return ftpPlayUrl(_src, e.path);
      case 'smb':
        return MakuMpv.instance.smbPlayUrl(
          url: _src.url,
          username: _src.username,
          password: _src.password,
          path: e.path,
        );
      default:
        throw '不支持的协议：${_src.type}';
    }
  }

  Future<void> _open(NetEntry e) async {
    if (e.isDir) {
      await _load(e.path);
      return;
    }
    if (!isVideoFileName(e.name)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('不是视频文件')),
      );
      return;
    }
    await _playFile(e);
  }

  Future<void> _playFile(NetEntry target) async {
    final entries = _entries ?? const <NetEntry>[];
    final videos = entries.where((e) => !e.isDir && isVideoFileName(e.name)).toList();
    try {
      final items = <VideoItem>[];
      String? targetUrl;
      for (final v in videos) {
        final url = await _playUrlFor(v);
        items.add(VideoItem(
          path: url,
          name: v.name,
          durationMs: 0,
          sizeBytes: v.size,
          width: 0,
          height: 0,
        ));
        if (v.path == target.path) targetUrl = url;
      }
      if (targetUrl == null || !mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PlayerPage(
            path: targetUrl!,
            title: target.name,
            playlist: items,
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('无法播放：$e')),
        );
      }
    }
  }

  void _goUp() {
    if (_relDir.isEmpty) return;
    final i = _relDir.lastIndexOf('/');
    _load(i < 0 ? '' : _relDir.substring(0, i));
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _relDir.isEmpty,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _goUp();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: '返回',
            icon: const Icon(Icons.arrow_back),
            onPressed: () {
              if (_relDir.isNotEmpty) {
                _goUp();
              } else {
                Navigator.of(context).maybePop();
              }
            },
          ),
          title: Text(_src.name.isEmpty ? _src.type.toUpperCase() : _src.name),
          actions: [
            IconButton(
              tooltip: '刷新',
              icon: const Icon(Icons.refresh),
              onPressed: () => _load(_relDir),
            ),
          ],
        ),
        body: Column(
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
              child: Text(
                '/${_relDir.isEmpty ? '' : '$_relDir/'}',
                style: Theme.of(context).textTheme.bodySmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Expanded(child: _buildBody(context)),
          ],
        ),
      ),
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
              FilledButton(onPressed: () => _load(_relDir), child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    final entries = _entries;
    if (entries == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (entries.isEmpty) {
      return const Center(child: Text('空目录'));
    }
    final cs = Theme.of(context).colorScheme;
    return ListView.separated(
      itemCount: entries.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final e = entries[index];
        final playable = !e.isDir && isVideoFileName(e.name);
        final dim = !e.isDir && !playable;
        return ListTile(
          leading: Icon(
            e.isDir
                ? Icons.folder_outlined
                : (playable ? Icons.movie_outlined : Icons.insert_drive_file_outlined),
            color: dim ? cs.onSurfaceVariant.withValues(alpha: 0.5) : null,
          ),
          title: Text(
            e.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: dim ? TextStyle(color: cs.onSurfaceVariant.withValues(alpha: 0.6)) : null,
          ),
          subtitle: e.isDir || e.size <= 0 ? null : Text(formatBytes(e.size)),
          trailing: e.isDir ? const Icon(Icons.chevron_right) : null,
          onTap: () => _open(e),
        );
      },
    );
  }
}
