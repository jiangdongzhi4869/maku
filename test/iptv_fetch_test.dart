import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maku/iptv_page.dart';

void main() {
  group('fetchIptv', () {
    late HttpServer server;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final resp = req.response;
        try {
          if (req.uri.path == '/ok') {
            resp.headers.contentType = ContentType('audio', 'x-mpegurl');
            resp.write('#EXTM3U\n#EXTINF:-1,CCTV\nhttp://example.com/cctv.m3u8\n');
          } else if (req.uri.path == '/big') {
            // 5 MB, over the 4 MB playlist cap.
            for (var i = 0; i < 5; i++) {
              resp.add(List<int>.filled(1024 * 1024, 0x23));
            }
          }
          await resp.close();
        } catch (_) {
          // The client may close the connection early (cap hit).
        }
      });
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test('parses a small playlist', () async {
      final list = await fetchIptv('http://127.0.0.1:${server.port}/ok');
      expect(list, hasLength(1));
      expect(list.first.name, 'CCTV');
      expect(list.first.url, 'http://example.com/cctv.m3u8');
    });

    test('rejects a body over the 4 MB cap', () async {
      await expectLater(
        fetchIptv('http://127.0.0.1:${server.port}/big'),
        throwsA(isA<String>()),
      );
    });
  });
}
