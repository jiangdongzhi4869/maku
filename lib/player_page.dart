import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'format.dart';
import 'mpv.dart';
import 'store.dart';

/// Playback page: an mpv surface (platform view), transport controls,
/// gesture layer (tap / double tap / long press / horizontal & vertical drag)
/// and audio / subtitle track selection.
class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key, required this.path, this.title});

  final String path;
  final String? title;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  // Playback state (driven by mpv property events).
  double _position = 0;
  double _duration = 0;
  double _speed = 1.0;
  double _volume = 100;
  bool _paused = true;
  bool _eof = false;
  bool _fileLoaded = false;
  String? _error;
  List<Track> _tracks = const [];

  // Controls & OSD.
  bool _controlsVisible = true;
  Timer? _hideTimer;
  String? _osd;
  Timer? _osdTimer;

  // Gesture state.
  bool _dragSeeking = false;
  double _dragValue = 0;
  double _seekStartPos = 0;
  double _seekDeltaX = 0;
  bool _verticalLeft = true;
  double _brightness = 0.5;
  double _speedBeforeLongPress = 1.0;
  bool _boosting = false;
  Timer? _saveTimer;
  double _doubleTapX = 0;

  PlayerSettings get _p => MakuStore.instance.player;

  @override
  void initState() {
    super.initState();
    MakuMpv.channel.setMethodCallHandler(_onMpvCall);
    MakuMpv.instance.setKeepScreenOn(true);
    MakuMpv.instance.getBrightness().then((v) {
      if (mounted) _brightness = v.clamp(0.01, 1.0);
    }).catchError((_) {});
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) => _saveState());
    _start();
  }

  Future<void> _start() async {
    try {
      await MakuMpv.instance.init();
      await MakuMpv.instance.setProperty('sub-auto', _p.subtitleAutoLoad ? 'exact' : 'no');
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
        if (name == 'pause') {
          final paused = value is bool ? value : _paused;
          setState(() {
            _paused = paused;
            if (paused) _controlsVisible = true;
          });
          _scheduleHide();
          return;
        }
        setState(() {
          switch (name) {
            case 'time-pos':
              if (value is num) _position = value.toDouble();
            case 'duration':
              if (value is num) _duration = value.toDouble();
            case 'eof-reached':
              if (value is bool) _eof = value;
            case 'speed':
              if (value is num) _speed = value.toDouble();
            case 'volume':
              if (value is num) _volume = value.toDouble();
          }
        });
      case 'fileLoaded':
        setState(() => _fileLoaded = true);
        _refreshTracks();
        _scheduleHide();
        _restoreState();
      case 'endFile':
        setState(() => _fileLoaded = false);
    }
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _saveState();
    _hideTimer?.cancel();
    _osdTimer?.cancel();
    MakuMpv.channel.setMethodCallHandler(null);
    MakuMpv.instance.release();
    MakuMpv.instance.setKeepScreenOn(false);
    MakuMpv.instance.resetBrightness();
    SystemChrome.setPreferredOrientations(const []);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  // ---- controls visibility & OSD ----

  void _scheduleHide() {
    _hideTimer?.cancel();
    if (_paused || !_p.autoHideControls) return;
    _hideTimer = Timer(Duration(seconds: _p.autoHideSeconds), () {
      if (mounted && !_paused) setState(() => _controlsVisible = false);
    });
  }

  void _showControls() {
    if (!_controlsVisible) setState(() => _controlsVisible = true);
    _scheduleHide();
  }

  void _toggleControls() {
    if (_controlsVisible) {
      _hideTimer?.cancel();
      setState(() => _controlsVisible = false);
    } else {
      _showControls();
    }
  }

  void _showOsd(String text) {
    _osdTimer?.cancel();
    setState(() => _osd = text);
    _osdTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _osd = null);
    });
  }

  // ---- playback history ----

  int? _selectedTrackId(String type) {
    for (final t in _tracks) {
      if (t.type == type && t.selected) return t.id;
    }
    return null;
  }

  void _saveState() {
    if (!_fileLoaded || _duration <= 0) return;
    MakuStore.instance.saveHistory(
      widget.path,
      HistoryEntry(
        position: _position,
        volume: _volume,
        speed: _speed,
        brightness: _brightness,
        subtitleTrackId: _selectedTrackId('sub'),
        audioTrackId: _selectedTrackId('audio'),
      ),
    );
  }

  Future<void> _restoreState() async {
    final entry = MakuStore.instance.history[widget.path];
    if (entry == null) return;
    final s = MakuStore.instance.settings;
    await Future<void>.delayed(const Duration(milliseconds: 400));
    if (!mounted) return;
    if (s.restorePosition &&
        entry.position > 1 &&
        (_duration <= 0 || entry.position < _duration - 5)) {
      _position = entry.position;
      await MakuMpv.instance.seek(entry.position);
      _showOsd('恢复进度 ${formatDuration(Duration(milliseconds: (entry.position * 1000).round()))}');
    }
    if (s.restoreVolume && entry.volume != null) {
      await MakuMpv.instance.setProperty('volume', entry.volume!.toStringAsFixed(1));
    }
    if (s.restoreSpeed && entry.speed != null && entry.speed! > 0) {
      await MakuMpv.instance.setProperty('speed', entry.speed!.toStringAsFixed(2));
    }
    if (s.restoreBrightness && entry.brightness != null) {
      _brightness = entry.brightness!.clamp(0.01, 1.0);
      await MakuMpv.instance.setBrightness(_brightness);
    }
    final tracks = await MakuMpv.instance.getTracks();
    if (!mounted) return;
    setState(() => _tracks = tracks);
    if (s.restoreSubtitleTrack &&
        entry.subtitleTrackId != null &&
        tracks.any((t) => t.type == 'sub' && t.id == entry.subtitleTrackId)) {
      await MakuMpv.instance.setProperty('sid', '${entry.subtitleTrackId}');
    }
    if (s.restoreAudioTrack &&
        entry.audioTrackId != null &&
        tracks.any((t) => t.type == 'audio' && t.id == entry.audioTrackId)) {
      await MakuMpv.instance.setProperty('aid', '${entry.audioTrackId}');
    }
    await _refreshTracks();
  }

  // ---- gestures ----

  void _onDoubleTapDown(TapDownDetails d) {
    _doubleTapX = d.localPosition.dx;
  }

  void _onDoubleTap() {
    if (_p.doubleTapSeekEnabled) {
      final width = MediaQuery.sizeOf(context).width;
      final sec = _p.doubleTapSeekSeconds.toDouble();
      final forward = _doubleTapX >= width / 2;
      final target = (_position + (forward ? sec : -sec)).clamp(0.0, _duration > 0 ? _duration : 0.0);
      MakuMpv.instance.seek(target);
      _showOsd('${forward ? '快进' : '快退'} ${_p.doubleTapSeekSeconds}s');
    } else if (_p.doubleTapEnabled) {
      MakuMpv.instance.setPause(!_paused);
    }
  }

  void _onLongPressStart(LongPressStartDetails d) {
    if (!_p.longPressEnabled) return;
    _speedBeforeLongPress = _speed;
    _boosting = true;
    final target = _p.longPressSpeed;
    MakuMpv.instance.setProperty('speed', target.toStringAsFixed(2));
    _showOsd('${target.toStringAsFixed(2)}x 快进中');
  }

  void _onLongPressEnd(LongPressEndDetails d) {
    if (!_boosting) return;
    _boosting = false;
    MakuMpv.instance.setProperty('speed', _speedBeforeLongPress.toString());
    _showOsd('${_speedBeforeLongPress.toStringAsFixed(2)}x');
  }

  void _onHorizontalDragStart(DragStartDetails d) {
    if (!_p.horizontalDragEnabled || _duration <= 0) return;
    _dragSeeking = true;
    _seekStartPos = _position;
    _seekDeltaX = 0;
    _dragValue = _position;
  }

  void _onHorizontalDragUpdate(DragUpdateDetails d) {
    if (!_dragSeeking) return;
    final width = MediaQuery.sizeOf(context).width;
    _seekDeltaX += d.primaryDelta ?? 0;
    final target = (_seekStartPos + _seekDeltaX / width * _duration).clamp(0.0, _duration);
    setState(() => _dragValue = target);
    _showOsd(
      '${formatDuration(Duration(milliseconds: (target * 1000).round()))} / '
      '${formatDuration(Duration(milliseconds: (_duration * 1000).round()))}',
    );
  }

  void _onHorizontalDragEnd(DragEndDetails d) {
    if (!_dragSeeking) return;
    _dragSeeking = false;
    MakuMpv.instance.seek(_dragValue);
  }

  void _onVerticalDragStart(DragStartDetails d) {
    final width = MediaQuery.sizeOf(context).width;
    _verticalLeft = d.localPosition.dx < width / 2;
  }

  void _onVerticalDragUpdate(DragUpdateDetails d) {
    final height = MediaQuery.sizeOf(context).height;
    final delta = -(d.primaryDelta ?? 0) / height;
    if (_verticalLeft) {
      if (!_p.verticalLeftEnabled) return;
      _brightness = (_brightness + delta).clamp(0.01, 1.0);
      MakuMpv.instance.setBrightness(_brightness);
      _showOsd('亮度 ${(_brightness * 100).round()}%');
    } else {
      if (!_p.verticalRightEnabled) return;
      _volume = (_volume + delta * 100).clamp(0.0, 100.0);
      MakuMpv.instance.setProperty('volume', _volume.toStringAsFixed(1));
      _showOsd('音量 ${_volume.round()}');
    }
  }

  // ---- track & speed sheets ----

  Future<void> _setTrack(String prop, String value) async {
    await MakuMpv.instance.setProperty(prop, value);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await _refreshTracks();
    _saveState();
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
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _toggleControls,
              onDoubleTapDown: _onDoubleTapDown,
              onDoubleTap: _onDoubleTap,
              onLongPressStart: _onLongPressStart,
              onLongPressEnd: _onLongPressEnd,
              onHorizontalDragStart: _onHorizontalDragStart,
              onHorizontalDragUpdate: _onHorizontalDragUpdate,
              onHorizontalDragEnd: _onHorizontalDragEnd,
              onVerticalDragStart: _onVerticalDragStart,
              onVerticalDragUpdate: _onVerticalDragUpdate,
              child: const SizedBox.expand(),
            ),
          ),
          if (!_fileLoaded && _error == null)
            const Center(child: CircularProgressIndicator()),
          if (_error != null)
            Center(
              child: Text('Error: $_error', style: const TextStyle(color: Colors.redAccent)),
            ),
          if (_osd != null)
            Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  _osd!,
                  style: const TextStyle(color: Colors.white, fontSize: 22),
                ),
              ),
            ),
          if (_controlsVisible)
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
          if (_controlsVisible)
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
