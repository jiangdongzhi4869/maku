import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'format.dart';
import 'mpv.dart';
import 'store.dart';

/// Playback page: an mpv surface (platform view), transport controls,
/// gesture layer (tap / double tap / long press / horizontal & vertical drag),
/// track selection, subtitle styles and a same-folder playlist.
class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key, required this.path, this.title, this.playlist});

  final String path;
  final String? title;

  /// Same-folder videos; when null/empty a single-item playlist is built from [path].
  final List<VideoItem>? playlist;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> with SingleTickerProviderStateMixin {
  // Playback state (driven by mpv property events).
  double _position = 0;
  double _duration = 0;
  double _speed = 1.0;
  double _volume = 100; // system media volume, percent 0..100
  bool _paused = true;
  bool _eof = false;
  bool _fileLoaded = false;
  String? _error;
  List<Track> _tracks = const [];

  // Playlist.
  late final List<VideoItem> _playlist;
  late int _index;
  bool _autoNextScheduled = false;

  // Entries that failed to open (dead IPTV channels / broken links); they are
  // skipped automatically until one plays, or an error is shown if all fail.
  final Set<int> _failedIndices = {};
  Timer? _skipFailedTimer;

  /// Local path of the external subtitle file picked for the current video.
  String? _externalSubPath;

  // Controls & OSD.
  bool _controlsVisible = true;
  bool _inPip = false;
  // Set when the user starts leaving the player so playback is stopped
  // immediately instead of waiting for the route pop animation / dispose().
  bool _leaving = false;
  // Last whole second persisted while in PiP (saves roughly once per second).
  int _lastPipSaveSecond = -1;
  // mpv stats overlay page currently shown: 0 hidden, 1 general, 2 frame
  // timing, 3 cache (input cache).
  int _statsPage = 0;
  // Open side panel in the player: null, 'playlist' or 'more'.
  String? _openPanel;

  // Rows currently expanded inline inside the «更多» side panel: subtitle,
  // audio, delay, speed and scale.
  final Set<String> _expandedMoreRows = {};
  Timer? _hideTimer;
  String? _osd;
  Timer? _osdTimer;
  // Screenshot thumbnail popup (Reex-style): slides in from the left edge,
  // holds briefly, then slides back out.
  late final AnimationController _shotAnim;
  String? _shotPreview;
  Timer? _shotTimer;
  int _shotSeq = 0;
  Timer? _historyThumbTimer;

  // Gesture state.
  bool _dragSeeking = false;
  double _dragValue = 0;
  double _seekStartPos = 0;
  double _seekDeltaX = 0;
  bool _verticalLeft = true;
  double _brightness = 50; // window brightness, percent 0..100
  double _speedBeforeLongPress = 1.0;
  bool _boosting = false;
  Timer? _saveTimer;
  double _doubleTapX = 0;
  double _subDelay = 0;
  double _audioDelay = 0;

  // Video transform: horizontal mirror and portrait flag (hides the rotate
  // button for portrait videos).
  bool _mirrored = false;
  // Frame interpolation state: persisted master switch (shared with
  // Settings → 插帧与超分), live renderer stats for the FPS/latency badge, and
  // independent subtitle layer sync bookkeeping.
  bool _interpOn = false;
  PlayerStats _stats = const PlayerStats();
  Timer? _statsTimer;
  Timer? _subSyncTimer;
  String? _lastSubSourceKey;
  // Flutter texture showing the video domain output (native Vulkan renderer /
  // ZeroFG interpolation or mpv fallback). Displayed by Flutter's Texture
  // widget; the domain follows the video resolution, independent of the
  // window size, so rotation / PiP never rebuilds the renderer.
  int? _textureId;
  int _texW = 0;
  int _texH = 0;
  // Frozen frame shown over the video surface while it is being recreated
  // around the subtitle picker / orientation change.
  String? _coverPath;
  bool _videoPortrait = false;
  bool _landscapeReversed = false;
  int _videoDw = 0;
  int _videoDh = 0;
  bool _started = false;
  bool _orientationKnown = true;
  Timer? _startFallbackTimer;

  PlayerSettings get _p => MakuStore.instance.player;
  SubtitleSettings get _sub => _p.sub;

  VideoItem get _current => _playlist[_index];
  String get _currentPath => _current.path;
  String get _currentTitle => _current.name;

  @override
  void initState() {
    super.initState();
    _interpOn = _p.interpEnabled;
    _shotAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 160),
    );
    final src = widget.playlist;
    if (src != null && src.isNotEmpty) {
      _playlist = src;
      final i = src.indexWhere((v) => v.path == widget.path);
      _index = i >= 0 ? i : 0;
    } else {
      final name = widget.title ?? widget.path.split('/').last;
      _playlist = [
        VideoItem(
          path: widget.path,
          name: name,
          durationMs: 0,
          sizeBytes: 0,
          width: 0,
          height: 0,
        ),
      ];
      _index = 0;
    }
    // Local files know their orientation up front; URL streams are checked
    // once mpv reports the video size (screen orientation stays as-is until then).
    _orientationKnown = _current.width > 0 && _current.height > 0;
    _videoPortrait = _orientationKnown && _current.height > _current.width;
    MakuMpv.channel.setMethodCallHandler(_onMpvCall);
    MakuMpv.instance.setKeepScreenOn(true);
    MakuMpv.instance.getBrightness().then((v) {
      if (mounted) _brightness = v.clamp(0.0, 100.0);
    }).catchError((_) {});
    _refreshVolume();
    if (_orientationKnown) _applyOrientation(_videoPortrait);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) => _saveState());
    // _start() is triggered from build() once the screen has the video's
    // orientation: creating the video surface while the activity is rotating
    // can crash the app. Fall back to starting anyway after a short wait.
    _startFallbackTimer = Timer(const Duration(seconds: 2), () {
      if (mounted && !_started) setState(() => _orientationKnown = false);
    });
  }

  /// Landscape videos play in landscape; portrait videos play in portrait.
  /// For landscape, a single orientation is requested so Android actually
  /// rotates the display (SCREEN_ORIENTATION_LANDSCAPE / REVERSE_LANDSCAPE),
  /// which also turns the system status/gesture bars with it (like Reex).
  void _applyOrientation(bool portrait, {bool reversed = false}) {
    SystemChrome.setPreferredOrientations(
      portrait
          ? const [DeviceOrientation.portraitUp]
          : [
              reversed
                  ? DeviceOrientation.landscapeRight
                  : DeviceOrientation.landscapeLeft,
            ],
    );
  }

  /// Rotates the activity only when the screen orientation differs from what
  /// the current video needs.
  void _applyOrientationIfNeeded() {
    if (!_orientationKnown) return;
    final size = MediaQuery.sizeOf(context);
    final uiPortrait = size.height > size.width;
    if (uiPortrait != _videoPortrait) _applyOrientation(_videoPortrait);
  }

  static int _even(int v) => ((v + 1) ~/ 2) * 2;

  /// Render / interpolation domain: follows the video resolution, long side
  /// clamped to 1280..1920 and rounded to even pixels (portrait videos work
  /// the same way). Independent of the window size, so rotation and PiP never
  /// rebuild the renderer; PiP uses the same domain texture scaled by Flutter.
  (int, int) _videoDomain() {
    var vw = _videoDw;
    var vh = _videoDh;
    if (vw <= 0 || vh <= 0) {
      vw = _current.width;
      vh = _current.height;
    }
    if (vw <= 0 || vh <= 0) {
      vw = 1920;
      vh = 1080;
    }
    final longSide = math.max(vw, vh);
    double scale = 1.0;
    if (longSide > 1920) {
      scale = 1920 / longSide;
    } else if (longSide < 1280) {
      scale = 1280 / longSide;
    }
    final w = _even((vw * scale).round()).clamp(64, 4096);
    final h = _even((vh * scale).round()).clamp(64, 4096);
    return (w, h);
  }

  /// Creates the video-domain Flutter texture (native renderer on top of it).
  /// Must happen before mpv is initialised so the engine attaches it and loads
  /// into it.
  Future<void> _ensureTexture() async {
    if (_textureId != null) return;
    final (w, h) = _videoDomain();
    final id = await MakuMpv.instance.createVideoTexture(w, h);
    _texW = w;
    _texH = h;
    if (mounted) setState(() => _textureId = id);
  }

  /// Rebuilds the renderer when the video domain changes (actual video size
  /// learned from mpv, or the playlist switches to another resolution).
  void _updateVideoDomain() {
    if (_textureId == null) return;
    final (w, h) = _videoDomain();
    if (w != _texW || h != _texH) _applyTextureSize(w, h);
  }

  Future<void> _applyTextureSize(int w, int h) async {
    if (_textureId == null) return;
    if (w == _texW && h == _texH) return;
    setState(() {
      _texW = w;
      _texH = h;
    });
    try {
      await MakuMpv.instance.resizeVideoTexture(w, h);
    } catch (_) {}
  }

  Future<void> _start() async {
    try {
      await _ensureTexture();
      // Interpolation and the full-size canvas are persisted settings shared
      // with Settings → 插帧与超分 (and the 更多 sheet).
      await MakuMpv.instance.setInterpolationFullSize(_p.interpFullSize);
      final interpOk = await MakuMpv.instance.setInterpolation(_interpOn);
      if (_interpOn && !interpOk) {
        _interpOn = false;
        if (_p.interpEnabled) {
          _p.interpEnabled = false;
          unawaited(MakuStore.instance.saveSettings());
        }
        if (mounted) _showOsd('插帧不可用（设备不支持）');
      }
      await MakuMpv.instance.setSubtitleDelay(0);
      await MakuMpv.instance.setSubtitleSource();
      await MakuMpv.instance.init();
      // Volume is controlled through the system media stream, keep mpv at 100%.
      await MakuMpv.instance.setProperty('volume', '100');
      await MakuMpv.instance.setProperty('options/hwdec', _effectiveHwdec);
      await _applyAudioDecode();
      // 快速定位 (like Reex): keyframe seeks for speed, lower precision.
      await MakuMpv.instance.setProperty('options/hr-seek', _p.fastSeek ? 'no' : 'yes');
      // mpv built-in stats overlay (stats.lua): font_size 20 -> 22 (+1sp).
      await MakuMpv.instance.setProperty('options/script-opts', 'stats-font_size=22');
      await _applyVideoScale();
      await _applySubtitleStyle();
      await MakuMpv.instance.setProperty('sub-auto', _p.subtitleAutoLoad ? 'exact' : 'no');
      await _applyShaderChain();
      await MakuMpv.instance.load(_currentPath,
          userAgent: _current.userAgent, referrer: _current.referrer);
      _statsTimer?.cancel();
      _statsTimer = Timer.periodic(const Duration(milliseconds: 500), (_) => _pollStats());
      unawaited(_pollStats());
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _pollStats() async {
    if (!mounted) return;
    try {
      final s = await MakuMpv.instance.getStats();
      if (!mounted) return;
      // Self-heal after a renderer rebuild: re-apply the page's choices.
      if (s.active && s.interpolationAvailable && _interpOn != s.interpolating) {
        await MakuMpv.instance.setInterpolation(_interpOn);
      }
      if (s.active && _p.interpFullSize != s.fullSize) {
        await MakuMpv.instance.setInterpolationFullSize(_p.interpFullSize);
      }
      if (!mounted) return;
      setState(() => _stats = s);
    } catch (_) {}
  }

  /// Pushes the subtitle style settings to mpv's sub-* options.
  Future<void> _applySubtitleStyle() async {
    final s = _sub;
    final props = <String, String>{
      'sub-font': s.fontFamily,
      'sub-font-size': '${s.fontSize}',
      'sub-color': SubtitleSettings.mpvColor(s.textColor),
      'sub-border-color': SubtitleSettings.mpvColor(s.outlineColor),
      'sub-border-size': s.outlineSize.toStringAsFixed(2),
      'sub-shadow-color': SubtitleSettings.mpvColor(0xFF000000, alphaScale: 0.6),
      'sub-shadow-offset': s.shadowOffset.toStringAsFixed(2),
      'sub-bold': s.bold ? 'yes' : 'no',
      'sub-ass-override': s.assOverride ? 'force' : 'no',
    };
    for (final e in props.entries) {
      await MakuMpv.instance.setProperty(e.key, e.value);
    }
  }

  Future<void> _refreshTracks() async {
    try {
      final tracks = await MakuMpv.instance.getTracks();
      if (mounted) {
        setState(() => _tracks = tracks);
        _scheduleSubtitleLayerSync();
      }
    } catch (_) {}
  }

  /// Debounces subtitle layer updates: mpv emits several track-list changes
  /// around load / track restore.
  void _scheduleSubtitleLayerSync() {
    _subSyncTimer?.cancel();
    _subSyncTimer = Timer(const Duration(milliseconds: 150), () {
      if (mounted) _syncSubtitleLayer();
    });
  }

  /// Decides what the native independent subtitle layer should draw:
  /// external subtitles (ASS/SSA/SRT, local files) and embedded MKV ASS/SSA
  /// tracks go through libass outside the interpolation pipeline; everything
  /// else (embedded SRT/PGS, network streams, subtitles off) falls back to
  /// mpv's own burned-in rendering.
  Future<void> _syncSubtitleLayer() async {
    Track? sel;
    for (final t in _tracks) {
      if (t.type == 'sub' && t.selected) {
        sel = t;
        break;
      }
    }
    String? videoPath;
    String? externalPath;
    String? title;
    String? lang;
    String? codec;
    var assIndex = -1;
    if (sel != null) {
      title = sel.title;
      lang = sel.lang;
      codec = sel.codec;
      final c = (codec ?? '').toLowerCase();
      if (sel.external) {
        var p = sel.externalFilename ?? '';
        if (p.isEmpty && _externalSubPath != null) p = _externalSubPath!;
        if (p.isNotEmpty && !p.contains('://')) externalPath = p;
      } else if (c == 'ass' || c == 'ssa') {
        if (!_isNetworkPath) videoPath = _currentPath;
        var idx = 0;
        for (final t in _tracks) {
          if (t.type != 'sub' || t.external) continue;
          final tc = (t.codec ?? '').toLowerCase();
          if (tc == 'ass' || tc == 'ssa') {
            if (t.id == sel.id) {
              assIndex = idx;
              break;
            }
            idx++;
          }
        }
      }
    }
    final key = '${videoPath ?? ''}|${externalPath ?? ''}|${title ?? ''}|'
        '${lang ?? ''}|${codec ?? ''}|$assIndex';
    if (key == _lastSubSourceKey) return;
    _lastSubSourceKey = key;
    try {
      await MakuMpv.instance.setSubtitleSource(
        videoPath: videoPath,
        externalPath: externalPath,
        trackTitle: title,
        trackLang: lang,
        codec: codec,
        assIndex: assIndex,
      );
    } catch (_) {}
  }

  Future<void> _setInterpolation(bool on) async {
    if (on == _interpOn) return;
    if (on && _inPip) return;
    var superWasOn = false;
    setState(() {
      _interpOn = on;
      if (on && _p.superResolution) {
        _p.superResolution = false;
        superWasOn = true;
      }
    });
    if (superWasOn) {
      await MakuStore.instance.saveSettings();
      try {
        await MakuMpv.instance.setProperty('options/hwdec', _effectiveHwdec);
      } catch (_) {}
      await _applyShaderChain();
    }
    try {
      final ok = await MakuMpv.instance.setInterpolation(on);
      if (!ok && on) {
        if (mounted) setState(() => _interpOn = false);
        if (_p.interpEnabled) {
          _p.interpEnabled = false;
          await MakuStore.instance.saveSettings();
        }
        _showOsd('插帧不可用（设备不支持）');
        return;
      }
      if (_p.interpEnabled != on) {
        _p.interpEnabled = on;
        await MakuStore.instance.saveSettings();
      }
      _showOsd(on ? (superWasOn ? '插帧 2×：开（已关闭超分辨率）' : '插帧 2×：开') : '插帧 2×：关');
    } catch (_) {
      if (on) {
        if (mounted) setState(() => _interpOn = false);
        _showOsd('插帧不可用');
      }
    }
  }

  Future<void> _setSuperResolution(bool on) async {
    if (on == _p.superResolution) return;
    if (on && _inPip) return;
    var interpWasOn = false;
    setState(() {
      _p.superResolution = on;
      if (on && _interpOn) {
        _interpOn = false;
        _p.interpEnabled = false;
        interpWasOn = true;
      }
    });
    if (interpWasOn) {
      try {
        await MakuMpv.instance.setInterpolation(false);
      } catch (_) {}
    }
    await MakuStore.instance.saveSettings();
    try {
      await MakuMpv.instance.setProperty('options/hwdec', _effectiveHwdec);
    } catch (_) {}
    await _applyShaderChain();
    _showOsd(on ? '超分辨率：开' : '超分辨率：关');
  }

  Future<void> _setInterpFullSize(bool full) async {
    if (_p.interpFullSize != full) {
      setState(() => _p.interpFullSize = full);
      await MakuStore.instance.saveSettings();
    }
    try {
      await MakuMpv.instance.setInterpolationFullSize(full);
    } catch (_) {}
    _showOsd(full ? '全尺寸插帧画布：开' : '全尺寸插帧画布：关');
  }

  Future<void> _setShowStatsBadge(bool show) async {
    if (_p.showStatsBadge == show) return;
    setState(() => _p.showStatsBadge = show);
    await MakuStore.instance.saveSettings();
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
          _syncPlaybackActive();
          return;
        }
        if (name == 'eof-reached') {
          setState(() {
            if (value is bool) _eof = value;
          });
          if (value == true && _fileLoaded) _maybeAutoNext();
          return;
        }
        setState(() {
          switch (name) {
            case 'time-pos':
              if (value is num) _position = value.toDouble();
            case 'duration':
              if (value is num) _duration = value.toDouble();
            case 'speed':
              if (value is num) _speed = value.toDouble();
          }
        });
        if (name == 'time-pos' && _inPip && _fileLoaded && _duration > 0) {
          // Keep the saved position fresh while in PiP so closing the PiP
          // window with X loses at most about a second.
          final sec = _position.floor();
          if (sec != _lastPipSaveSecond) {
            _lastPipSaveSecond = sec;
            _saveState();
          }
        }
      case 'fileLoaded':
        _failedIndices.clear();
        setState(() {
          _fileLoaded = true;
          _error = null;
        });
        _refreshTracks();
        _refreshVideoInfo();
        _scheduleHide();
        _restoreState();
        _syncPlaybackActive();
        if (_isNetworkItem) {
          _historyThumbTimer?.cancel();
          _historyThumbTimer = Timer(
            const Duration(milliseconds: 1500),
            () => unawaited(_captureNetworkThumbnail()),
          );
        }
      case 'endFile':
        final args = call.arguments as Map<Object?, Object?>?;
        final reason = args?['reason'] as int? ?? 0;
        final error = args?['error'] as int? ?? 0;
        setState(() => _fileLoaded = false);
        _syncPlaybackActive();
        // MPV_END_FILE_REASON_ERROR == 4.
        if (reason == 4 || error != 0) _onLoadFailed();
      case 'pipChanged':
        final args = call.arguments as Map<Object?, Object?>?;
        final inPip = args?['inPip'] == true;
        _hideTimer?.cancel();
        _osdTimer?.cancel();
        _shotTimer?.cancel();
        _shotSeq++;
        _shotAnim.value = 0;
        _lastPipSaveSecond = -1;
        if (inPip && _statsPage != 0) {
          // The stats overlay is unreadable in a tiny PiP window.
          _statsPage = 0;
          MakuMpv.instance.command(['script-binding', 'stats/display-stats-toggle']);
        }
        final interpWasOn = _interpOn;
        final superWasOn = _p.superResolution;
        setState(() {
          _inPip = inPip;
          if (inPip) {
            // Frame interpolation is forced off in picture-in-picture and
            // stays off after leaving PiP (the persisted switch turns off too).
            _interpOn = false;
            if (interpWasOn) _p.interpEnabled = false;
            // Super-resolution is disabled in PiP as well to avoid wasting GPU.
            if (superWasOn) _p.superResolution = false;
            _controlsVisible = false;
            _openPanel = null;
            _expandedMoreRows.clear();
            _osd = null;
            _shotPreview = null;
            _dragSeeking = false;
          } else {
            _controlsVisible = true;
          }
        });
        if (inPip && interpWasOn) {
          unawaited(MakuStore.instance.saveSettings());
          unawaited(MakuMpv.instance.setInterpolation(false).catchError((_) => false));
        }
        if (inPip && superWasOn) {
          unawaited(MakuStore.instance.saveSettings());
          unawaited(_applyShaderChain());
          unawaited(MakuMpv.instance
              .setProperty('options/hwdec', _effectiveHwdec)
              .catchError((_) {}));
        }
        _syncPlaybackActive();
        if (!inPip) _scheduleHide();
      case 'pipCloseRequested':
        // The system PiP close (X) button was tapped: persist the exact
        // playback position before native stops playback.
        _saveState();
    }
  }

  /// Stops audio / brightness override the moment the user initiates leaving,
  /// without waiting for the MaterialPageRoute pop animation to finish and
  /// dispose() to send "release" (NextPlayer-style immediate stop).
  void _stopOnLeave() {
    if (_leaving) return;
    _leaving = true;
    _saveState();
    unawaited(MakuMpv.instance.setPause(true).catchError((_) {}));
    unawaited(MakuMpv.instance.setPlaybackActive(false).catchError((_) {}));
    unawaited(MakuMpv.instance.resetBrightness().catchError((_) {}));
  }

  void _leavePlayer() {
    _stopOnLeave();
    Navigator.of(context).maybePop();
  }

  Widget _popGuard(Widget child) => PopScope<void>(
        canPop: _openPanel == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) {
            if (_openPanel != null) _closePanel();
            return;
          }
          _stopOnLeave();
        },
        child: child,
      );

  @override
  void dispose() {
    _saveTimer?.cancel();
    _startFallbackTimer?.cancel();
    _skipFailedTimer?.cancel();
    _subSyncTimer?.cancel();
    _statsTimer?.cancel();
    _saveState();
    _hideTimer?.cancel();
    _osdTimer?.cancel();
    _shotTimer?.cancel();
    _historyThumbTimer?.cancel();
    _shotAnim.dispose();
    unawaited(MakuMpv.instance.setPlaybackActive(false).catchError((_) {}));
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
    if (_inPip || _paused || !_p.autoHideControls) return;
    _hideTimer = Timer(Duration(seconds: _p.autoHideSeconds), () {
      if (mounted && !_paused) setState(() => _controlsVisible = false);
    });
  }

  void _showControls() {
    if (!_controlsVisible) setState(() => _controlsVisible = true);
    _scheduleHide();
  }

  void _toggleControls() {
    if (_inPip) return;
    if (_controlsVisible) {
      _hideTimer?.cancel();
      setState(() => _controlsVisible = false);
    } else {
      _showControls();
    }
  }

  void _showOsd(String text) {
    if (_inPip) return;
    _osdTimer?.cancel();
    setState(() => _osd = text);
    _osdTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _osd = null);
    });
  }

  /// OSD text without a background box: white 23sp with a black outline.
  Widget _osdText(String text) {
    const base = TextStyle(color: Colors.white, fontSize: 23, height: 1.2);
    final stroke = TextStyle(
      fontSize: 23,
      height: 1.2,
      foreground: Paint()
        ..style = PaintingStyle.stroke
        // Half of the stroke lies outside the glyph: 1.0 -> 0.5dp visible edge.
        ..strokeWidth = 1.0
        ..strokeJoin = StrokeJoin.round
        ..color = Colors.black,
    );
    return Stack(
      alignment: Alignment.center,
      children: [
        Text(
          text,
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: stroke,
        ),
        Text(
          text,
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: base,
        ),
      ],
    );
  }

  // ---- playlist ----

  /// Called when the current file reaches EOF: advance to the next entry.
  Future<void> _maybeAutoNext() async {
    if (_autoNextScheduled) return;
    if (_index + 1 >= _playlist.length) return;
    _autoNextScheduled = true;
    await Future<void>.delayed(const Duration(milliseconds: 800));
    if (!mounted) {
      _autoNextScheduled = false;
      return;
    }
    if (_eof && _fileLoaded) {
      await _playIndex(_index + 1);
    }
    _autoNextScheduled = false;
  }

  /// Called when mpv reports the current entry could not be opened. Advances
  /// to the next entry that has not failed yet, or shows an error when every
  /// entry in the playlist has failed.
  void _onLoadFailed() {
    _failedIndices.add(_index);
    final total = _playlist.length;
    var next = -1;
    for (var j = _index + 1; j < total; j++) {
      if (!_failedIndices.contains(j)) {
        next = j;
        break;
      }
    }
    if (next < 0) {
      setState(() => _error = '无法播放：$_currentTitle');
      _syncPlaybackActive();
      return;
    }
    final from = _index;
    final target = next;
    _skipFailedTimer?.cancel();
    _skipFailedTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted && _index == from && !_fileLoaded) _playIndex(target);
    });
    _showOsd('无法播放：$_currentTitle');
  }

  Future<void> _playIndex(int i) async {
    if (i < 0 || i >= _playlist.length) return;
    if (i == _index && _fileLoaded) return;
    _saveState();
    _hideTimer?.cancel();
    _osdTimer?.cancel();
    _skipFailedTimer?.cancel();
    _subSyncTimer?.cancel();
    _historyThumbTimer?.cancel();
    _lastSubSourceKey = null;
    final statsWasOn = _statsPage != 0;
    setState(() {
      _index = i;
      _fileLoaded = false;
      _error = null;
      _eof = false;
      _position = 0;
      _duration = 0;
      _tracks = const [];
      _dragSeeking = false;
      _osd = null;
      _externalSubPath = null;
      _subDelay = 0;
      _audioDelay = 0;
      _mirrored = false;
      _orientationKnown = _current.width > 0 && _current.height > 0;
      _videoPortrait = _orientationKnown && _current.height > _current.width;
      _landscapeReversed = false;
      _videoDw = 0;
      _videoDh = 0;
      _controlsVisible = true;
      _statsPage = 0;
    });
    _syncPlaybackActive();
    _applyOrientationIfNeeded();
    try {
      if (statsWasOn) {
        await MakuMpv.instance.command(['script-binding', 'stats/display-stats-toggle']);
      }
      await MakuMpv.instance.setSubtitleSource();
      await MakuMpv.instance.setSubtitleDelay(0);
      await MakuMpv.instance.setProperty('sub-delay', '0.00');
      await MakuMpv.instance.setProperty('audio-delay', '0.00');
      await MakuMpv.instance.setProperty('options/hwdec', _effectiveHwdec);
      await _applyShaderChain();
      await MakuMpv.instance.load(_currentPath,
          userAgent: _current.userAgent, referrer: _current.referrer);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
      _syncPlaybackActive();
      return;
    }
    if (mounted) _showOsd('${_index + 1}/${_playlist.length}  $_currentTitle');
  }

  // ---- playback history ----

  int? _selectedTrackId(String type) {
    for (final t in _tracks) {
      if (t.type == type && t.selected) return t.id;
    }
    return null;
  }

  bool get _isNetworkPath => _currentPath.contains('://');

  /// Network origin of [v]: '' for local files, otherwise direct / iptv /
  /// webdav / ftp / smb. Legacy callers without metadata fall back to direct
  /// for URL-like paths.
  String _networkKindOf(VideoItem v) {
    if (v.sourceType.isNotEmpty) return v.sourceType;
    return v.path.contains('://') ? 'direct' : '';
  }

  String? _networkHistoryKeyOf(VideoItem v) {
    final kind = _networkKindOf(v);
    if (kind.isEmpty) return null;
    switch (kind) {
      case 'webdav':
      case 'ftp':
      case 'smb':
        if (v.sourceId.isEmpty || v.sourcePath.isEmpty) return null;
        return '$kind:${v.sourceId}:${v.sourcePath}';
      case 'iptv':
        return 'iptv:${v.sourceId}:${v.path}';
      default:
        return '$kind:${v.path}';
    }
  }

  bool get _isNetworkItem => _networkKindOf(_current).isNotEmpty;

  /// Captures one small frame into a persistent JPEG the first time a network
  /// video plays, so its unified history card shows a real thumbnail.
  Future<void> _captureNetworkThumbnail() async {
    if (!mounted || !_fileLoaded) return;
    final key = _networkHistoryKeyOf(_current);
    if (key == null) return;
    final existing = MakuStore.instance.networkHistory[key]?.thumbnailPath ?? '';
    if (existing.isNotEmpty && File(existing).existsSync()) return;
    _saveState();
    try {
      final path = await MakuMpv.instance.saveHistoryThumbnail(key);
      if (path == null || path.isEmpty) return;
      if (!mounted || _networkHistoryKeyOf(_current) != key) return;
      await MakuStore.instance.setNetworkHistoryThumbnail(key, path);
    } catch (_) {}
  }

  void _saveState() {
    if (!_fileLoaded) return;
    final isNet = _isNetworkItem;
    // Local files need a known duration (as before); live network streams
    // may report no duration yet are still recorded as recently played.
    if (!isNet && _duration <= 0) return;
    Track? selectedSub;
    for (final t in _tracks) {
      if (t.type == 'sub' && t.selected) {
        selectedSub = t;
        break;
      }
    }
    final ext = (selectedSub != null && selectedSub.external) ? _externalSubPath : null;
    final entry = HistoryEntry(
      position: _duration > 0 ? _position : 0,
      volume: _volume,
      speed: _speed,
      brightness: _brightness,
      subtitleTrackId: selectedSub?.id,
      audioTrackId: _selectedTrackId('audio'),
      externalSubPath: ext,
      subDelay: _subDelay,
      audioDelay: _audioDelay,
    );
    if (isNet) {
      final key = _networkHistoryKeyOf(_current);
      if (key == null) return;
      final kind = _networkKindOf(_current);
      entry
        ..title = _currentTitle
        ..kind = kind
        ..sourceId = _current.sourceId
        ..relPath = _current.sourcePath
        ..url = (kind == 'direct' || kind == 'iptv') ? _currentPath : ''
        ..userAgent = _current.userAgent
        ..referrer = _current.referrer
        ..duration = _duration > 0 ? _duration : 0;
      MakuStore.instance.saveNetworkHistory(key, entry);
    } else {
      MakuStore.instance.saveHistory(_currentPath, entry);
    }
  }

  Future<void> _restoreState() async {
    final isNet = _isNetworkItem;
    final path = _currentPath;
    final key = isNet ? _networkHistoryKeyOf(_current) : null;
    final entry = isNet
        ? (key == null ? null : MakuStore.instance.networkHistory[key])
        : MakuStore.instance.history[path];
    if (entry == null) return;
    final s = MakuStore.instance.settings;
    await Future<void>.delayed(const Duration(milliseconds: 400));
    if (!mounted || _currentPath != path) return;
    if (s.restorePosition &&
        entry.position > 1 &&
        (isNet
            ? (_duration > 0 && entry.position < _duration - 5)
            : (_duration <= 0 || entry.position < _duration - 5))) {
      _position = entry.position;
      await MakuMpv.instance.seek(entry.position);
      _showOsd('恢复进度 ${formatDuration(Duration(milliseconds: (entry.position * 1000).round()))}');
    }
    if (s.restoreVolume && entry.volume != null) {
      final state = await MakuMpv.instance
          .setVolumePercent(entry.volume!.clamp(0.0, 100.0));
      if (mounted) _volume = _volumePercent(state);
    }
    if (s.restoreSpeed && entry.speed != null && entry.speed! > 0) {
      await MakuMpv.instance.setProperty('speed', entry.speed!.toStringAsFixed(2));
    }
    if (s.restoreBrightness && entry.brightness != null) {
      final b = entry.brightness!;
      // Legacy history stored a 0..1 window-brightness fraction.
      _brightness = (b > 0 && b < 1.0 ? b * 100.0 : b).clamp(0.0, 100.0);
      await MakuMpv.instance.setBrightness(_brightness.roundToDouble());
    }
    if (entry.externalSubPath != null && entry.externalSubPath!.isNotEmpty) {
      _externalSubPath = entry.externalSubPath;
      try {
        await MakuMpv.instance.command(['sub-add', entry.externalSubPath!, 'select']);
        await Future<void>.delayed(const Duration(milliseconds: 300));
      } catch (_) {}
    }
    if (entry.subDelay != null && entry.subDelay != 0) {
      _subDelay = entry.subDelay!;
      await MakuMpv.instance.setProperty('sub-delay', _subDelay.toStringAsFixed(2));
      await MakuMpv.instance.setSubtitleDelay(_subDelay);
    }
    if (entry.audioDelay != null && entry.audioDelay != 0) {
      _audioDelay = entry.audioDelay!;
      await MakuMpv.instance.setProperty('audio-delay', _audioDelay.toStringAsFixed(2));
    }
    final tracks = await MakuMpv.instance.getTracks();
    if (!mounted || _currentPath != path) return;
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
    if (_inPip) return;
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
    if (_inPip || !_p.longPressEnabled) return;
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
    if (_inPip || !_p.horizontalDragEnabled || _duration <= 0) return;
    _dragSeeking = true;
    _seekStartPos = _position;
    _seekDeltaX = 0;
    _dragValue = _position;
  }

  /// Horizontal swipe seek speed, matching Reex: 0.3 s of video per logical
  /// pixel (= dp) of swipe, independent of the video duration.
  /// Measured on K80 (adb swipe): 600px ≈ 42s, 300px ≈ 21s, 100px ≈ 5s in Reex.
  static const double _kSeekSecondsPerDp = 0.3;

  void _onHorizontalDragUpdate(DragUpdateDetails d) {
    if (!_dragSeeking) return;
    _seekDeltaX += d.primaryDelta ?? 0;
    final target = (_seekStartPos + _seekDeltaX * _kSeekSecondsPerDp)
        .clamp(0.0, _duration);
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

  double _volumePercent(Map<String, int> s) {
    final max = s['max'] ?? 0;
    final min = s['min'] ?? 0;
    final index = s['index'] ?? 0;
    final span = max - min;
    if (span <= 0) return 0;
    return ((index - min) * 100.0 / span).clamp(0.0, 100.0);
  }

  Future<void> _refreshVolume() async {
    try {
      final state = await MakuMpv.instance.getVolume();
      if (mounted) setState(() => _volume = _volumePercent(state));
    } catch (_) {}
  }

  Future<void> _setPlayerBrightness(double percent) async {
    try {
      final r = await MakuMpv.instance.setBrightness(percent.roundToDouble());
      if (!mounted) return;
      _showOsd('亮度 ${r.percent.round()}%');
    } catch (_) {
      if (mounted) _showOsd('亮度 ${percent.round()}%');
    }
  }

  Future<void> _adjustSystemVolume(double delta) async {
    try {
      final state = await MakuMpv.instance.adjustVolume(delta);
      if (!mounted) return;
      setState(() => _volume = _volumePercent(state));
      _showOsd('音量 ${_volume.round()}%');
    } catch (_) {}
  }

  void _onVerticalDragStart(DragStartDetails d) {
    final width = MediaQuery.sizeOf(context).width;
    _verticalLeft = d.localPosition.dx < width / 2;
    if (!_verticalLeft && _p.verticalRightEnabled) {
      MakuMpv.instance.beginVolumeAdjust().catchError((_) {});
    }
  }

  void _onVerticalDragUpdate(DragUpdateDetails d) {
    if (_inPip) return;
    final height = MediaQuery.sizeOf(context).height;
    final delta = -(d.primaryDelta ?? 0) / height;
    if (_verticalLeft) {
      if (!_p.verticalLeftEnabled) return;
      _brightness = (_brightness + delta * 100).clamp(0.0, 100.0);
      _setPlayerBrightness(_brightness);
    } else {
      if (!_p.verticalRightEnabled) return;
      _adjustSystemVolume(delta);
    }
  }

  // ---- track, subtitle, speed & playlist sheets ----

  Future<void> _setTrack(String prop, String value) async {
    final type = prop == 'sid' ? 'sub' : (prop == 'aid' ? 'audio' : null);
    if (type != null) {
      final selectedId = int.tryParse(value);
      // Reflect the new radio selection immediately in the open More panel;
      // mpv's refreshed track list confirms it a moment later.
      setState(() {
        _tracks = [
          for (final t in _tracks)
            if (t.type == type)
              Track(
                id: t.id,
                type: t.type,
                title: t.title,
                lang: t.lang,
                codec: t.codec,
                selected: value != 'no' && t.id == selectedId,
                external: t.external,
                externalFilename: t.externalFilename,
                defaultTrack: t.defaultTrack,
                forced: t.forced,
              )
            else
              t,
        ];
      });
    }
    await MakuMpv.instance.setProperty(prop, value);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await _refreshTracks();
    _saveState();
  }

  Future<void> _addSubtitleFile() async {
    // Pause the video before opening the external subtitle picker, so it
    // doesn't keep playing in the background while choosing a file. Picking a
    // built-in track in the list above never pauses playback. After returning
    // (selected or cancelled) playback resumes if it was running before.
    final wasPlaying = !_paused;
    String? cover;
    try {
      cover = await MakuMpv.instance.captureCover();
    } catch (_) {}
    if (mounted && cover != null) setState(() => _coverPath = cover);
    try {
      if (!_paused) {
        await MakuMpv.instance.setPause(true);
      }
      final path = await MakuMpv.instance.pickSubtitle();
      if (path != null && path.isNotEmpty) {
        _externalSubPath = path;
        await MakuMpv.instance.command(['sub-add', path, 'select']);
        await Future<void>.delayed(const Duration(milliseconds: 400));
        await _refreshTracks();
        _saveState();
        if (mounted) _showOsd('已加载字幕 ${path.split('/').last}');
      }
      if (wasPlaying && _paused) {
        await MakuMpv.instance.setPause(false);
      }
    } catch (e) {
      if (wasPlaying && _paused) {
        try {
          await MakuMpv.instance.setPause(false);
        } catch (_) {}
      }
      if (mounted) _showOsd('加载字幕失败：$e');
    } finally {
      if (cover != null) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        if (mounted && _coverPath == cover) setState(() => _coverPath = null);
      }
    }
  }

  /// Keeps native's "playing on the player page" flag in sync so leaving
  /// the app pauses playback (but never while already in PiP).
  void _syncPlaybackActive() {
    final active = _fileLoaded && !_paused && _error == null && !_inPip;
    unawaited(
      MakuMpv.instance.setPlaybackActive(active).catchError((_) {}),
    );
  }

  Future<void> _enterPip() async {
    final w = _videoDw > 0 ? _videoDw : (_current.width > 0 ? _current.width : 16);
    final h = _videoDh > 0 ? _videoDh : (_current.height > 0 ? _current.height : 9);
    try {
      final ok = await MakuMpv.instance.enterPip(width: w, height: h);
      if (!ok && mounted) _showOsd('无法进入画中画');
    } catch (e) {
      if (mounted) _showOsd('无法进入画中画：$e');
    }
  }

  Future<void> _takeScreenshot() async {
    try {
      final saved = await MakuMpv.instance.takeScreenshot();
      if (saved == null || !mounted) return;
      final preview = saved.previewPath;
      if (preview.isEmpty) return;
      // Decode the preview first so the card never appears blank.
      try {
        await precacheImage(FileImage(File(preview)), context);
      } catch (_) {}
      if (!mounted) return;
      _showScreenshotPopup(preview);
    } catch (e) {
      if (mounted) _showOsd('截图失败：$e');
    }
  }

  /// Shows the captured thumbnail card for a moment (like Reex): slide in
  /// from the left edge, hold ~1s, slide out.
  void _showScreenshotPopup(String previewPath) {
    _shotTimer?.cancel();
    final seq = ++_shotSeq;
    setState(() => _shotPreview = previewPath);
    _shotAnim.forward(from: 0);
    _shotTimer = Timer(const Duration(milliseconds: 1000), () {
      if (!mounted || seq != _shotSeq) return;
      _shotAnim.reverse().whenComplete(() {
        if (mounted && seq == _shotSeq && _shotAnim.status == AnimationStatus.dismissed) {
          setState(() => _shotPreview = null);
        }
      });
    });
  }

  /// Rounded screenshot card with the theme-coloured ring, like Reex.
  Widget _screenshotCard(String previewPath) {
    final primary = Theme.of(context).colorScheme.primary;
    const imgW = 104.0;
    const imgH = imgW * 9 / 16;
    return Container(
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: primary, width: 2.5),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Image.file(
          File(previewPath),
          width: imgW,
          height: imgH,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
        ),
      ),
    );
  }

  // ---- video transform (screen rotation & mirror) ----

  /// Pushes the mirror hook shader through the unified shader chain
  /// (`glsl-shaders`), preserving the Anime4K chain when super-resolution is
  /// also enabled.
  Future<void> _applyMirror() async {
    await _applyShaderChain();
  }

  /// Asks mpv for the decoded size + rotation metadata of the current file.
  /// Portrait videos (display height > width) hide the rotate button.
  ///
  /// `video-params` can stay unavailable for a moment after `fileLoaded`
  /// (hwdec / slow decoders), so keep polling for a few seconds.
  Future<void> _refreshVideoInfo() async {
    final path = _currentPath;
    for (var attempt = 0; attempt < 10; attempt++) {
      try {
        final info = await MakuMpv.instance.getVideoInfo();
        if (!mounted || _currentPath != path) return;
        if (info != null && info.width > 0 && info.height > 0) {
          final meta = ((info.rotate % 360) + 360) % 360;
          final swap = ((meta + 45) ~/ 90).isOdd; // 90° / 270° swaps width & height
          final dw = swap ? info.height : info.width;
          final dh = swap ? info.width : info.height;
          setState(() {
            _videoDw = dw;
            _videoDh = dh;
            _orientationKnown = true;
            _videoPortrait = dh > dw;
          });
          _updateVideoDomain();
          _applyOrientationIfNeeded();
          return;
        }
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
  }

  /// Toggles the display between landscape and reverse landscape (180°) by
  /// asking Android to rotate the real display, like Reex's rotate button.
  void _rotateScreen() {
    if (_videoPortrait) return;
    setState(() => _landscapeReversed = !_landscapeReversed);
    _applyOrientation(false, reversed: _landscapeReversed);
    _showOsd(_landscapeReversed ? '旋转 180°' : '恢复方向');
    _scheduleHide();
  }

  Future<void> _toggleMirror() async {
    setState(() => _mirrored = !_mirrored);
    await _applyMirror();
    _showOsd(_mirrored ? '镜像：开' : '镜像：关');
  }

  static const List<double> _kSpeedPresets = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0];

  static const Map<String, String> _kScaleLabels = {
    'fit': '适应屏幕',
    'fill': '铺满屏幕（裁剪）',
    'stretch': '拉伸',
    'unscaled': '禁止缩放（原始像素）',
    '16:9': '16:9',
    '4:3': '4:3',
    '1:1': '1:1',
  };

  /// Applies the audio decoding choice: mpv uses FFmpeg software decoding by
  /// default; SPDIF mode enables compressed passthrough for AC3/EAC3/DTS/TrueHD
  /// (other codecs still decode normally). 'ffmpeg' explicitly disables
  /// passthrough.
  Future<void> _applyAudioDecode() async {
    final spdif = _p.audioDecode == 'spdif' ? 'ac3,eac3,dts,dts-hd,truehd' : '';
    try {
      await MakuMpv.instance.setProperty('options/audio-spdif', spdif);
    } catch (_) {}
  }

  /// The Anime4K GLSL shader chain reads frames from memory, so while
  /// super-resolution is on use MediaCodec copy mode (unless the user picked
  /// FFmpeg software decoding). The saved hwdec preference is not modified.
  String get _effectiveHwdec =>
      _p.superResolution && _p.hwdec != 'no' ? 'mediacodec-copy' : _p.hwdec;

  /// Builds the unified mpv `glsl-shaders` chain: built-in Anime4K shaders
  /// (when super-resolution is on) followed by the mirror hook shader (when
  /// mirrored). Every toggle goes through this single entry point.
  Future<void> _applyShaderChain() async {
    final shaders = <String>[];
    if (_p.superResolution) {
      try {
        shaders.addAll(await MakuMpv.instance.anime4kShaderPaths());
      } catch (_) {}
    }
    if (_mirrored) {
      try {
        final mirror = await MakuMpv.instance.mirrorShaderPath();
        if (mirror.isNotEmpty) shaders.add(mirror);
      } catch (_) {}
    }
    try {
      await MakuMpv.instance.setProperty('options/glsl-shaders', shaders.join(':'));
    } catch (_) {}
  }

  /// Pushes the video sizing mode to mpv: fit (default), fill/crop via
  /// panscan, stretch via keepaspect=no, unscaled 1:1 pixels via
  /// video-unscaled, or a forced aspect ratio.
  Future<void> _applyVideoScale() async {
    final m = _p.scaleMode;
    final forced = m == '16:9' || m == '4:3' || m == '1:1';
    await MakuMpv.instance.setProperty('options/keepaspect', m == 'stretch' ? 'no' : 'yes');
    await MakuMpv.instance.setProperty('options/panscan', m == 'fill' ? '1.0' : '0.0');
    await MakuMpv.instance
        .setProperty('options/video-unscaled', m == 'unscaled' ? 'yes' : 'no');
    await MakuMpv.instance
        .setProperty('options/video-aspect-override', forced ? m : 'no');
  }

  Future<void> _setScaleMode(String picked) async {
    setState(() => _p.scaleMode = picked);
    await MakuStore.instance.saveSettings();
    await _applyVideoScale();
  }

  void _setSpeed(double value) {
    setState(() => _speed = value);
    unawaited(MakuMpv.instance.setProperty('speed', '$value'));
  }

  void _applyDelay(bool subtitle, double value) {
    final nv = double.parse(value.clamp(-60.0, 60.0).toStringAsFixed(1));
    final applied = nv == 0 ? 0.0 : nv;
    setState(() {
      if (subtitle) {
        _subDelay = applied;
      } else {
        _audioDelay = applied;
      }
    });
    if (subtitle) {
      unawaited(MakuMpv.instance.setProperty('sub-delay', applied.toStringAsFixed(2)));
      unawaited(MakuMpv.instance.setSubtitleDelay(applied));
    } else {
      unawaited(MakuMpv.instance.setProperty('audio-delay', applied.toStringAsFixed(2)));
    }
    _saveState();
  }

  Widget _barButton(IconData icon, String tooltip, VoidCallback? onPressed,
      {bool active = false,
      double width = 38,
      double height = 34,
      double iconSize = 21}) {
    final color = onPressed == null
        ? Colors.white38
        : (active ? Theme.of(context).colorScheme.primary : Colors.white);
    return IconButton(
      icon: Icon(icon, color: color, size: iconSize),
      tooltip: tooltip,
      padding: EdgeInsets.zero,
      constraints: BoxConstraints.tightFor(width: width, height: height),
      style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
      onPressed: onPressed,
    );
  }

  Widget _topIconButton(IconData icon, String tooltip, VoidCallback onPressed) {
    return IconButton(
      tooltip: tooltip,
      icon: Icon(icon, color: Colors.white, size: 21),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 36, height: 36),
      style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
      onPressed: onPressed,
    );
  }

  void _togglePlayPause() {
    if (_eof) {
      MakuMpv.instance.seek(0);
      MakuMpv.instance.setPause(false);
    } else {
      MakuMpv.instance.setPause(!_paused);
    }
    _scheduleHide();
  }

  /// Top bar: back + title + index on the left, playlist / screenshot / more
  /// on the right (2.0 compact layout).
  Widget _buildTopBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 6, 4),
      child: Row(
        children: [
          _topIconButton(Icons.arrow_back, '返回', _leavePlayer),
          const SizedBox(width: 2),
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    _currentTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      shadows: [Shadow(color: Colors.black54, blurRadius: 4)],
                    ),
                  ),
                ),
                if (_playlist.length > 1) ...[
                  const SizedBox(width: 8),
                  Text(
                    '${_index + 1} / ${_playlist.length}',
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 13,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ],
            ),
          ),
          _topIconButton(Icons.playlist_play, '播放列表', () => _togglePanel('playlist')),
          _topIconButton(Icons.photo_camera_outlined, '截图', _takeScreenshot),
          _topIconButton(Icons.more_vert, '更多', () => _togglePanel('more')),
        ],
      ),
    );
  }

  /// Seek row + compact dock: transport on the left, FPS chip + frame step +
  /// rotate on the right (2.0 layout).
  Widget _buildBottomArea(double shownPos, double max) {
    const tab = [FontFeature.tabularFigures()];
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 7),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: 42,
                child: Text(
                  formatDuration(Duration(milliseconds: (shownPos * 1000).round())),
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.86),
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    fontFeatures: tab,
                    shadows: const [Shadow(color: Colors.black54, blurRadius: 3)],
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: SizedBox(
                  height: 26,
                  child: SliderTheme(
                    data: Theme.of(context).sliderTheme.copyWith(
                      trackHeight: 4,
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
                      overlayShape: const RoundSliderOverlayShape(overlayRadius: 13),
                    ),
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
                ),
              ),
              const SizedBox(width: 4),
              SizedBox(
                width: 42,
                child: Text(
                  formatDuration(Duration(milliseconds: (_duration * 1000).round())),
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.64),
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    fontFeatures: tab,
                    shadows: const [Shadow(color: Colors.black54, blurRadius: 3)],
                  ),
                ),
              ),
            ],
          ),
          _bottomControls(),
        ],
      ),
    );
  }

  Widget _bottomControls() {
    return LayoutBuilder(builder: (context, constraints) {
      final compact = constraints.maxWidth < 600;
      final showRotate = !_videoPortrait;
      final btnW = compact ? 34.0 : 38.0;
      final btnH = compact ? 32.0 : 34.0;
      final iconSize = compact ? 20.0 : 22.0;
      Widget bar(IconData icon, String tip, VoidCallback? onTap) =>
          _barButton(icon, tip, onTap, width: btnW, height: btnH, iconSize: iconSize);
      return Row(
        children: [
          bar(Icons.skip_previous, '上一个',
              _index > 0 ? () => _playIndex(_index - 1) : null),
          bar(
            _eof ? Icons.replay : (_paused ? Icons.play_arrow : Icons.pause),
            _eof ? '重播' : (_paused ? '播放' : '暂停'),
            _togglePlayPause,
          ),
          bar(Icons.skip_next, '下一个',
              _index + 1 < _playlist.length ? () => _playIndex(_index + 1) : null),
          const Spacer(),
          if (_p.showStatsBadge && !_inPip) ...[
            _buildFpsChip(compact: compact),
            SizedBox(width: compact ? 2 : 4),
            Container(
              width: 1,
              height: compact ? 12 : 14,
              margin: EdgeInsets.symmetric(horizontal: compact ? 1 : 3),
              color: Colors.white.withValues(alpha: 0.14),
            ),
            SizedBox(width: compact ? 1 : 3),
          ],
          _frameStepButton(Icons.chevron_left, '上一帧', 'frame-back-step',
              compact: compact),
          _frameStepButton(Icons.chevron_right, '下一帧', 'frame-step',
              compact: compact),
          if (showRotate) ...[
            SizedBox(width: compact ? 2 : 3),
            _barButton(
              Icons.screen_rotation,
              '旋转 180°',
              _rotateScreen,
              width: compact ? 30 : 34,
              height: compact ? 30 : 32,
              iconSize: compact ? 19 : 20,
            ),
          ],
        ],
      );
    });
  }

  Widget _frameStepButton(
    IconData icon,
    String tooltip,
    String command, {
    bool compact = false,
  }) {
    return IconButton(
      tooltip: tooltip,
      icon: Icon(
        icon,
        color: Colors.white.withValues(alpha: 0.88),
        size: compact ? 17 : 18,
      ),
      padding: EdgeInsets.zero,
      constraints: BoxConstraints.tightFor(
        width: compact ? 28 : 32,
        height: compact ? 28 : 32,
      ),
      style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
      onPressed: () => MakuMpv.instance.command([command]),
    );
  }

  /// Live FPS / source FPS / latency readout inside the bottom bar (replaces
  /// the old top-right badge in 2.0). Light inline text matching the bare
  /// transport buttons; hidden in PiP and when the setting is off.
  Widget _buildFpsChip({required bool compact}) {
    final s = _stats;
    final fs = compact ? 10.5 : 11.5;
    const tab = [FontFeature.tabularFigures()];
    final shadows = <Shadow>[
      Shadow(
        color: Colors.black.withValues(alpha: 0.65),
        blurRadius: 3,
        offset: const Offset(0, 1),
      ),
    ];
    final Widget child;
    if (!s.active) {
      child = Text(
        s.direct ? (compact ? '直通模式' : '实时帧率：直通模式不可用') : '实时帧率 --',
        style: TextStyle(
          fontSize: fs,
          color: Colors.white.withValues(alpha: 0.7),
          fontFeatures: tab,
          shadows: shadows,
        ),
      );
    } else {
      final out = s.outputFps.toStringAsFixed(1);
      final src = s.sourceFps.toStringAsFixed(1);
      final lat = s.latencyMs > 0 ? '延时 ${s.latencyMs.round()} ms' : '延时 --';
      child = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: const Color(0xFF7CE38B),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFF7CE38B).withValues(alpha: 0.55),
                  blurRadius: 3,
                ),
              ],
            ),
          ),
          const SizedBox(width: 5),
          Text(
            '实时 $out FPS',
            style: TextStyle(
              fontSize: fs,
              fontWeight: FontWeight.w600,
              color: const Color(0xFFA9EFB3),
              fontFeatures: tab,
              shadows: shadows,
            ),
          ),
          Text(
            ' · ',
            style: TextStyle(
              fontSize: fs,
              color: Colors.white.withValues(alpha: 0.22),
              fontFeatures: tab,
              shadows: shadows,
            ),
          ),
          // Compact (narrow / portrait) keeps live FPS + latency; the source
          // FPS is dropped to keep the dock readable on narrow screens.
          if (!compact) ...[
            Text(
              '源 $src',
              style: TextStyle(
                fontSize: fs,
                color: Colors.white.withValues(alpha: 0.52),
                fontFeatures: tab,
                shadows: shadows,
              ),
            ),
            Text(
              ' · ',
              style: TextStyle(
                fontSize: fs,
                color: Colors.white.withValues(alpha: 0.22),
                fontFeatures: tab,
                shadows: shadows,
              ),
            ),
          ],
          Text(
            lat,
            style: TextStyle(
              fontSize: fs,
              color: Colors.white.withValues(alpha: 0.52),
              fontFeatures: tab,
              shadows: shadows,
            ),
          ),
        ],
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: SizedBox(
        height: compact ? 24 : 28,
        child: Center(widthFactor: 1, child: child),
      ),
    );
  }

  Widget _topScrim() => IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: const [0.0, 0.52, 0.82, 1.0],
              colors: [
                const Color(0xFF080A11).withValues(alpha: 0.84),
                const Color(0xFF080A11).withValues(alpha: 0.52),
                const Color(0xFF080A11).withValues(alpha: 0.14),
                const Color(0xFF080A11).withValues(alpha: 0.0),
              ],
            ),
          ),
        ),
      );

  Widget _bottomScrim() => IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.topCenter,
              stops: const [0.0, 0.42, 0.76, 1.0],
              colors: [
                const Color(0xFF06080E).withValues(alpha: 0.90),
                const Color(0xFF080A11).withValues(alpha: 0.62),
                const Color(0xFF080A11).withValues(alpha: 0.24),
                const Color(0xFF080A11).withValues(alpha: 0.0),
              ],
            ),
          ),
        ),
      );

  /// Toggles mpv's built-in stats overlay (stats.lua):
  /// page 1 general, page 2 frame timing, page 3 cache info.
  Future<void> _toggleStats(int page) async {
    final prev = _statsPage;
    final next = prev == page ? 0 : page;
    try {
      if (prev == page) {
        await MakuMpv.instance.command(['script-binding', 'stats/display-stats-toggle']);
      } else {
        if (prev != 0) {
          // Switch pages by hiding the current overlay first; mpv's
          // display-page-N-toggle would otherwise turn the display off.
          await MakuMpv.instance.command(['script-binding', 'stats/display-stats-toggle']);
        }
        await MakuMpv.instance.command(['script-binding', 'stats/display-page-$page-toggle']);
      }
    } catch (_) {}
    if (mounted) setState(() => _statsPage = next);
  }

  // ---- in-player side panels (更多 / 播放列表) ----

  void _togglePanel(String panel) {
    _hideTimer?.cancel();
    setState(() {
      if (_openPanel == panel) {
        _openPanel = null;
        if (panel == 'more') _expandedMoreRows.clear();
      } else {
        _openPanel = panel;
        _controlsVisible = true;
        if (panel == 'more') _expandedMoreRows.clear();
      }
    });
    if (_openPanel == null) _scheduleHide();
  }

  void _closePanel() {
    if (_openPanel == null) return;
    setState(() {
      _openPanel = null;
      _expandedMoreRows.clear();
    });
    _scheduleHide();
  }

  void _panelAction(VoidCallback action) {
    _closePanel();
    action();
  }

  void _toggleMoreRow(String key) {
    setState(() {
      if (!_expandedMoreRows.remove(key)) _expandedMoreRows.add(key);
    });
  }

  double _panelWidth() {
    final s = MediaQuery.sizeOf(context);
    if (s.width > s.height) return math.min(390.0, s.width * 0.38);
    return math.min(360.0, s.width * 0.86);
  }

  Widget _panelShell({Key? key, required bool open, required Widget child}) {
    final alpha = _p.panelOpacity.clamp(0.30, 1.0).toDouble();
    final width = _panelWidth();
    return Positioned(
      key: key,
      top: 0,
      bottom: 0,
      right: 0,
      child: IgnorePointer(
        ignoring: !open,
        child: AnimatedSlide(
          offset: open ? Offset.zero : const Offset(1.08, 0),
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
          child: SizedBox(
            width: width,
            child: Listener(
              behavior: HitTestBehavior.opaque,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color.fromRGBO(30, 31, 40, alpha),
                      Color.fromRGBO(18, 19, 26, alpha),
                    ],
                  ),
                  border: Border(
                    left: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.42),
                      blurRadius: 30,
                      offset: const Offset(-12, 0),
                    ),
                  ],
                ),
                child: Material(
                  color: Colors.transparent,
                  child: child,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _panelScaffold({
    required String title,
    String? count,
    required Widget body,
  }) {
    return SafeArea(
      left: false,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 10, 6),
            child: Row(
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: Color(0xFFF4F4F8),
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (count != null) ...[
                  const SizedBox(width: 10),
                  Text(
                    count,
                    style: const TextStyle(
                      color: Color(0xA3F4F4F8),
                      fontSize: 12,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
                const Spacer(),
                _panelIconButton(Icons.close, '关闭', _closePanel),
              ],
            ),
          ),
          Expanded(child: body),
        ],
      ),
    );
  }

  Widget _panelIconButton(IconData icon, String tooltip, VoidCallback onPressed) {
    return IconButton(
      tooltip: tooltip,
      icon: Icon(icon, color: const Color(0xFFF4F4F8), size: 21),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 36, height: 36),
      style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
      onPressed: onPressed,
    );
  }

  Widget _panelSectionLabel(String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 4),
      child: Text(
        text,
        style: const TextStyle(
          color: Color(0xFFBCC3FA),
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.5,
        ),
      ),
    );
  }

  Widget _panelDivider() => Container(
        height: 1,
        margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
        color: Colors.white.withValues(alpha: 0.06),
      );

  Widget _panelRow({
    required IconData icon,
    required String title,
    String? trailing,
    Widget? trailingWidget,
    VoidCallback? onTap,
    bool? expanded,
    bool active = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(11),
        child: InkWell(
          borderRadius: BorderRadius.circular(11),
          onTap: onTap,
          child: SizedBox(
            height: 42,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                children: [
                  Icon(
                    icon,
                    size: 20,
                    color: active
                        ? const Color(0xFFD7DBFF)
                        : Colors.white.withValues(alpha: 0.76),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Color(0xFFF4F4F8), fontSize: 14),
                    ),
                  ),
                  if (trailing != null)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 140),
                      child: Text(
                        trailing,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: active ? const Color(0xFFD7DBFF) : const Color(0xA3F4F4F8),
                          fontSize: 12.5,
                          fontWeight: active ? FontWeight.w600 : null,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ?trailingWidget,
                  if (expanded != null) ...[
                    const SizedBox(width: 2),
                    AnimatedRotation(
                      turns: expanded ? 0.5 : 0,
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOut,
                      child: Icon(
                        Icons.expand_more,
                        size: 18,
                        color: Colors.white.withValues(alpha: 0.45),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _selectedTrackLabel(String type) {
    for (final t in _tracks) {
      if (t.type == type && t.selected) return t.label;
    }
    return '关闭';
  }

  Widget _panelOpacityRow() {
    final pct = (_p.panelOpacity * 100).clamp(30, 100).round();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      child: SizedBox(
        height: 42,
        child: Row(
          children: [
            Icon(Icons.opacity, size: 20, color: Colors.white.withValues(alpha: 0.76)),
            const SizedBox(width: 12),
            const Text(
              '面板透明度',
              style: TextStyle(color: Color(0xFFF4F4F8), fontSize: 14),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: SliderTheme(
                data: Theme.of(context).sliderTheme.copyWith(
                  trackHeight: 3,
                  activeTrackColor: const Color(0xFFBCC3FA),
                  inactiveTrackColor: Colors.white.withValues(alpha: 0.22),
                  thumbColor: const Color(0xFFBCC3FA),
                  overlayColor: const Color(0xFFBCC3FA).withValues(alpha: 0.16),
                  thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                  overlayShape: const RoundSliderOverlayShape(overlayRadius: 13),
                ),
                child: Slider(
                  min: 30,
                  max: 100,
                  value: pct.toDouble(),
                  onChanged: (v) => setState(() => _p.panelOpacity = v / 100.0),
                  onChangeEnd: (v) => unawaited(MakuStore.instance.saveSettings()),
                ),
              ),
            ),
            SizedBox(
              width: 44,
              child: Text(
                '$pct%',
                textAlign: TextAlign.right,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.clip,
                style: const TextStyle(
                  color: Color(0xFFD7DBFF),
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPlaylistPanel() {
    final count = _playlist.isEmpty ? null : '${_index + 1} / ${_playlist.length}';
    return _panelScaffold(
      title: '播放列表',
      count: count,
      body: ListView.builder(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 14),
        itemCount: _playlist.length,
        itemBuilder: (ctx, i) {
          final active = i == _index;
          final item = _playlist[i];
          final dur = item.durationMs > 0
              ? formatDuration(Duration(milliseconds: item.durationMs))
              : '';
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 1),
            child: Material(
              color: active
                  ? const Color(0xFFBCC3FA).withValues(alpha: 0.15)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(11),
              child: InkWell(
                borderRadius: BorderRadius.circular(11),
                onTap: () {
                  _closePanel();
                  if (i != _index) _playIndex(i);
                },
                child: Container(
                  height: 40,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: active
                      ? const BoxDecoration(
                          borderRadius: BorderRadius.all(Radius.circular(11)),
                          border: Border(
                            left: BorderSide(color: Color(0xFFBCC3FA), width: 2),
                          ),
                        )
                      : null,
                  child: Row(
                    children: [
                      SizedBox(
                        width: 22,
                        child: Text(
                          '${i + 1}',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: active
                                ? const Color(0xFFD7DBFF)
                                : const Color(0xA3F4F4F8),
                            fontSize: 12,
                            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          item.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: active ? Colors.white : const Color(0xD1FFFFFF),
                            fontSize: 13,
                          ),
                        ),
                      ),
                      if (dur.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Text(
                          dur,
                          style: const TextStyle(
                            color: Color(0xA3F4F4F8),
                            fontSize: 11.5,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _panelExpansion({required bool open, required Widget child}) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: open
          ? Padding(
              padding: const EdgeInsets.fromLTRB(18, 2, 18, 8),
              child: Container(
                padding: const EdgeInsets.fromLTRB(10, 9, 10, 10),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.04),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white.withValues(alpha: 0.055)),
                ),
                child: child,
              ),
            )
          : const SizedBox(width: double.infinity, height: 0),
    );
  }

  Widget _panelExpandDivider() => Container(
        height: 1,
        margin: const EdgeInsets.symmetric(vertical: 5),
        color: Colors.white.withValues(alpha: 0.07),
      );

  Widget _panelTrackRow({
    required bool selected,
    required String title,
    String? subtitle,
    IconData? leadingIcon,
    VoidCallback? onTap,
  }) {
    const accent = Color(0xFFBCC3FA);
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 38),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Row(
              children: [
                if (leadingIcon != null)
                  Icon(leadingIcon, size: 18, color: Colors.white.withValues(alpha: 0.76))
                else
                  Container(
                    width: 16,
                    height: 16,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: selected ? accent : Colors.white.withValues(alpha: 0.42),
                        width: 2,
                      ),
                    ),
                    child: selected
                        ? Center(
                            child: Container(
                              width: 8,
                              height: 8,
                              decoration: const BoxDecoration(
                                shape: BoxShape.circle,
                                color: accent,
                              ),
                            ),
                          )
                        : null,
                  ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: selected || leadingIcon != null
                              ? const Color(0xFFF4F4F8)
                              : Colors.white.withValues(alpha: 0.86),
                          fontSize: 13,
                        ),
                      ),
                      if (subtitle != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: selected
                                  ? const Color(0xFFD7DBFF)
                                  : const Color(0xA3F4F4F8),
                              fontSize: 11,
                              height: 1.3,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTrackExpansion({required bool subtitle}) {
    final type = subtitle ? 'sub' : 'audio';
    final prop = subtitle ? 'sid' : 'aid';
    final tracks = _tracks.where((t) => t.type == type).toList();
    final anySelected = tracks.any((t) => t.selected);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (subtitle) ...[
          _panelTrackRow(
            selected: false,
            leadingIcon: Icons.folder_open_outlined,
            title: '打开字幕文件…',
            subtitle: '从存储中选择 .srt / .ass / .ssa / .vtt',
            onTap: () => _panelAction(() { unawaited(_addSubtitleFile()); }),
          ),
          _panelExpandDivider(),
        ],
        _panelTrackRow(
          selected: !anySelected,
          title: '关闭',
          onTap: () => unawaited(_setTrack(prop, 'no')),
        ),
        for (final t in tracks)
          _panelTrackRow(
            selected: t.selected,
            title: t.label,
            subtitle: t.external ? '外挂' : null,
            onTap: () => unawaited(_setTrack(prop, '${t.id}')),
          ),
      ],
    );
  }

  Widget _buildDelayExpansion() {
    Widget button(String label, VoidCallback onTap) {
      return Material(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
            ),
            child: Text(
              label,
              style: const TextStyle(
                color: Color(0xFFF4F4F8),
                fontSize: 11.5,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
      );
    }

    Widget block(String title, double value, bool subtitle) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                title,
                style: TextStyle(color: Colors.white.withValues(alpha: 0.82), fontSize: 13),
              ),
              const Spacer(),
              Text(
                '${value > 0 ? '+' : ''}${value.toStringAsFixed(1)} s',
                style: const TextStyle(
                  color: Color(0xFFD7DBFF),
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 5,
            runSpacing: 5,
            children: [
              button('-1s', () => _applyDelay(subtitle, value - 1)),
              button('-0.1s', () => _applyDelay(subtitle, value - 0.1)),
              button('+0.1s', () => _applyDelay(subtitle, value + 0.1)),
              button('+1s', () => _applyDelay(subtitle, value + 1)),
              button('重置', () => _applyDelay(subtitle, 0)),
            ],
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        block('字幕延迟', _subDelay, true),
        Container(
          height: 1,
          margin: const EdgeInsets.only(top: 9, bottom: 8),
          color: Colors.white.withValues(alpha: 0.06),
        ),
        block('音轨延迟', _audioDelay, false),
      ],
    );
  }

  Widget _pickChip({required String label, required bool active, required VoidCallback onTap}) {
    const accent = Color(0xFFBCC3FA);
    return Material(
      color: active ? accent.withValues(alpha: 0.18) : Colors.white.withValues(alpha: 0.05),
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: onTap,
        child: Container(
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 3),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: active
                  ? accent.withValues(alpha: 0.42)
                  : Colors.white.withValues(alpha: 0.08),
            ),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: active ? const Color(0xFFD7DBFF) : Colors.white.withValues(alpha: 0.82),
              fontSize: 11.5,
              fontWeight: active ? FontWeight.w600 : FontWeight.w400,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSpeedExpansion() {
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 4,
        mainAxisSpacing: 6,
        crossAxisSpacing: 6,
        mainAxisExtent: 30,
      ),
      itemCount: _kSpeedPresets.length,
      itemBuilder: (ctx, i) {
        final s = _kSpeedPresets[i];
        return _pickChip(
          label: '${s}x',
          active: (s - _speed).abs() < 0.001,
          onTap: () => _setSpeed(s),
        );
      },
    );
  }

  Widget _buildScaleExpansion() {
    final entries = _kScaleLabels.entries.toList();
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 6,
        crossAxisSpacing: 6,
        mainAxisExtent: 30,
      ),
      itemCount: entries.length,
      itemBuilder: (ctx, i) {
        final e = entries[i];
        return _pickChip(
          label: e.value,
          active: _p.scaleMode == e.key,
          onTap: () => unawaited(_setScaleMode(e.key)),
        );
      },
    );
  }

  Widget _buildMorePanel() {
    final showRotate = !_videoPortrait;
    final expanded = _expandedMoreRows;
    return _panelScaffold(
      title: '更多',
      body: ListView(
        padding: const EdgeInsets.only(bottom: 10),
        children: [
          _panelSectionLabel('字幕与音轨'),
          _panelRow(
            icon: Icons.subtitles_outlined,
            title: '字幕',
            trailing: _selectedTrackLabel('sub'),
            expanded: expanded.contains('subtitle'),
            onTap: () => _toggleMoreRow('subtitle'),
          ),
          _panelExpansion(
            open: expanded.contains('subtitle'),
            child: _buildTrackExpansion(subtitle: true),
          ),
          _panelRow(
            icon: Icons.audiotrack_outlined,
            title: '音轨',
            trailing: _selectedTrackLabel('audio'),
            expanded: expanded.contains('audio'),
            onTap: () => _toggleMoreRow('audio'),
          ),
          _panelExpansion(
            open: expanded.contains('audio'),
            child: _buildTrackExpansion(subtitle: false),
          ),
          _panelRow(
            icon: Icons.timer_outlined,
            title: '延迟调整',
            trailing:
                '字幕 ${_subDelay.toStringAsFixed(1)}s · 音轨 ${_audioDelay.toStringAsFixed(1)}s',
            expanded: expanded.contains('delay'),
            onTap: () => _toggleMoreRow('delay'),
          ),
          _panelExpansion(
            open: expanded.contains('delay'),
            child: _buildDelayExpansion(),
          ),
          _panelRow(
            icon: Icons.speed,
            title: '播放倍速',
            trailing: '${_speed.toStringAsFixed(2)}x',
            expanded: expanded.contains('speed'),
            onTap: () => _toggleMoreRow('speed'),
          ),
          _panelExpansion(
            open: expanded.contains('speed'),
            child: _buildSpeedExpansion(),
          ),
          _panelDivider(),
          _panelSectionLabel('画面'),
          _panelRow(
            icon: Icons.aspect_ratio,
            title: '画面尺寸',
            trailing: _kScaleLabels[_p.scaleMode] ?? _p.scaleMode,
            expanded: expanded.contains('scale'),
            onTap: () => _toggleMoreRow('scale'),
          ),
          _panelExpansion(
            open: expanded.contains('scale'),
            child: _buildScaleExpansion(),
          ),
          _panelRow(
            icon: Icons.flip,
            title: '镜像反转',
            trailing: _mirrored ? '开' : '关',
            active: _mirrored,
            onTap: () => unawaited(_toggleMirror()),
          ),
          if (showRotate)
            _panelRow(
              icon: Icons.screen_rotation,
              title: '旋转 180°',
              onTap: () => _panelAction(_rotateScreen),
            ),
          _panelDivider(),
          _panelSectionLabel('插帧与超分'),
          _panelRow(
            icon: Icons.auto_awesome_outlined,
            title: '超分辨率（Anime4K）',
            trailing: _p.superResolution ? '开' : '关',
            active: _p.superResolution,
            onTap: () => unawaited(_setSuperResolution(!_p.superResolution)),
          ),
          _panelRow(
            icon: Icons.slow_motion_video,
            title: '插帧 2×',
            trailing: _interpOn ? '开' : '关',
            active: _interpOn,
            onTap: () => unawaited(_setInterpolation(!_interpOn)),
          ),
          _panelRow(
            icon: Icons.crop_free,
            title: '全尺寸插帧画布',
            trailing: _p.interpFullSize ? '开' : '关',
            active: _p.interpFullSize,
            onTap: () => unawaited(_setInterpFullSize(!_p.interpFullSize)),
          ),
          _panelRow(
            icon: Icons.speed,
            title: '显示帧率 / 延时角标',
            trailing: _p.showStatsBadge ? '开' : '关',
            active: _p.showStatsBadge,
            onTap: () => unawaited(_setShowStatsBadge(!_p.showStatsBadge)),
          ),
          _panelDivider(),
          _panelSectionLabel('统计'),
          _panelRow(
            icon: Icons.query_stats,
            title: '常规',
            trailing: _statsPage == 1 ? '显示中' : null,
            onTap: () => _panelAction(() { unawaited(_toggleStats(1)); }),
          ),
          _panelRow(
            icon: Icons.timelapse,
            title: '帧计时',
            trailing: _statsPage == 2 ? '显示中' : null,
            onTap: () => _panelAction(() { unawaited(_toggleStats(2)); }),
          ),
          _panelRow(
            icon: Icons.storage,
            title: '输入缓存',
            trailing: _statsPage == 3 ? '显示中' : null,
            onTap: () => _panelAction(() { unawaited(_toggleStats(3)); }),
          ),
          _panelDivider(),
          _panelSectionLabel('其他'),
          _panelRow(
            icon: Icons.picture_in_picture_alt,
            title: '画中画',
            onTap: () => _panelAction(() { unawaited(_enterPip()); }),
          ),
          _panelOpacityRow(),
        ],
      ),
    );
  }

  /// Displays the video-domain texture (fixed video resolution) inside the
  /// current Flutter window, reproducing the old mpv surface sizing: fit =
  /// contain, fill = cover/crop, stretch = fill, unscaled = 1:1 physical
  /// pixels; forced aspect modes are already letterboxed inside the domain by
  /// mpv.
  Widget _buildVideoView(BuildContext context) {
    final tw = _texW > 0 ? _texW.toDouble() : 16.0;
    final th = _texH > 0 ? _texH.toDouble() : 9.0;
    final tex = Texture(textureId: _textureId!, filterQuality: FilterQuality.low);
    if (_p.scaleMode == 'unscaled') {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      return ColoredBox(
        color: Colors.black,
        child: Center(
          child: SizedBox(width: tw / dpr, height: th / dpr, child: tex),
        ),
      );
    }
    final fit = switch (_p.scaleMode) {
      'fill' => BoxFit.cover,
      'stretch' => BoxFit.fill,
      _ => BoxFit.contain,
    };
    return ColoredBox(
      color: Colors.black,
      child: ClipRect(
        child: FittedBox(
          fit: fit,
          child: SizedBox(width: tw, height: th, child: tex),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final portraitUi = screen.height > screen.width;
    if (!_started && _orientationKnown && portraitUi != _videoPortrait) {
      // Initial entry only: wait for the activity to finish rotating before
      // creating the video surface. After the surface exists, manual screen
      // rotation rebuilds the UI in place without blanking it.
      return _popGuard(
        const Scaffold(backgroundColor: Colors.black, body: SizedBox.expand()),
      );
    }
    if (!_started) {
      _started = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _start();
      });
    }
    final max = _duration > 0 ? _duration : 1.0;
    final shownPos = _dragSeeking ? _dragValue : _position.clamp(0.0, max);
    // Thin read-only progress line in the system PiP window, styled like the
    // watched-progress line under the home thumbnails (theme colour, no track).
    final pipProgress = _duration > 0 ? (_position / _duration).clamp(0.0, 1.0) : 0.0;
    return _popGuard(Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (_textureId != null)
            Positioned.fill(child: _buildVideoView(context))
          else
            const Positioned.fill(child: ColoredBox(color: Colors.black)),
          if (_coverPath != null)
            Positioned.fill(
              child: IgnorePointer(
                child: ColoredBox(
                  color: Colors.black,
                  child: Image.file(
                    File(_coverPath!),
                    fit: BoxFit.contain,
                    gaplessPlayback: true,
                  ),
                ),
              ),
            ),
          if (_inPip)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: IgnorePointer(
                child: SizedBox(
                  height: 3.5,
                  child: FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: pipProgress,
                    child: ColoredBox(color: Theme.of(context).colorScheme.primary),
                  ),
                ),
              ),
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
            Positioned.fill(
              child: IgnorePointer(
                child: LayoutBuilder(
                  builder: (ctx, box) {
                    return Stack(
                      children: [
                        Positioned(
                          left: 0,
                          right: 0,
                          // Centered horizontally, ~1/4 of the screen height from the top.
                          top: box.maxHeight * 0.25,
                          child: FractionalTranslation(
                            translation: const Offset(0, -0.5),
                            child: Center(
                              child: ConstrainedBox(
                                constraints: BoxConstraints(maxWidth: screen.width * 0.6),
                                child: _osdText(_osd!),
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          if (_controlsVisible && _openPanel == null)
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: 84,
              child: _topScrim(),
            ),
          if (_controlsVisible && _openPanel == null)
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: SafeArea(
                bottom: false,
                child: _buildTopBar(),
              ),
            ),
          if (_controlsVisible && _openPanel == null)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 116,
              child: _bottomScrim(),
            ),
          if (_controlsVisible && _openPanel == null)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: SafeArea(
                top: false,
                child: _buildBottomArea(shownPos, max),
              ),
            ),
          if (_shotPreview != null && !_inPip)
            Positioned.fill(
              child: IgnorePointer(
                child: LayoutBuilder(
                  builder: (ctx, box) {
                    const imgW = 104.0;
                    const imgH = imgW * 9 / 16;
                    const cardW = imgW + 15; // image + 2 * (padding 5 + border 2.5)
                    const cardH = imgH + 15;
                    const left = 18.0;
                    // Same spot as Reex: left edge, about a quarter from the top.
                    final top = (box.maxHeight * 0.236 - cardH / 2)
                        .clamp(8.0, (box.maxHeight - cardH - 8).clamp(8.0, double.infinity));
                    return AnimatedBuilder(
                      animation: _shotAnim,
                      builder: (ctx, child) {
                        final t = Curves.easeOutCubic.transform(_shotAnim.value);
                        final x = -cardW - 8 + (left + cardW + 8) * t;
                        return Stack(
                          children: [
                            Positioned(left: x, top: top, child: child!),
                          ],
                        );
                      },
                      child: _screenshotCard(_shotPreview!),
                    );
                  },
                ),
              ),
            ),
          Positioned.fill(
            child: IgnorePointer(
              ignoring: _openPanel == null,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _closePanel,
                child: AnimatedOpacity(
                  opacity: _openPanel == null ? 0 : 1,
                  duration: const Duration(milliseconds: 220),
                  child: ColoredBox(color: Colors.black.withValues(alpha: 0.32)),
                ),
              ),
            ),
          ),
          _panelShell(
            key: const ValueKey('playlistPanel'),
            open: _openPanel == 'playlist',
            child: _buildPlaylistPanel(),
          ),
          _panelShell(
            key: const ValueKey('morePanel'),
            open: _openPanel == 'more',
            child: _buildMorePanel(),
          ),
        ],
      ),
    ));
  }
}
