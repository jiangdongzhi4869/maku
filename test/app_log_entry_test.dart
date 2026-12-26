import 'package:flutter_test/flutter_test.dart';
import 'package:maku/mpv.dart';

void main() {
  group('AppLogEntry.fromMap', () {
    test('parses a native log entry', () {
      final e = AppLogEntry.fromMap({
        't': 1700000000123,
        'l': 'E',
        'm': 'renderer',
        's': 'vkCreateDevice failed: -3',
      });
      expect(e.timeMs, 1700000000123);
      expect(e.level, 'E');
      expect(e.isError, isTrue);
      expect(e.module, 'renderer');
      expect(e.message, 'vkCreateDevice failed: -3');
    });

    test('tolerates missing fields', () {
      final e = AppLogEntry.fromMap(const {});
      expect(e.timeMs, 0);
      expect(e.level, 'W');
      expect(e.isError, isFalse);
      expect(e.module, '');
      expect(e.message, '');
    });
  });
}
