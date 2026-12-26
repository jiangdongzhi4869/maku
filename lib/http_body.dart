import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

/// Reads a response body with a hard byte cap and an overall time limit.
///
/// Unlike a plain `stream.timeout` (which only fires while no data arrives),
/// [timeout] here covers the whole body read, so a server trickling one byte
/// every few seconds cannot keep the read alive forever. The subscription is
/// cancelled as soon as either limit is hit.
Future<String> readLimitedBody(
  Stream<List<int>> stream, {
  int maxBytes = 16 * 1024 * 1024,
  Duration timeout = const Duration(seconds: 20),
}) {
  final completer = Completer<String>();
  final builder = BytesBuilder(copy: false);
  StreamSubscription<List<int>>? sub;
  Timer? timer;
  var done = false;

  void finish([Object? error, StackTrace? stackTrace]) {
    if (done) return;
    done = true;
    timer?.cancel();
    sub?.cancel();
    if (error != null) {
      completer.completeError(error, stackTrace);
    } else {
      completer.complete(
        utf8.decode(builder.takeBytes(), allowMalformed: true),
      );
    }
  }

  timer = Timer(timeout, () {
    finish(TimeoutException('响应超时', timeout));
  });
  sub = stream.listen(
    (chunk) {
      if (done) return;
      builder.add(chunk);
      if (builder.length > maxBytes) {
        finish('响应过大（超过 ${maxBytes ~/ (1024 * 1024)} MB）');
      }
    },
    onError: (Object e, StackTrace st) {
      finish(e, st);
    },
    onDone: () {
      finish();
    },
    cancelOnError: true,
  );
  if (done) sub.cancel();
  return completer.future;
}
