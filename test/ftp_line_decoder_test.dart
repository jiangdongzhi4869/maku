import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:maku/ftp_line_decoder.dart';

void main() {
  group('FtpLineDecoder', () {
    test('decodes a UTF-8 multi-byte character split across chunks', () {
      final d = FtpLineDecoder();
      final bytes = utf8.encode('drwxr-xr-x 2 ftp ftp 0 Jan 01 00:00 测试目录\r\n');
      final prefix = utf8.encode('drwxr-xr-x 2 ftp ftp 0 Jan 01 00:00 ').length;
      // Cut inside the 3-byte UTF-8 sequence for 测 (E6 B5 8B).
      d.add(bytes.sublist(0, prefix + 1));
      expect(d.hasLine, isFalse);
      d.add(bytes.sublist(prefix + 1, prefix + 2));
      expect(d.hasLine, isFalse);
      d.add(bytes.sublist(prefix + 2));
      expect(d.hasLine, isTrue);
      expect(d.takeLine(), 'drwxr-xr-x 2 ftp ftp 0 Jan 01 00:00 测试目录');
      expect(d.hasLine, isFalse);
    });

    test('handles CRLF, bare LF and several lines in one chunk', () {
      final d = FtpLineDecoder();
      d.add(utf8.encode('220 ready\r\n331 need pass\n230 logged in\r\n'));
      final lines = <String>[];
      while (d.hasLine) {
        lines.add(d.takeLine());
      }
      expect(lines, ['220 ready', '331 need pass', '230 logged in']);
    });

    test('keeps an unterminated line pending until the newline arrives', () {
      final d = FtpLineDecoder();
      d.add(utf8.encode('150 opening'));
      expect(d.hasLine, isFalse);
      d.add(utf8.encode(' data connection\r\n226 done\r\n'));
      expect(d.takeLine(), '150 opening data connection');
      expect(d.takeLine(), '226 done');
      expect(d.hasLine, isFalse);
    });

    test('flags an oversized unterminated line and stops accepting data', () {
      final d = FtpLineDecoder(maxPendingBytes: 8);
      d.add(utf8.encode('123456789'));
      expect(d.error, 'FTP 响应过长');
      expect(d.hasLine, isFalse);
      d.add(utf8.encode('\n'));
      expect(d.hasLine, isFalse);
    });
  });
}
