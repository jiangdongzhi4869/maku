import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'format.dart';
import 'mpv.dart';

/// Minimal playback page: an mpv surface (platform view), transport controls,
/// frame stepping, speed and audio / subtitle track selection.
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
  double _speed = 1.0;
  bool _paused = true;
  bool _eof = false;
  bool _fileLoaded = false;
  String? _error;
  bool _dragSeeking = false;
  double _dragValue = 0;
  List<Track> _tracks = const [];

  @override
  void initState() {
    super.initState();
    MakuMpv.channel.setMethodCallHandler(_onMpvCall);
    MakuMpv.instance.setKeepScreenOn(true);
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

  Future<void> _refreshTracks() async {
    try {
      final tracks = await MakuMpv.instance.getTracks();
      if (mounted) setState(() => _tracks = tracks);
    } catch (_) {}
  }

  Future<void> _onMpvCall(MethodCall call) async {
    if (!mounted) return;
    switch (call.method) {
      case 'property':
        final args = call.arguments as Map<Object?, Object?>;
        final name = args['name'] as String?;
        final value = args['value'];
        if (name == 'track-list') {
          _refreshTracks();
          return;
        }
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
            case 'speed':
              if (value is num) _speed = value.toDouble();
          }
        });
      case 'fileLoaded':
        setState(() => _fileLoaded = true);
        _refreshTracks();
      case 'endFile':
        setState(() => _fileLoaded = false);
    }
  }

  @override
  void dispose() {
    MakuMpv.channel.setMethodCallHandler(null);
    MakuMpv.instance.release();
    MakuMpv.instance.setKeepScreenOn(false);
    SystemChrome.setPreferredOrientations(const []);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  Future<void> _setTrack(String prop, String value) async {
    await MakuMpv.instance.setProperty(prop, value);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await _refreshTracks();
  }

  Future<void> _showTrackSheet({required bool subtitle}) async {
    final type = subtitle ? 'sub' : 'audio';
    final prop = subtitle ? 'sid' : 'aid';
    final tracks = _tracks.where((t) => t.type == type).toList();
    final anySelected = tracks.any((t) => t.selected);
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                subtitle ? '字幕轨道' : '音频轨道',
                style: Theme.of(ctx).textTheme.titleMedium,
              ),
            ),
            ListTile(
              leading: Icon(anySelected ? Icons.radio_button_unchecked : Icons.radio_button_checked),
              title: const Text('关闭'),
              onTap: () {
                Navigator.of(ctx).pop();
                _setTrack(prop, 'no');
              },
            ),
            for (final t in tracks)
              ListTile(
                leading: Icon(t.selected ? Icons.radio_button_checked : Icons.radio_button_unchecked),
                title: Text(t.label),
                subtitle: t.external ? const Text('外挂') : null,
                onTap: () {
                  Navigator.of(ctx).pop();
                  _setTrack(prop, '${t.id}');
                },
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _showSpeedSheet() async {
    const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0];
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(padding: EdgeInsets.all(16), child: Text('播放倍速')),
            for (final s in speeds)
              ListTile(
                leading: Icon((s - _speed).abs() < 0.001
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked),
                title: Text('${s}x'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  MakuMpv.instance.setProperty('speed', '$s');
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _barButton(IconData icon, String tooltip, VoidCallback onPressed) {
    return IconButton(
      icon: Icon(icon, color: Colors.white),
      tooltip: tooltip,
      onPressed: onPressed,
    );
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
                padding: const EdgeInsets.only(left: 8, right: 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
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
                    Row(
                      children: [
                        const Spacer(),
                        _barButton(Icons.navigate_before, '上一帧',
                            () => MakuMpv.instance.command(['frame-back-step'])),
                        _barButton(Icons.navigate_next, '下一帧',
                            () => MakuMpv.instance.command(['frame-step'])),
                        TextButton(
                          onPressed: _showSpeedSheet,
                          child: Text('${_speed.toStringAsFixed(2)}x',
                              style: const TextStyle(color: Colors.white)),
                        ),
                        TextButton(
                          onPressed: () => _showTrackSheet(subtitle: true),
                          child: const Text('字幕', style: TextStyle(color: Colors.white)),
                        ),
                        TextButton(
                          onPressed: () => _showTrackSheet(subtitle: false),
                          child: const Text('音轨', style: TextStyle(color: Colors.white)),
                        ),
                      ],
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
