import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'format.dart';
import 'mpv.dart';

/// Minimal playback page: an mpv surface (platform view) + play/pause and a seek bar.
class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key, required this.path, this.title});

  final String path;
  final String? title;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  double _position = 0;
  double _duration = 0;
  bool _paused = true;
  bool _eof = false;
  bool _fileLoaded = false;
  String? _error;
  bool _dragSeeking = false;
  double _dragValue = 0;

  @override
  void initState() {
    super.initState();
    MakuMpv.channel.setMethodCallHandler(_onMpvCall);
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _start();
  }

  Future<void> _start() async {
    try {
      await MakuMpv.instance.init();
      await MakuMpv.instance.load(widget.path);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _onMpvCall(MethodCall call) async {
    if (!mounted) return;
    switch (call.method) {
      case 'property':
        final args = call.arguments as Map<Object?, Object?>;
        final name = args['name'] as String?;
        final value = args['value'];
        setState(() {
          switch (name) {
            case 'time-pos':
              if (value is num) _position = value.toDouble();
            case 'duration':
              if (value is num) _duration = value.toDouble();
            case 'pause':
              if (value is bool) _paused = value;
            case 'eof-reached':
              if (value is bool) _eof = value;
          }
        });
      case 'fileLoaded':
        setState(() => _fileLoaded = true);
      case 'endFile':
        setState(() => _fileLoaded = false);
    }
  }

  @override
  void dispose() {
    MakuMpv.channel.setMethodCallHandler(null);
    MakuMpv.instance.release();
    SystemChrome.setPreferredOrientations(const []);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final max = _duration > 0 ? _duration : 1.0;
    final shownPos = _dragSeeking ? _dragValue : _position.clamp(0.0, max);
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          AndroidView(
            viewType: 'maku/mpv_view',
            creationParams: const <String, Object?>{},
            creationParamsCodec: const StandardMessageCodec(),
          ),
          if (!_fileLoaded && _error == null)
            const Center(child: CircularProgressIndicator()),
          if (_error != null)
            Center(
              child: Text('Error: $_error', style: const TextStyle(color: Colors.redAccent)),
            ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: SafeArea(
              bottom: false,
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back, color: Colors.white),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  Expanded(
                    child: Text(
                      widget.title ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 16),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SafeArea(
              top: false,
              child: Container(
                color: Colors.black.withValues(alpha: 0.45),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                child: Row(
                  children: [
                    IconButton(
                      icon: Icon(
                        _eof ? Icons.replay : (_paused ? Icons.play_arrow : Icons.pause),
                        color: Colors.white,
                      ),
                      onPressed: () => MakuMpv.instance.setPause(!_paused),
                    ),
                    Text(
                      formatDuration(Duration(milliseconds: (shownPos * 1000).round())),
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                    ),
                    Expanded(
                      child: Slider(
                        value: shownPos.clamp(0.0, max),
                        max: max,
                        onChanged: (v) => setState(() {
                          _dragSeeking = true;
                          _dragValue = v;
                        }),
                        onChangeEnd: (v) {
                          _dragSeeking = false;
                          MakuMpv.instance.seek(v);
                        },
                      ),
                    ),
                    Text(
                      formatDuration(Duration(milliseconds: (_duration * 1000).round())),
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
