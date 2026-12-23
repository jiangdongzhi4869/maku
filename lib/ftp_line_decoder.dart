import 'dart:convert';

/// Incrementally splits raw FTP byte chunks into text lines.
///
/// Bytes are buffered until a `0x0A` newline arrives and each complete line is
/// decoded as UTF-8 as a whole, so a multi-byte character split across TCP
/// chunks is never corrupted. A trailing `\r` (CRLF) is stripped.
class FtpLineDecoder {
  FtpLineDecoder({this.maxPendingBytes = 1024 * 1024});

  /// Upper bound for an unterminated pending line; exceeding it sets [error].
  final int maxPendingBytes;

  final List<int> _pending = [];
  final List<String> _lines = [];

  /// Non-null when the pending buffer exceeded [maxPendingBytes].
  String? error;

  bool get hasLine => _lines.isNotEmpty;

  /// Returns the oldest complete line; call only when [hasLine] is true.
  String takeLine() => _lines.removeAt(0);

  /// Appends a raw chunk and extracts every complete line it finishes.
  void add(List<int> data) {
    if (error != null) return;
    _pending.addAll(data);
    if (_pending.length > maxPendingBytes) {
      _pending.clear();
      _lines.clear();
      error = 'FTP 响应过长';
      return;
    }
    var start = 0;
    for (var i = 0; i < _pending.length; i++) {
      if (_pending[i] != 0x0A) continue;
      var end = i;
      if (end > start && _pending[end - 1] == 0x0D) end--;
      _lines.add(utf8.decode(_pending.sublist(start, end), allowMalformed: true));
      start = i + 1;
    }
    if (start > 0) _pending.removeRange(0, start);
  }
}
