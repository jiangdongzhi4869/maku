import 'package:flutter_test/flutter_test.dart';
import 'package:maku/format.dart';
import 'package:maku/mpv.dart';

void main() {
  group('formatDuration', () {
    test('formats short, long and negative durations', () {
      expect(formatDuration(Duration.zero), '0:00');
      expect(formatDuration(const Duration(seconds: 65)), '1:05');
      expect(formatDuration(const Duration(hours: 1, minutes: 1, seconds: 1)), '1:01:01');
      expect(formatDuration(const Duration(seconds: -5)), '0:00');
    });
  });

  group('formatBytes', () {
    test('formats bytes, KB, MB and GB', () {
      expect(formatBytes(512), '512 B');
      expect(formatBytes(1024), '1.0 KB');
      expect(formatBytes(1536), '1.5 KB');
      expect(formatBytes(100 * 1024), '100 KB');
      expect(formatBytes(1024 * 1024), '1.0 MB');
      expect(formatBytes(2 * 1024 * 1024 * 1024), '2.0 GB');
    });
  });

  group('urlDisplayName / isVideoFileName', () {
    test('uses the last decoded path segment or host', () {
      expect(urlDisplayName('https://example.com/a/b%20c.mp4?x=1'), 'b c.mp4');
      expect(urlDisplayName('https://example.com'), 'example.com');
    });

    test('detects video extensions case-insensitively', () {
      expect(isVideoFileName('movie.MKV'), isTrue);
      expect(isVideoFileName('clip.webm'), isTrue);
      expect(isVideoFileName('notes.txt'), isFalse);
      expect(isVideoFileName('noext'), isFalse);
      expect(isVideoFileName('trailing.'), isFalse);
    });
  });

  group('isLocalNetworkUrl', () {
    test('recognizes private, link-local, multicast, .local and single-label hosts', () {
      expect(isLocalNetworkUrl('http://192.168.0.103/a'), isTrue);
      expect(isLocalNetworkUrl('http://10.1.2.3/a'), isTrue);
      expect(isLocalNetworkUrl('http://172.16.0.1/a'), isTrue);
      expect(isLocalNetworkUrl('http://172.31.255.1/a'), isTrue);
      expect(isLocalNetworkUrl('http://172.32.0.1/a'), isFalse);
      expect(isLocalNetworkUrl('http://169.254.1.2/a'), isTrue);
      expect(isLocalNetworkUrl('udp://239.0.0.1:1234'), isTrue);
      expect(isLocalNetworkUrl('http://nas.local/a'), isTrue);
      expect(isLocalNetworkUrl('http://nas/a'), isTrue);
      expect(isLocalNetworkUrl('smb://[fe80::1]/share'), isTrue);
      expect(isLocalNetworkUrl('http://[fd00::1]/a'), isTrue);
      // CGNAT 100.64.0.0/10 (e.g. Tailscale) and IPv6 multicast.
      expect(isLocalNetworkUrl('http://100.64.0.1/a'), isTrue);
      expect(isLocalNetworkUrl('http://100.127.255.254/a'), isTrue);
      expect(isLocalNetworkUrl('http://100.63.255.255/a'), isFalse);
      expect(isLocalNetworkUrl('http://100.128.0.1/a'), isFalse);
      expect(isLocalNetworkUrl('http://[ff02::1]/a'), isTrue);
      // IPv4-mapped IPv6 addresses are judged by the embedded IPv4 address.
      expect(isLocalNetworkUrl('http://[::ffff:192.168.1.1]/a'), isTrue);
      expect(isLocalNetworkUrl('http://[::ffff:100.64.0.1]/a'), isTrue);
      expect(isLocalNetworkUrl('http://[::ffff:8.8.8.8]/a'), isFalse);
      expect(isLocalNetworkUrl('http://[::ffff:127.0.0.1]/a'), isFalse);
    });

    test('rejects public hosts, loopback and localhost', () {
      expect(isLocalNetworkUrl('https://example.com/video.mp4'), isFalse);
      expect(isLocalNetworkUrl('http://127.0.0.1:8080/a'), isFalse);
      expect(isLocalNetworkUrl('http://localhost:8080/a'), isFalse);
      expect(isLocalNetworkUrl('http://[::1]/a'), isFalse);
    });
  });
}
