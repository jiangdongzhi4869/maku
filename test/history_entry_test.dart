import 'package:flutter_test/flutter_test.dart';

import 'package:maku/store.dart';

void main() {
  test('HistoryEntry keeps network metadata and playback state', () {
    final entry = HistoryEntry(
      position: 42.5,
      volume: 80,
      speed: 1.25,
      updatedAt: 1234,
    )
      ..title = 'Episode 01.mp4'
      ..kind = 'webdav'
      ..sourceId = 'src-1'
      ..relPath = 'anime/Episode 01.mp4'
      ..url = ''
      ..userAgent = 'UA'
      ..referrer = 'https://example.com/'
      ..duration = 600
      ..thumbnailPath = '/data/user/0/pkg/files/history_thumbs/a.jpg';

    final restored = HistoryEntry.fromJson(entry.toJson());
    expect(restored.isNetwork, isTrue);
    expect(restored.title, 'Episode 01.mp4');
    expect(restored.kind, 'webdav');
    expect(restored.sourceId, 'src-1');
    expect(restored.relPath, 'anime/Episode 01.mp4');
    expect(restored.url, isEmpty);
    expect(restored.userAgent, 'UA');
    expect(restored.referrer, 'https://example.com/');
    expect(restored.duration, 600);
    expect(restored.thumbnailPath, '/data/user/0/pkg/files/history_thumbs/a.jpg');
    expect(restored.position, 42.5);
    expect(restored.volume, 80);
    expect(restored.speed, 1.25);
    expect(restored.updatedAt, 1234);
  });

  test('legacy local history JSON stays local', () {
    final restored = HistoryEntry.fromJson({
      'position': 10,
      'volume': 50,
      'speed': 1.0,
      'brightness': 60,
      'subtitleTrackId': 1,
      'audioTrackId': 1,
      'externalSubPath': null,
      'subDelay': 0.0,
      'audioDelay': 0.0,
      'updatedAt': 99,
    });
    expect(restored.isNetwork, isFalse);
    expect(restored.title, isEmpty);
    expect(restored.duration, 0);
    expect(restored.thumbnailPath, isEmpty);
    expect(restored.position, 10);
    expect(restored.updatedAt, 99);
  });
}
