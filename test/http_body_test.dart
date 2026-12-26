import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:maku/http_body.dart';

void main() {
  group('readLimitedBody', () {
    test('collects chunks and decodes UTF-8', () async {
      final bytes = utf8.encode('hello 世界');
      final chunks = <List<int>>[];
      for (var i = 0; i < bytes.length; i += 4) {
        final end = i + 4 > bytes.length ? bytes.length : i + 4;
        chunks.add(bytes.sublist(i, end));
      }
      expect(await readLimitedBody(Stream.fromIterable(chunks)), 'hello 世界');
    });

    test('throws when the body exceeds maxBytes', () async {
      final body = Stream<List<int>>.fromIterable([
        List<int>.filled(600, 0x61),
        List<int>.filled(600, 0x61),
      ]);
      await expectLater(
        readLimitedBody(body, maxBytes: 1024),
        throwsA(isA<String>()),
      );
    });

    test('throws TimeoutException when the body never finishes', () async {
      final controller = StreamController<List<int>>();
      addTearDown(controller.close);
      final future = readLimitedBody(
        controller.stream,
        timeout: const Duration(milliseconds: 50),
      );
      controller.add([0x61]);
      await expectLater(future, throwsA(isA<TimeoutException>()));
    });

    test('overall timeout fires even while chunks keep trickling', () async {
      final controller = StreamController<List<int>>();
      final timer = Timer.periodic(
        const Duration(milliseconds: 10),
        (_) => controller.add([0x61]),
      );
      addTearDown(() {
        timer.cancel();
        controller.close();
      });
      await expectLater(
        readLimitedBody(
          controller.stream,
          timeout: const Duration(milliseconds: 80),
        ),
        throwsA(isA<TimeoutException>()),
      );
    });
  });
}
