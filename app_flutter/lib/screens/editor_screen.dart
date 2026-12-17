import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show FontFeature;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';
import '../data/animations_catalog.dart';
import '../data/audio_catalog.dart';
import '../data/text_catalog.dart';
import '../data/transitions_catalog.dart';
import '../models/project_model.dart';
import '../models/workspace_layout.dart';
import '../services/engine_ffi.dart';
import '../services/ffmpeg_service.dart';
import '../services/media_loader.dart';
import '../services/native_media.dart';
import '../services/project_store.dart';
import '../services/sfx_renderer.dart';
import '../widgets/dynamic_webview_overlay.dart';
import '../widgets/preview_cards.dart';

class EditorScreen extends StatefulWidget {
  final VideoProject project;
  final ProjectStore store;
  final DeviceProfileSnap? hardware;

  const EditorScreen({
    super.key,
    required this.project,
    required this.store,
    this.hardware,
  });

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> {
  late VideoProject _proj;
  late List<WorkspaceLayout> _layouts;
  late WorkspaceLayout _activeLayout;

  double _playhead = 0.0;
  bool _playing = false;
  Timer? _playTimer;
  bool _fullscreenPreview = false;

  String? _selectedClipId;
  bool _applyToAdjLayer = false;

  // Real Video Player + Filmstrip Cache
  VideoPlayerController? _vp;
  String? _vpMediaPath;
  double _vpPlaybackSpeed = 1.0;
  final Map<String, VideoPlayerController> _brollControllers = {};
  final Map<String, double> _brollPlaybackSpeeds = {};
  final Map<String, List<String>> _thumbCache = {};
  final Map<String, List<double>> _waveformCache = {};
  final Map<String, String> _waveformErrors = {};
  final SfxRenderer _sfxRenderer = SfxRenderer();
  Timer? _overlaySaveTimer;
  final ScrollController _tlScroll = ScrollController();
  bool _syncingScroll = false;

  // Bottom dock active sheet on Phone
  String _mobileSheet = 'none';
  int _desktopLeftTab = 0;

  // Undo / Redo stacks
  final List<List<Map<String, dynamic>>> _undoStack = [];
  final List<List<Map<String, dynamic>>> _redoStack = [];

  // Filter states for 100+ catalogs
  String _trCategory = 'All';
  AnimationPhase _animPhase = AnimationPhase.inAnim;
  String _animCategory = 'All';
  bool _audioIsSfx = false;
  String _audioCategory = 'All';
  String? _previewingAudioId;
  int _textTab = 0;
  String _fontCategory = 'All';
  String _styleCategory = 'All';
  String _textAnimPhase = 'In';

  // Old-app 2-step Gemini AI Studio state
  String _aiVideoType = 'Explainer / Educational';
  bool _aiBrollSplit = true;
  final TextEditingController _aiScriptCtrl = TextEditingController();
  final TextEditingController _aiJsonCtrl = TextEditingController();
  final TextEditingController _aiCustomNoteCtrl = TextEditingController();

  final List<PluginItem> _plugins = [
    const PluginItem(id: 'lut_1', name: 'Teal & Orange Cinema', kind: PluginKind.cubeLut, path: 'builtin://teal_orange.cube'),
    const PluginItem(id: 'lut_2', name: 'Warm Kodak 2383', kind: PluginKind.cubeLut, path: 'builtin://kodak_2383.cube'),
    const PluginItem(id: 'isf_1', name: 'Chromatic Glow (ISF)', kind: PluginKind.isfShader, path: 'builtin://glow.fs'),
    const PluginItem(id: 'ofx_1', name: 'OpenFX Colorist (Desktop)', kind: PluginKind.ofxDesktop, path: 'desktop://ofx', desktopOnly: true),
    const PluginItem(id: 'vst_1', name: 'VST3 Voice Limiter (Desktop)', kind: PluginKind.vst3Desktop, path: 'desktop://vst3', desktopOnly: true),
  ];

  double _pxPerSec = 36.0;

  bool get _isDesktop =>
      (widget.hardware?.isDesktop ?? false) || MediaQuery.of(context).size.width >= 900;

  @override
  void initState() {
    super.initState();
    _proj = widget.project;
    const presets = [
      'Explainer / Educational',
      'Real Estate / Office Tour',
      'Product Showcase',
      'Cinematic Montage',
      'Image Slideshow / Photo-to-Video',
      'Custom',
    ];
    _aiVideoType = presets.contains(_proj.aiVideoType)
        ? _proj.aiVideoType
        : 'Explainer / Educational';
    _proj.aiVideoType = _aiVideoType;
    _aiCustomNoteCtrl.text = _proj.aiCustomNote;
    _layouts = WorkspaceLayout.builtInPresets();
    _activeLayout = _layouts.first;
    _loadSavedLayouts();
    if (_proj.clips.isNotEmpty) {
      _selectedClipId = _proj.clips.first.id;
    }
    EngineFfi.instance.openProject(_proj.id, '${widget.store.rootPath}/${_proj.id}.json');
    _tlScroll.addListener(_onTimelineScroll);
    _syncVideoPlayerToPlayhead();
    _extractAllThumbnails();
    _extractAllWaveforms();
  }

  @override
  void dispose() {
    _playTimer?.cancel();
    _overlaySaveTimer?.cancel();
    _vp?.removeListener(_onVideoPlayerValueChanged);
    _vp?.dispose();
    for (final controller in _brollControllers.values) {
      controller.dispose();
    }
    _brollControllers.clear();
    _brollPlaybackSpeeds.clear();
    _tlScroll.removeListener(_onTimelineScroll);
    _tlScroll.dispose();
    _aiScriptCtrl.dispose();
    _aiJsonCtrl.dispose();
    _aiCustomNoteCtrl.dispose();
    NativeMedia.stopAudio();
    super.dispose();
  }

  Future<void> _loadSavedLayouts() async {
    final saved = await widget.store.loadLayouts();
    if (!mounted || saved.isEmpty) return;
    setState(() {
      _layouts = [...WorkspaceLayout.builtInPresets(), ...saved];
    });
  }

  void _onTimelineScroll() {
    if (_syncingScroll) return;
    if (_playing) _pausePlayback();
    final total = math.max(10.0, _proj.durationSec);
    final t = (_tlScroll.offset / _pxPerSec).clamp(0.0, total).toDouble();
    if ((t - _playhead).abs() > 0.01) {
      setState(() => _playhead = t);
      _syncVideoPlayerToPlayhead();
    }
  }

  void _scrollTimelineTo(double t) {
    if (!_tlScroll.hasClients) return;
    _syncingScroll = true;
    final target =
        (t * _pxPerSec).clamp(0.0, _tlScroll.position.maxScrollExtent).toDouble();
    _tlScroll.jumpTo(target);
    _syncingScroll = false;
  }

  Future<void> _extractAllThumbnails() async {
    if (!Platform.isAndroid) return;
    final tmp = await getTemporaryDirectory();
    final thumbDir = '${tmp.path}/executer_thumbs';
    for (final c in _proj.clips) {
      if ((c.trackType == 'aroll' || c.trackType == 'broll') &&
          !MediaLoader.isImagePath(c.mediaUri) &&
          c.mediaUri.isNotEmpty &&
          !c.mediaUri.startsWith('ai://') &&
          !_thumbCache.containsKey(c.mediaUri)) {
        final frames = await NativeMedia.extractThumbnails(
          videoPath: c.mediaUri,
          outDir: thumbDir,
          count: 8,
        );
        if (frames.isNotEmpty && mounted) {
          setState(() => _thumbCache[c.mediaUri] = frames);
        }
      }
    }
  }

  Future<void> _extractAllWaveforms() async {
    if (!Platform.isAndroid) return;
    final paths = _proj.clips
        .where((clip) => clip.trackType == 'aroll' ||
            clip.trackType == 'broll' ||
            clip.trackType == 'bgm' ||
            clip.trackType == 'sfx')
        .map((clip) => clip.mediaUri)
        .where((path) =>
            path.isNotEmpty &&
            !path.startsWith('ai://') &&
            !path.startsWith('library://'))
        .toSet();
    for (final path in paths) {
      if (_waveformCache.containsKey(path) || _waveformErrors.containsKey(path)) {
        continue;
      }
      try {
        final samples = await NativeMedia.extractAudioWaveform(
          path: path,
          samples: 256,
        );
        if (mounted) setState(() => _waveformCache[path] = samples);
      } on PlatformException catch (error) {
        if (mounted) {
          setState(() => _waveformErrors[path] = error.message ?? error.code);
        }
        debugPrint('Unable to extract audio waveform for $path: $error');
      }
    }
  }

  Future<void> _syncVideoPlayerToPlayhead() async {
    if (!Platform.isAndroid) return;
    final activeClips = _proj.clips
        .where((clip) =>
            clip.trackType == 'aroll' &&
            _playhead >= clip.start &&
            _playhead < clip.end)
        .toList()
      ..sort((a, b) => a.start.compareTo(b.start));
    final active = activeClips.firstOrNull;
    if (active == null ||
        active.mediaUri.isEmpty ||
        !File(active.mediaUri).existsSync()) {
      final old = _vp;
      if (old != null) {
        _vp = null;
        _vpMediaPath = null;
        _vpPlaybackSpeed = 1.0;
        old.removeListener(_onVideoPlayerValueChanged);
        await old.dispose();
        if (mounted) setState(() {});
      }
      await _syncBrollVideoControllers();
      return;
    }

    if (_vpMediaPath != active.mediaUri) {
      final old = _vp;
      final ctrl = VideoPlayerController.file(
        File(active.mediaUri),
        videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
      );
      _vpMediaPath = active.mediaUri;
      _vp = ctrl;
      _vpPlaybackSpeed = 1.0;
      old?.removeListener(_onVideoPlayerValueChanged);
      await old?.dispose();
      try {
        await ctrl.initialize();
        if (!mounted || !identical(_vp, ctrl)) {
          await ctrl.dispose();
          return;
        }
        ctrl.addListener(_onVideoPlayerValueChanged);
        // Update clip duration if it was still default 10.0s on a longer/shorter real video
        final realDur = ctrl.value.duration.inMilliseconds / 1000.0;
        if (realDur > 0.5 && (active.end - active.start - 10.0).abs() < 0.01 && _proj.clips.length == 1) {
          active.end = active.start + realDur;
          _saveProject();
        }
        await _seekVideoPlayer(_playhead);
        if (_vpPlaybackSpeed != active.speed) {
          await ctrl.setPlaybackSpeed(active.speed);
          _vpPlaybackSpeed = active.speed;
        }
        setState(() {});
      } on PlatformException catch (error) {
        debugPrint('Unable to initialize video preview for ${active.mediaUri}: $error');
        if (identical(_vp, ctrl)) {
          _vp = null;
          _vpMediaPath = null;
          _vpPlaybackSpeed = 1.0;
          await ctrl.dispose();
          if (mounted) setState(() {});
        }
      }
    } else {
      await _seekVideoPlayer(_playhead);
      if (_vpPlaybackSpeed != active.speed) {
        await _vp?.setPlaybackSpeed(active.speed);
        _vpPlaybackSpeed = active.speed;
      }
    }
    await _syncBrollVideoControllers();
  }

  Future<void> _syncBrollVideoControllers() async {
    if (!Platform.isAndroid) return;
    final active = _proj.clips
        .where((clip) =>
            clip.trackType == 'broll' &&
            _playhead >= clip.start &&
            _playhead < clip.end &&
            clip.mediaUri.isNotEmpty &&
            !MediaLoader.isImagePath(clip.mediaUri) &&
            File(clip.mediaUri).existsSync())
        .toList();
    final activeIds = active.map((clip) => clip.id).toSet();
    for (final id in _brollControllers.keys.toList()) {
      if (activeIds.contains(id)) continue;
      final controller = _brollControllers.remove(id)!;
      _brollPlaybackSpeeds.remove(id);
      await controller.dispose();
    }

    for (final clip in active) {
      var controller = _brollControllers[clip.id];
      if (controller == null) {
        controller = VideoPlayerController.file(
          File(clip.mediaUri),
          videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
        );
        _brollControllers[clip.id] = controller;
        _brollPlaybackSpeeds[clip.id] = 1.0;
        try {
          await controller.initialize();
        } on PlatformException catch (error) {
          debugPrint('Unable to initialize B-roll preview for ${clip.mediaUri}: $error');
          await controller.dispose();
          _brollControllers.remove(clip.id);
          _brollPlaybackSpeeds.remove(clip.id);
          continue;
        }
        if (!mounted || !identical(_brollControllers[clip.id], controller)) {
          await controller.dispose();
          _brollPlaybackSpeeds.remove(clip.id);
          continue;
        }
        setState(() {});
      }
      if (!controller.value.isInitialized) continue;
      if (_brollPlaybackSpeeds[clip.id] != clip.speed) {
        await controller.setPlaybackSpeed(clip.speed);
        _brollPlaybackSpeeds[clip.id] = clip.speed;
      }
      final volume = clip.muted
          ? 0.0
          : clip.volume.clamp(0.0, 1.0).toDouble();
      if ((controller.value.volume - volume).abs() > 0.001) {
        await controller.setVolume(volume);
      }
      if (_playing && controller.value.isPlaying) continue;
      await controller.pause();
      final sourceTime = clip.inPoint + (_playhead - clip.start) * clip.speed;
      final milliseconds = (sourceTime * 1000)
          .round()
          .clamp(0, controller.value.duration.inMilliseconds)
          .toInt();
      await controller.seekTo(Duration(milliseconds: milliseconds));
      if (_playing) await controller.play();
    }
  }

  Widget _coverVideoFrame(VideoPlayerController controller) {
    final size = controller.value.size;
    final rotation = ((controller.value.rotationCorrection % 360) + 360) % 360;
    final quarterTurns = (rotation ~/ 90) % 4;
    final rotated = quarterTurns.isOdd;
    return FittedBox(
      fit: BoxFit.cover,
      clipBehavior: Clip.hardEdge,
      child: SizedBox(
        width: rotated ? size.height : size.width,
        height: rotated ? size.width : size.height,
        child: OverflowBox(
          alignment: Alignment.center,
          minWidth: size.width,
          maxWidth: size.width,
          minHeight: size.height,
          maxHeight: size.height,
          child: VideoPlayer(controller),
        ),
      ),
    );
  }

  Future<void> _seekVideoPlayer(double t) async {
    final ctrl = _vp;
    if (ctrl == null || !ctrl.value.isInitialized) return;
    final active = _proj.clips.where((c) => c.trackType == 'aroll' && t >= c.start && t < c.end).firstOrNull;
    final localSec = active != null
        ? active.inPoint + (t - active.start) * active.speed
        : t;
    final ms = (localSec * 1000)
        .round()
        .clamp(0, ctrl.value.duration.inMilliseconds)
        .toInt();
    await ctrl.seekTo(Duration(milliseconds: ms));
    await ctrl.setVolume((active?.muted ?? false)
        ? 0.0
        : (active?.volume ?? 1.0).clamp(0.0, 1.0).toDouble());
  }

  void _onVideoPlayerValueChanged() {
    final ctrl = _vp;
    if (!mounted || !_playing || !Platform.isAndroid || ctrl == null || !ctrl.value.isInitialized) return;

    final active = _proj.clips
        .where((c) =>
            c.trackType == 'aroll' &&
            c.mediaUri == _vpMediaPath &&
            _playhead >= c.start &&
            _playhead < c.end)
        .firstOrNull;
    if (active == null) return;

    final positionSec = ctrl.value.position.inMilliseconds / 1000.0;
    final clipPosition = ((positionSec - active.inPoint) / active.speed)
        .clamp(0.0, active.end - active.start)
        .toDouble();
    final next = (active.start + clipPosition).clamp(0.0, _proj.durationSec).toDouble();
    if ((next - _playhead).abs() > 0.005) {
      setState(() => _playhead = next);
      _scrollTimelineTo(next);
      _syncBrollVideoControllers();
    }

    if (next >= active.end || !ctrl.value.isPlaying) {
      _pausePlayback();
    }
  }

  void _pausePlayback() {
    _playTimer?.cancel();
    _vp?.pause();
    if (_playing && mounted) {
      setState(() => _playing = false);
      _syncBrollVideoControllers();
    }
  }

  void _stepFrame(int deltaFrames) {
    if (_playing) _pausePlayback();
    final step = 1.0 / math.max(24, _proj.exportFps);
    final total = math.max(10.0, _proj.durationSec);
    final next = (_playhead + deltaFrames * step).clamp(0.0, total).toDouble();
    setState(() => _playhead = next);
    _scrollTimelineTo(next);
    _syncVideoPlayerToPlayhead();
  }

  Future<void> _togglePlay() async {
    if (_playing) {
      _pausePlayback();
    } else {
      final total = math.max(10.0, _proj.durationSec).toDouble();
      final ctrl = _vp;
      var controllerSynced = false;
      if (Platform.isAndroid && ctrl != null && ctrl.value.isInitialized) {
        final active = _proj.clips
            .where((c) => c.trackType == 'aroll' && _playhead >= c.start && _playhead < c.end)
            .firstOrNull;
        if (active != null) {
          await _seekVideoPlayer(_playhead);
          if (!mounted) return;
          await ctrl.play();
          controllerSynced = true;
        }
      } else {
        _vp?.play();
      }
      setState(() => _playing = true);
      _syncBrollVideoControllers();
      if (!controllerSynced) {
        _playTimer = Timer.periodic(const Duration(milliseconds: 33), (_) {
          if (!mounted) return;
          setState(() {
            _playhead += 0.033;
            if (_playhead >= total) {
              _playhead = 0.0;
              _seekVideoPlayer(0.0);
            }
          });
          _scrollTimelineTo(_playhead);
          _syncBrollVideoControllers();
        });
      }
    }
  }

  Map<String, double> _previewAnimationValues(TimelineClip clip) {
    final elapsed = (_playhead - clip.start).clamp(0.0, clip.end - clip.start).toDouble();
    final duration = math.max(0.01, clip.animDuration).toDouble();
    var scale = clip.scale;
    var opacity = clip.opacity.clamp(0.0, 1.0).toDouble();
    var dx = 0.0;
    var dy = 0.0;
    var rotation = clip.rotation;
    if (clip.kenBurns != null) {
      final progress = (elapsed / math.max(0.01, clip.end - clip.start))
          .clamp(0.0, 1.0)
          .toDouble();
      final movement = clip.kenBurns!;
      scale *= movement.startScale + (movement.endScale - movement.startScale) * progress;
      dx += (movement.startX + (movement.endX - movement.startX) * progress - 0.5) * 0.4;
      dy += (movement.startY + (movement.endY - movement.startY) * progress - 0.5) * 0.4;
    }

    void apply(String key, double progress) {
      if (key.isEmpty) return;
      final name = key.toLowerCase();
      final p = progress.clamp(0.0, 1.0).toDouble();
      if (name.contains('fade') || name.contains('appear') || name.contains('vanish') || name.contains('flash')) {
        opacity *= p;
      }
      if (name.contains('zoom') || name.contains('pop') || name.contains('scale') || name.contains('bounce') || name.contains('snap')) {
        final factor = 0.72 + (0.28 * p);
        scale *= factor;
      }
      if (name.contains('left')) dx -= (1.0 - p) * 0.22;
      if (name.contains('right')) dx += (1.0 - p) * 0.22;
      if (name.contains('up')) dy -= (1.0 - p) * 0.22;
      if (name.contains('down')) dy += (1.0 - p) * 0.22;
      if (name.contains('spin') || name.contains('rotate') || name.contains('tilt') || name.contains('flip')) {
        rotation += (1.0 - p) * 0.15;
      }
    }

    if (clip.inAnimation.isNotEmpty && elapsed < duration) {
      apply(clip.inAnimation, Curves.easeOutCubic.transform((elapsed / duration).clamp(0.0, 1.0).toDouble()));
    }
    final remaining = clip.end - _playhead;
    if (clip.outAnimation.isNotEmpty && remaining < duration) {
      apply(
        clip.outAnimation,
        Curves.easeInCubic.transform((remaining / duration).clamp(0.0, 1.0).toDouble()),
      );
    }
    if (clip.comboAnimation.isNotEmpty) {
      final wave = (math.sin((elapsed / duration) * math.pi * 2.0) + 1.0) / 2.0;
      final key = clip.comboAnimation.toLowerCase();
      if (key.contains('fade') || key.contains('flash') || key.contains('glitch') || key.contains('pulse')) {
        opacity *= 0.82 + (wave * 0.18);
      }
      if (key.contains('zoom') || key.contains('pop') || key.contains('scale') || key.contains('bounce') || key.contains('pulse')) {
        scale *= 0.97 + (wave * 0.06);
      }
      if (key.contains('shake') || key.contains('wobble') || key.contains('earthquake')) {
        dx += math.sin(elapsed * 24.0) * 0.008;
      }
      if (key.contains('spin') || key.contains('rotate') || key.contains('tilt')) {
        rotation += math.sin(elapsed * 4.0) * 0.04;
      }
    }

    return {
      'scale': scale.clamp(0.05, 5.0).toDouble(),
      'opacity': opacity.clamp(0.0, 1.0).toDouble(),
      'dx': dx,
      'dy': dy,
      'rotation': rotation,
    };
  }

  List<double> _previewColorMatrix(TimelineClip? clip, {double effectOpacity = 1.0}) {
    final lut = (clip?.lutPath ?? '').toLowerCase();
    final brightness = (clip?.brightness ?? 0.0).clamp(-1.0, 1.0).toDouble();
    var contrast = (clip?.contrast ?? 1.0).clamp(0.0, 3.0).toDouble();
    var saturation = (clip?.saturation ?? 1.0).clamp(0.0, 3.0).toDouble();
    final warmth = (clip?.warmth ?? 0.0).clamp(-1.0, 1.0).toDouble();
    var redBias = brightness * 255.0;
    var greenBias = brightness * 255.0;
    var blueBias = brightness * 255.0;

    if (lut == 'builtin://teal_orange.cube') {
      contrast *= 1.05;
      saturation *= 1.05;
      redBias += 5.0;
      greenBias += 2.0;
      blueBias -= 5.0;
    } else if (lut == 'builtin://kodak_2383.cube') {
      contrast *= 1.05;
      saturation *= 1.05;
      redBias += 7.0;
      greenBias += 2.0;
      blueBias -= 5.0;
    } else if (lut == 'builtin://glow.fs') {
      contrast *= 0.94;
      final glowBrightness = (brightness + 0.03).clamp(-1.0, 1.0).toDouble();
      final brightnessDelta = (glowBrightness - brightness) * 255.0;
      redBias += brightnessDelta;
      greenBias += brightnessDelta;
      blueBias += brightnessDelta;
    }
    redBias += warmth * 20.4;
    blueBias -= warmth * 20.4;

    final sr = (1.0 - saturation) * 0.213;
    final sg = (1.0 - saturation) * 0.715;
    final sb = (1.0 - saturation) * 0.072;
    final offset = 128.0 * (1.0 - contrast);
    final matrix = [
      (sr + saturation) * contrast, sg * contrast, sb * contrast, 0.0, redBias + offset,
      sr * contrast, (sg + saturation) * contrast, sb * contrast, 0.0, greenBias + offset,
      sr * contrast, sg * contrast, (sb + saturation) * contrast, 0.0, blueBias + offset,
      0.0, 0.0, 0.0, 1.0, 0.0,
    ];
    final strength = effectOpacity.clamp(0.0, 1.0).toDouble();
    if (strength == 1.0) return matrix;
    for (var row = 0; row < 3; row++) {
      final start = row * 5;
      for (var column = 0; column < 4; column++) {
        final identity = column == row ? 1.0 : 0.0;
        matrix[start + column] = identity + (matrix[start + column] - identity) * strength;
      }
      matrix[start + 4] *= strength;
    }
    return matrix;
  }

  Widget _filterPreviewVideo(
    Widget child,
    TimelineClip clip,
  ) {
    return _applyGradePreview(clip, child);
  }

  Widget _applyGradePreview(
    TimelineClip clip,
    Widget child, {
    double effectOpacity = 1.0,
  }) {
    final vignette = clip.vignette.clamp(0.0, 1.0).toDouble() *
        effectOpacity.clamp(0.0, 1.0).toDouble();
    return Stack(
      fit: StackFit.expand,
      children: [
        ColorFiltered(
          colorFilter: ColorFilter.matrix(
            _previewColorMatrix(clip, effectOpacity: effectOpacity),
          ),
          child: child,
        ),
        if (vignette > 0.0)
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _VignettePainter(vignette),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildBrollPreview(
    TimelineClip clip,
    Size canvasSize,
  ) {
    final layout = TimelineClip.normalizeLayout(clip.layout);
    var left = 0.0;
    var top = 0.0;
    var right = 1.0;
    var bottom = 1.0;
    switch (layout) {
      case 'pip':
      case 'pip-circle':
        left = 0.52;
        top = 0.08;
        right = 0.96;
        bottom = 0.45;
        break;
      case 'split-left':
        right = 0.5;
        break;
      case 'split-right':
        left = 0.5;
        break;
      case 'split-top':
        bottom = 0.5;
        break;
      case 'split-bottom':
        top = 0.5;
        break;
    }

    final thumbnails = _thumbCache[clip.mediaUri] ?? const <String>[];
    final progress = ((_playhead - clip.start) / (clip.end - clip.start))
        .clamp(0.0, 1.0)
        .toDouble();
    final thumbnailIndex = thumbnails.isEmpty
        ? 0
        : ((progress * (thumbnails.length - 1)).round())
            .clamp(0, thumbnails.length - 1)
            .toInt();
    final thumbnail = thumbnails.isEmpty ? null : thumbnails[thumbnailIndex];
    final controller = _brollControllers[clip.id];
    Widget frame;
    if (controller != null && controller.value.isInitialized) {
      frame = _coverVideoFrame(controller);
    } else if (MediaLoader.isImagePath(clip.mediaUri) &&
        File(clip.mediaUri).existsSync()) {
      frame = Image.file(
        File(clip.mediaUri),
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => const ColoredBox(color: Color(0xFF20232D)),
      );
    } else if (thumbnail != null) {
      frame = Image.file(
        File(thumbnail),
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => const ColoredBox(color: Color(0xFF20232D)),
      );
    } else {
      frame = ColoredBox(
        color: const Color(0xFF20232D),
        child: Center(
          child: Text(
            clip.label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white54, fontSize: 11),
          ),
        ),
      );
    }
    frame = _filterPreviewVideo(frame, clip);
    if (layout == 'pip-circle') frame = ClipOval(child: frame);
    final animation = _previewAnimationValues(clip);
    return Positioned(
      left: canvasSize.width * left,
      top: canvasSize.height * top,
      width: canvasSize.width * (right - left),
      height: canvasSize.height * (bottom - top),
      child: ClipRect(
        child: Transform.translate(
          offset: Offset(
            canvasSize.width * (clip.posX + animation['dx']!),
            canvasSize.height * (clip.posY + animation['dy']!),
          ),
          child: Transform.rotate(
            angle: animation['rotation']!,
            child: Transform.scale(
              scale: animation['scale']!,
              child: Opacity(opacity: animation['opacity']!, child: frame),
            ),
          ),
        ),
      ),
    );
  }

  void _setTimelineZoom(double value) {
    setState(() => _pxPerSec = value.clamp(14.0, 120.0).toDouble());
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollTimelineTo(_playhead));
  }

  void _pushUndo() {
    _undoStack.add(_proj.clips.map((c) => c.toJson()).toList());
    if (_undoStack.length > 30) _undoStack.removeAt(0);
    _redoStack.clear();
  }

  void _undo() {
    if (_undoStack.isEmpty) return;
    _redoStack.add(_proj.clips.map((c) => c.toJson()).toList());
    final snap = _undoStack.removeLast();
    setState(() {
      _proj.clips = snap.map((m) => TimelineClip.fromJson(m)).toList();
    });
    _saveProject();
  }

  void _redo() {
    if (_redoStack.isEmpty) return;
    _undoStack.add(_proj.clips.map((c) => c.toJson()).toList());
    final snap = _redoStack.removeLast();
    setState(() {
      _proj.clips = snap.map((m) => TimelineClip.fromJson(m)).toList();
    });
    _saveProject();
  }

  Future<void> _saveProject() async {
    _proj.updatedAt = DateTime.now();
    await widget.store.save(_proj);
  }

  TimelineClip? get _selectedClip {
    if (_selectedClipId == null) return null;
    for (final c in _proj.clips) {
      if (c.id == _selectedClipId) return c;
    }
    return null;
  }

  TimelineClip _ensureTargetClipOrAdjLayer() {
    if (_applyToAdjLayer) {
      final existingAdj = _proj.clips.where((c) => c.trackType == 'adj' && _playhead >= c.start && _playhead <= c.end).toList();
      if (existingAdj.isNotEmpty) return existingAdj.first;
      final dur =
          math.max(5.0, _proj.durationSec > 0 ? _proj.durationSec : 10.0).toDouble();
      final adj = TimelineClip(
        id: _nextTimelineId('adj'),
        trackType: 'adj',
        mediaUri: 'adj://layer',
        label: 'Adjustment Layer',
        start: 0.0,
        end: dur,
      );
      _proj.clips.add(adj);
      _selectedClipId = adj.id;
      return adj;
    }
    final sel = _selectedClip;
    if (sel != null) return sel;
    if (_proj.clips.isNotEmpty) {
      _selectedClipId = _proj.clips.first.id;
      return _proj.clips.first;
    }
    final fallback = TimelineClip(
      id: _nextTimelineId('adj'),
      trackType: 'adj',
      mediaUri: 'adj://layer',
      label: 'Adjustment Layer',
      start: 0.0,
      end: 10.0,
    );
    _proj.clips.add(fallback);
    _selectedClipId = fallback.id;
    return fallback;
  }

  String _nextTimelineId(String prefix) {
    var index = 1;
    while (_proj.clips.any(
      (clip) => clip.id == '${prefix}_${index.toString().padLeft(2, '0')}',
    )) {
      index++;
    }
    return '${prefix}_${index.toString().padLeft(2, '0')}';
  }

  String _timelineIdPrefix(String trackType) => switch (trackType) {
        'bgm' => 'bgm',
        'sfx' => 'sfx',
        'text' => 'txt',
        'image' => 'img',
        'gfx' || 'graphics' => 'gfx',
        'adj' => 'adj',
        _ => 'clip',
      };

  Future<void> _importMedia(String trackType) async {
    final isAudio = trackType == 'bgm' || trackType == 'sfx';
    final result = await FilePicker.platform.pickFiles(
      type: isAudio ? FileType.audio : FileType.any,
      allowMultiple: true,
    );
    if (result == null || result.files.isEmpty) return;
    final files = result.files.where((file) {
      final path = file.path;
      if (path == null) return false;
      return isAudio
          ? true
          : MediaLoader.isImagePath(path) || MediaLoader.isVideoPath(path);
    }).toList();
    if (files.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Choose supported video, image, or audio files.')),
      );
      return;
    }

    _pushUndo();
    final cursor = isAudio && trackType == 'bgm'
        ? _playhead
        : _proj.clips
            .where((clip) =>
                clip.trackType == trackType ||
                trackType == 'aroll' && clip.trackType == 'image')
            .fold(0.0, (end, clip) => math.max(end, clip.end).toDouble());
    var nextCursor = cursor;
    String? importError;
    for (final file in files) {
      final path = file.path!;
      final isImage = MediaLoader.isImagePath(path);
      try {
        final media = await MediaLoader.load(
          path,
          projectId: _proj.id,
          isImage: isImage,
          onLog: (message) => debugPrint('FFmpeg: $message'),
        );
        final itemType = isImage && trackType != 'broll' ? 'image' : trackType;
        final duration = media.durationSec;
        final start = isAudio && trackType == 'bgm' ? _playhead : nextCursor;
        final clip = TimelineClip(
          id: _nextTimelineId(_timelineIdPrefix(itemType)),
          trackType: itemType,
          mediaUri: path,
          label: file.name,
          start: start,
          end: start + duration,
          layout: trackType == 'broll' ? 'pip' : 'fullscreen',
          paramsValues: media.splitParts.isEmpty
              ? {}
              : {'splitParts': media.splitParts},
        );
        _proj.clips.add(clip);
        _selectedClipId = clip.id;
        if (media.aspectRatio != null &&
            (_proj.clips.length == 1 || _proj.aspectRatio.isEmpty)) {
          _proj.aspectRatio = media.aspectRatio!;
        }
        if (!(isAudio && trackType == 'bgm')) nextCursor = clip.end;
      } on Exception catch (error) {
        importError = '$error';
        debugPrint('Unable to import ${file.name}: $error');
      }
    }
    setState(() {});
    await _saveProject();
    _syncVideoPlayerToPlayhead();
    _extractAllThumbnails();
    _extractAllWaveforms();
    if (importError != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Some media could not be imported: $importError')),
      );
    }
  }

  void _splitAtPlayhead() {
    final target = _selectedClip;
    if (target == null) return;
    if (_playhead <= target.start + 0.15 || _playhead >= target.end - 0.15) return;
    _pushUndo();
    final origEnd = target.end;
    target.end = _playhead;
    final secondId = _nextTimelineId(_timelineIdPrefix(target.trackType));
    final second = TimelineClip.fromJson({
      ...target.toJson(),
      'id': secondId,
      'transitionId': '${secondId}_transition',
      'label': '${target.label} (2)',
      'start': _playhead,
      'end': origEnd,
      'inPoint': target.inPoint + (_playhead - target.start) * target.speed,
    });
    _proj.clips.add(second);
    _selectedClipId = second.id;
    setState(() {});
    _saveProject();
  }

  void _addAudioLibraryItem(AudioLibraryItem item) {
    _pushUndo();
    final track = item.isSfx ? 'sfx' : 'bgm';
    final clip = TimelineClip(
      id: _nextTimelineId(track),
      trackType: track,
      mediaUri: 'library://${item.id}',
      label: item.title,
      start: _playhead,
      end: _playhead + item.durationSec.toDouble(),
      volume: item.isSfx ? 0.9 : 0.45,
      musicMood: item.isSfx ? '' : item.category,
    );
    setState(() {
      _proj.clips.add(clip);
      _selectedClipId = clip.id;
    });
    _saveProject();
  }

  void _addTextClip({String text = 'New Title'}) {
    _pushUndo();
    final clip = TimelineClip(
      id: _nextTimelineId('txt'),
      trackType: 'text',
      mediaUri: 'text://inline',
      label: text,
      textContent: text,
      start: _playhead,
      end: _playhead + 3.0,
    );
    setState(() {
      _proj.clips.add(clip);
      _selectedClipId = clip.id;
    });
    _saveProject();
  }

  Future<void> _addBgmMoodSlot() async {
    final moodController = TextEditingController();
    final mood = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF171A24),
        title: const Text('Add AI Music Mood Slot'),
        content: TextField(
          controller: moodController,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'e.g. calm piano, uplifting ambient'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(context, moodController.text.trim()),
            child: const Text('Add Slot'),
          ),
        ],
      ),
    );
    moodController.dispose();
    if (mood == null || mood.isEmpty) return;
    _pushUndo();
    final clip = TimelineClip(
      id: _nextTimelineId('bgm'),
      trackType: 'bgm',
      mediaUri: 'bgm_query://$mood',
      label: 'Music: $mood',
      start: _playhead,
      end: math.max(_playhead + 10.0, _proj.durationSec).toDouble(),
      volume: 0.45,
      musicMood: mood,
      duckingEnabled: true,
      duckingLevel: 0.25,
    );
    setState(() {
      _proj.clips.add(clip);
      _selectedClipId = clip.id;
    });
    await _saveProject();
  }

  Future<void> _toggleAudioPreview(AudioLibraryItem item) async {
    if (_previewingAudioId == item.id) {
      await NativeMedia.stopAudio();
      setState(() => _previewingAudioId = null);
    } else {
      setState(() => _previewingAudioId = item.id);
      await NativeMedia.previewAudio(
        id: item.id,
        isSfx: item.isSfx,
        category: item.category,
      );
    }
  }

  // ==================== OLD APP 2-STEP GEMINI AI WORKFLOW ====================
  void _copyGeminiMasterPrompt() {
    _proj.aiVideoType = _aiVideoType;
    _proj.aiCustomNote = _aiCustomNoteCtrl.text;
    _saveProject();
    final dur = _proj.durationSec.toStringAsFixed(1);
    final script = _aiScriptCtrl.text.trim();
    final flags = switch (_aiVideoType) {
      'Real Estate / Office Tour' || 'Product Showcase' =>
        'allow_broll: false, allow_heavy_graphics: false',
      'Cinematic Montage' =>
        'allow_broll: true, allow_heavy_graphics: true',
      _ => 'allow_broll: true, allow_heavy_graphics: true',
    };
    final instructions = switch (_aiVideoType) {
      'Real Estate / Office Tour' || 'Product Showcase' =>
        'Focus on smooth speed ramps, elegant transitions, subtle callouts, and a clean multi-BGM arc. Do not add B-roll or heavy graphics.',
      'Cinematic Montage' =>
        'Use beat-synced cuts, speed ramps, Ken Burns movement, dramatic LUT/letterbox/grain, and a multi-BGM build with crossfades and risers/hits.',
      'Explainer / Educational' =>
        'Use B-roll slots and dynamic callout graphics. Auto-duck BGM under dialogue/A-roll.',
      'Image Slideshow / Photo-to-Video' =>
        'Use the supplied images, Ken Burns zoom/pan, and restrained transitions. Do not invent missing source footage.',
      _ => 'Follow the supplied custom direction while keeping edits coherent and source timestamps accurate.',
    };
    final sourceLines = <String>[];
    for (final clip in _proj.clips.where(
      (item) => item.trackType == 'aroll' || item.trackType == 'image',
    )) {
      final chunks = clip.paramsValues['splitParts'];
      if (chunks is List && chunks.isNotEmpty) {
        for (final part in chunks.whereType<Map>()) {
          final start = clip.start + ((part['globalStartSec'] as num?)?.toDouble() ?? 0.0);
          final end = clip.start + ((part['globalEndSec'] as num?)?.toDouble() ?? start);
          sourceLines.add(
            '${clip.label} Part ${part['index'] ?? ''} = ${_fmtTime(start)}–${_fmtTime(end)} '
            '(source ${_fmtTime((part['globalStartSec'] as num?)?.toDouble() ?? 0.0)}–'
            '${_fmtTime((part['globalEndSec'] as num?)?.toDouble() ?? 0.0)}): ${part['path'] ?? ''}',
          );
        }
      } else {
        sourceLines.add(
          '${clip.label}: global ${_fmtTime(clip.start)}–${_fmtTime(clip.end)} '
          '(${clip.trackType == 'image' ? 'image' : 'video'} source)',
        );
      }
    }
    final customNote = _aiCustomNoteCtrl.text.trim();
    final prompt = '''You are the timeline editor for Executer Pro.
Project: ${_proj.aspectRatio}, actual total duration ${dur}s, video type: $_aiVideoType.
Strict module flags: {$flags}.
$instructions
${customNote.isEmpty ? '' : 'Custom note: $customNote\n'}
${script.isEmpty ? '' : 'User script: $script\n'}
Media sources and project-global timestamp offsets:
${sourceLines.isEmpty ? '(No media sources are loaded yet.)' : sourceLines.join('\n')}
For split videos, wait until ALL listed parts have been uploaded before returning any JSON. Interpret every timestamp on the full project timeline; use the global offsets above, never restart timestamps at a chunk boundary.
Return a JSON object with cuts, brolls, captions, bgmTracks, sfx, graphics and beatMarkers. Every timeline object must have a unique stable id and start/end timestamps. For BGM include musicMood, fadeIn, fadeOut, duckingEnabled, duckingLevel (0.0–1.0), crossfadeSec, loop, and volumeKeyframes. For cinematic edits include beatMarkers (seconds), speedCurve keyframes and kenBurns startScale/endScale/startX/endX/startY/endY as appropriate.
Split large responses into approximately 200-line chunks using // PART X/N as the first line and // END after each chunk (also use // PART 1/1 for short responses). Keep JSON content intact across chunks; do not emit commentary.
Example shape:
{"cuts":[{"start":0.0,"end":4.5,"keep":true}],"brolls":[{"id":"clip_01","slotId":"slot_01","start":2.0,"end":5.0,"layout":"${_aiBrollSplit ? 'split-left' : 'pip'}","transition":"zoom_in","prompt":"visual description"}],"captions":[{"id":"txt_01","start":0.5,"end":2.5,"text":"Opening hook"}],"bgmTracks":[{"id":"bgm_01","start":0.0,"end":$dur,"musicMood":"warm piano","fadeIn":2.0,"fadeOut":3.0,"duckingEnabled":true,"duckingLevel":0.25,"crossfadeSec":1.5,"loop":true,"volumeKeyframes":[]}],"sfx":[],"graphics":[],"beatMarkers":[]}''';
    Clipboard.setData(ClipboardData(text: prompt));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Gemini Master Prompt copied! Paste it in Gemini app with your video.')),
    );
  }

  void _copyContinuePrompt() {
    final lastEnd = _proj.durationSec.toStringAsFixed(1);
    Clipboard.setData(ClipboardData(text: 'Continue the JSON recipe from $lastEnd seconds onward in the exact same JSON format.'));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Continue prompt copied!')),
    );
  }

  void _copyBrollListFromJson() {
    final raw = _aiJsonCtrl.text.trim();
    if (raw.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Paste Gemini JSON first.')));
      return;
    }
    Clipboard.setData(ClipboardData(text: raw));
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('B-Roll list / JSON copied!')));
  }

  String _cleanAiJson(String raw) => raw
      .replaceAll(RegExp(r'```(?:json)?', caseSensitive: false), '')
      .replaceAll(RegExp(r'(?m)^\s*//\s*PART\s+\d+\s*/\s*\d+\s*$'), '')
      .replaceAll(RegExp(r'(?m)^\s*//\s*END\s*$'), '')
      .trim();

  List<KeyframePoint> _readAiKeyframes(Object? value) {
    if (value is! List) return [];
    return value.whereType<Map>().map((item) {
      final point = Map<String, dynamic>.from(item);
      return KeyframePoint(
        time: (point['time'] as num?)?.toDouble() ?? 0.0,
        value: (point['value'] as num?)?.toDouble() ?? 1.0,
        easing: point['easing'] as String? ?? 'linear',
      );
    }).toList();
  }

  TimelineClip _clipFromAi(
    Map<String, dynamic> item, {
    required String trackType,
    required String idPrefix,
    required int index,
  }) {
    final requestedId = item['id'] as String?;
    final id = requestedId != null &&
            requestedId.isNotEmpty &&
            !_proj.clips.any((clip) => clip.id == requestedId)
        ? requestedId
        : _nextTimelineId(idPrefix);
    final start = (item['start'] as num?)?.toDouble() ?? index * 2.0;
    final end = (item['end'] as num?)?.toDouble() ?? start + 2.0;
    if (!start.isFinite || !end.isFinite || start < 0.0 || end <= start) {
      throw FormatException('Timeline item "$id" has an invalid time range.');
    }
    final slotId = (item['slotId'] as String?) ??
        (item['slot_id'] as String?) ??
        (trackType == 'broll' ? 'slot_${(index + 1).toString().padLeft(2, '0')}' : '');
    final kenBurns = item['kenBurns'];
    return TimelineClip(
      id: id,
      trackType: trackType,
      mediaUri: trackType == 'broll'
          ? 'ai://$slotId'
          : trackType == 'bgm' && (item['mediaUri'] as String? ?? '').isEmpty
              ? 'bgm_query://${item['musicMood'] ?? item['bgm_query'] ?? ''}'
              : (item['mediaUri'] as String?) ?? '',
      label: (item['label'] as String?) ??
          (item['text'] as String?) ??
          (item['musicMood'] as String?) ??
          (item['prompt'] as String?) ??
          '${trackType.toUpperCase()} ${index + 1}',
      start: start,
      end: end,
      volume: (item['volume'] as num?)?.toDouble() ?? (trackType == 'bgm' ? 0.45 : 1.0),
      speed: (item['speed'] as num?)?.toDouble() ?? 1.0,
      duckingEnabled: (item['duckingEnabled'] as bool?) ?? (trackType == 'bgm'),
      layout: TimelineClip.normalizeLayout(item['layout']),
      transition: (item['transition'] as String?) ?? 'cut',
      transitionId: (item['transitionId'] as String?) ?? '${id}_transition',
      textContent: (item['text'] as String?) ?? (item['textContent'] as String?) ?? '',
      origin: ClipOrigin.ai,
      slotId: slotId,
      brollPrompt: (item['brollPrompt'] as String?) ?? (item['prompt'] as String?) ?? '',
      htmlCode: (item['htmlCode'] as String?) ?? '',
      sfxJsCode: (item['sfxJsCode'] as String?) ?? '',
      sfxQuery: (item['sfxQuery'] as String?) ?? (item['query'] as String?) ?? '',
      lumaMatteHtml: (item['lumaMatteHtml'] as String?) ?? '',
      xfadeName: (item['xfadeName'] as String?) ?? '',
      paramsSchema: Map<String, dynamic>.from((item['paramsSchema'] as Map?) ?? const {}),
      paramsValues: Map<String, dynamic>.from((item['paramsValues'] as Map?) ?? const {}),
      musicMood: (item['musicMood'] as String?) ?? (item['bgm_query'] as String?) ?? '',
      fadeIn: (item['fadeIn'] as num?)?.toDouble() ?? 0.0,
      fadeOut: (item['fadeOut'] as num?)?.toDouble() ?? 0.0,
      duckingLevel: ((item['duckingLevel'] as num?)?.toDouble() ?? 0.25)
          .clamp(0.0, 1.0)
          .toDouble(),
      crossfadeSec: (item['crossfadeSec'] as num?)?.toDouble() ?? 0.0,
      loop: (item['loop'] as bool?) ?? false,
      volumeKeyframes: _readAiKeyframes(item['volumeKeyframes']),
      speedCurve: _readAiKeyframes(item['speedCurve']),
      kenBurns: kenBurns is Map
          ? KenBurns.fromJson(Map<String, dynamic>.from(kenBurns))
          : null,
      letterboxRatio: (item['letterboxRatio'] as num?)?.toDouble() ?? 0.0,
      filmGrain: (item['filmGrain'] as num?)?.toDouble() ?? 0.0,
      glowStrength: (item['glowStrength'] as num?)?.toDouble() ?? 0.0,
      beatMarkers: (item['beatMarkers'] as List?)
              ?.whereType<num>()
              .map((value) => value.toDouble())
              .toList() ??
          const [],
    );
  }

  void _applyGeminiBlueprint() {
    final raw = _aiJsonCtrl.text.trim();
    if (raw.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Paste Gemini JSON recipe first.')));
      return;
    }
    try {
      final decodedValue = jsonDecode(_cleanAiJson(raw));
      if (decodedValue is! Map<String, dynamic>) {
        throw const FormatException('The AI recipe must be a JSON object.');
      }
      final decoded = decodedValue;
      _pushUndo();
      final brolls = (decoded['brolls'] as List?) ?? [];
      for (int i = 0; i < brolls.length; i++) {
        final b = Map<String, dynamic>.from(brolls[i] as Map);
        _proj.clips.add(_clipFromAi(b, trackType: 'broll', idPrefix: 'clip', index: i));
      }
      final caps = (decoded['captions'] as List?) ?? [];
      for (int i = 0; i < caps.length; i++) {
        final cap = Map<String, dynamic>.from(caps[i] as Map);
        _proj.clips.add(_clipFromAi(cap, trackType: 'text', idPrefix: 'txt', index: i));
      }
      final bgmTracks = (decoded['bgmTracks'] as List?) ??
          (decoded['musicTracks'] as List?) ??
          [];
      for (int i = 0; i < bgmTracks.length; i++) {
        _proj.clips.add(_clipFromAi(
          Map<String, dynamic>.from(bgmTracks[i] as Map),
          trackType: 'bgm',
          idPrefix: 'bgm',
          index: i,
        ));
      }
      final sfxItems = (decoded['sfx'] as List?) ?? [];
      final graphicItems = (decoded['graphics'] as List?) ?? [];
      for (final entry in [
        ('sfx', sfxItems),
        ('gfx', graphicItems),
      ]) {
        final items = entry.$2;
        for (int i = 0; i < items.length; i++) {
          _proj.clips.add(_clipFromAi(
            Map<String, dynamic>.from(items[i] as Map),
            trackType: entry.$1,
            idPrefix: entry.$1,
            index: i,
          ));
        }
      }
      setState(() {});
      _saveProject();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Applied ${brolls.length} B-Rolls, ${caps.length} captions, '
            '${bgmTracks.length} BGM tracks, and ${sfxItems.length + graphicItems.length} effects.',
          ),
        ),
      );
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Invalid JSON format: $e')),
      );
    }
  }

  Future<void> _queueAiJsonParts() async {
    final controller = TextEditingController(
      text: (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '',
    );
    final stitched = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        final parts = <int, String>{};
        int? partCount;
        String? error;
        return StatefulBuilder(
          builder: (context, setDialogState) {
            void queuePart(String raw) {
              final match = RegExp(
                r'(?m)^\s*//\s*PART\s+(\d+)\s*/\s*(\d+)\s*$',
                caseSensitive: false,
              ).firstMatch(raw);
              if (match == null) {
                try {
                  final value = jsonDecode(_cleanAiJson(raw));
                  if (value is! Map<String, dynamic>) {
                    throw const FormatException('Recipe must be a JSON object.');
                  }
                  Navigator.pop(dialogContext, raw);
                } on FormatException catch (exception) {
                  setDialogState(() => error = exception.message);
                }
                return;
              }
              final number = int.parse(match.group(1)!);
              final total = int.parse(match.group(2)!);
              if (number < 1 || total < 1 || number > total) {
                setDialogState(() => error = 'Part numbers must be between 1 and the total count.');
                return;
              }
              if (partCount != null && partCount != total) {
                setDialogState(() => error = 'This part count does not match the queued parts.');
                return;
              }
              final lines = raw.split('\n');
              final startIndex = lines.indexWhere((line) => line.trim() == match.group(0)!.trim());
              final content = lines.skip(startIndex + 1).takeWhile(
                    (line) => !RegExp(r'^\s*//\s*END\s*$', caseSensitive: false).hasMatch(line),
                  ).join('\n');
              setDialogState(() {
                partCount = total;
                parts[number] = content;
                error = null;
                controller.clear();
              });
              if (parts.length == partCount) {
                final complete = List.generate(partCount!, (index) => parts[index + 1]!).join('\n');
                try {
                  final decoded = jsonDecode(_cleanAiJson(complete));
                  if (decoded is! Map<String, dynamic>) {
                    throw const FormatException('Stitched recipe must be a JSON object.');
                  }
                  Navigator.pop(dialogContext, complete);
                } on FormatException catch (exception) {
                  setDialogState(() => error = exception.message);
                }
              }
            }

            return AlertDialog(
              backgroundColor: const Color(0xFF171A24),
              title: const Text('Paste Queue • AI JSON Parts'),
              content: SizedBox(
                width: 520,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      partCount == null
                          ? 'Paste a JSON recipe or queue parts wrapped with // PART X/N and // END.'
                          : 'Queued ${parts.length}/$partCount parts.',
                      style: const TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: controller,
                      minLines: 5,
                      maxLines: 12,
                      onChanged: (_) => setDialogState(() {}),
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                      decoration: const InputDecoration(
                        hintText: '// PART 1/2\n{ ... }\n// END',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    if (error != null) ...[
                      const SizedBox(height: 8),
                      Text(error!, style: const TextStyle(color: Colors.redAccent, fontSize: 12)),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () async {
                    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
                    if (text != null) setDialogState(() => controller.text = text);
                  },
                  child: const Text('Paste Clipboard'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: controller.text.trim().isEmpty
                      ? null
                      : () => queuePart(controller.text),
                  child: const Text('Queue / Import'),
                ),
              ],
            );
          },
        );
      },
    );
    controller.dispose();
    if (stitched == null) return;
    _aiJsonCtrl.text = stitched;
    _applyGeminiBlueprint();
  }

  Future<void> _regenerateSelectedItem() async {
    final selected = _selectedClip;
    if (selected == null) return;
    final feedbackController = TextEditingController();
    final feedback = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF171A24),
        title: const Text('Regenerate with AI'),
        content: TextField(
          controller: feedbackController,
          autofocus: true,
          minLines: 2,
          maxLines: 4,
          decoration: const InputDecoration(
            hintText: 'e.g. switch to a calmer piano mood and fade slower',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(context, feedbackController.text.trim()),
            child: const Text('Copy Mini-Prompt'),
          ),
        ],
      ),
    );
    feedbackController.dispose();
    if (feedback == null || feedback.isEmpty) return;
    final prompt = '''Regenerate only this selected timeline item. Return ONLY the updated JSON object, preserving its id exactly; do not include markdown or any other items.
Project duration: ${_proj.durationSec.toStringAsFixed(2)} seconds.
Aspect ratio: ${_proj.aspectRatio}.
Selected item:
${const JsonEncoder.withIndent('  ').convert(selected.toJson())}
Feedback: $feedback''';
    await Clipboard.setData(ClipboardData(text: prompt));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Single-item AI prompt copied. Paste the updated JSON to hot-swap it.')),
      );
    }
  }

  void _hotSwapSelectedItem() {
    final selected = _selectedClip;
    if (selected == null) return;
    try {
      final decoded = jsonDecode(_cleanAiJson(_aiJsonCtrl.text.trim()));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Paste one updated item JSON object.');
      }
      if (decoded['id'] != selected.id) {
        throw FormatException('Expected updated JSON for id "${selected.id}".');
      }
      final updated = TimelineClip.fromJson({
        ...selected.toJson(),
        ...decoded,
        'id': selected.id,
      });
      if (updated.trackType != selected.trackType) {
        throw const FormatException('A hot-swap cannot change the selected item type.');
      }
      _pushUndo();
      final index = _proj.clips.indexWhere((clip) => clip.id == selected.id);
      setState(() => _proj.clips[index] = updated);
      _saveProject();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Updated ${selected.id} without changing other timeline items.')),
      );
    } on FormatException catch (error) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not hot-swap item: ${error.message}')),
      );
    }
  }

  Future<void> _bindSelectedMedia() async {
    final selected = _selectedClip;
    if (selected == null) return;
    final isMusic = selected.trackType == 'bgm';
    final result = await FilePicker.platform.pickFiles(
      type: isMusic ? FileType.audio : FileType.any,
      allowMultiple: false,
    );
    final path = result?.files.firstOrNull?.path;
    if (path == null) return;
    if (isMusic && !MediaLoader.isAudioPath(path)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Choose a supported local audio file.')),
      );
      return;
    }
    if (!isMusic && !MediaLoader.isImagePath(path) && !MediaLoader.isVideoPath(path)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Choose a supported video or image for this B-Roll slot.')),
      );
      return;
    }
    try {
      final media = await MediaLoader.load(
        path,
        projectId: _proj.id,
        isImage: MediaLoader.isImagePath(path),
        onLog: (message) => debugPrint('FFmpeg: $message'),
      );
      _pushUndo();
      setState(() {
        selected.mediaUri = path;
        selected.label = path.split(Platform.pathSeparator).last;
        if (media.splitParts.isNotEmpty) {
          selected.paramsValues['splitParts'] = media.splitParts;
        }
      });
      await _saveProject();
      _extractAllThumbnails();
      _extractAllWaveforms();
    } on Exception catch (error) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not bind media: $error')),
      );
    }
  }

  Future<void> _importPluginFile() async {
    final res = await FilePicker.platform.pickFiles();
    if (res == null || res.files.isEmpty || res.files.first.path == null) return;
    final p = res.files.first;
    final ext = (p.extension ?? '').toLowerCase();
    final kind = ext == 'cube'
        ? PluginKind.cubeLut
        : (ext == 'fs'
            ? PluginKind.isfShader
            : (ext == 'json'
                ? PluginKind.lottie
                : (ext == 'ofx'
                    ? PluginKind.ofxDesktop
                    : (ext == 'vst3' ? PluginKind.vst3Desktop : PluginKind.glTransition))));
    EngineFfi.instance.registerPlugin(kind.name, p.path!);
    setState(() {
      _plugins.add(PluginItem(
        id: 'plug_${DateTime.now().millisecondsSinceEpoch}',
        name: p.name,
        kind: kind,
        path: p.path!,
        desktopOnly: kind == PluginKind.ofxDesktop || kind == PluginKind.vst3Desktop,
      ));
    });
  }

  Future<void> _openExportDialog() async {
    var res = _proj.exportResolution;
    var fps = _proj.exportFps;
    var bitrate = _proj.exportBitrateMbps;
    var codec = _proj.exportCodec;
    final supports2k = widget.hardware?.supports2k ?? _isDesktop;
    final supports4k = widget.hardware?.supports4k ?? _isDesktop;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          backgroundColor: const Color(0xFF151822),
          title: const Text('Export Video', style: TextStyle(fontWeight: FontWeight.w700)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Default: 1080p • 30fps • ${_proj.aspectRatio}',
                  style: const TextStyle(color: Color(0xFF93C5FD), fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 12),
                const Text('Resolution', style: TextStyle(fontSize: 12, color: Colors.white60)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: ExportResolution.values.map((r) {
                    final enabled = r == ExportResolution.p720 ||
                        r == ExportResolution.p1080 ||
                        (r == ExportResolution.p1440_2k && supports2k) ||
                        (r == ExportResolution.p2160_4k && supports4k);
                    return ChoiceChip(
                      label: Text(VideoProject.resLabel(r)),
                      selected: res == r,
                      onSelected: enabled ? (_) => setDlg(() => res = r) : null,
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
                const Text('Frame Rate (FPS)', style: TextStyle(fontSize: 12, color: Colors.white60)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: [24, 30, 60].map((f) {
                    return ChoiceChip(
                      label: Text('$f fps'),
                      selected: fps == f,
                      onSelected: (_) => setDlg(() => fps = f),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
                Text('Bitrate: $bitrate Mbps', style: const TextStyle(fontSize: 12, color: Colors.white70)),
                Slider(
                  value: bitrate.toDouble(),
                  min: 4,
                  max: 80,
                  divisions: 19,
                  onChanged: (v) => setDlg(() => bitrate = v.round()),
                ),
                const SizedBox(height: 6),
                const Text('Codec', style: TextStyle(fontSize: 12, color: Colors.white60)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: ExportCodec.values.map((c) {
                    return ChoiceChip(
                      label: Text(c == ExportCodec.h264 ? 'H.264 (Fast)' : 'H.265 / HEVC'),
                      selected: codec == c,
                      onSelected: (_) => setDlg(() => codec = c),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFF6D4AFF)),
              onPressed: () async {
                setState(() {
                  _proj.exportResolution = res;
                  _proj.exportFps = fps;
                  _proj.exportBitrateMbps = bitrate;
                  _proj.exportCodec = codec;
                });
                _saveProject();
                Navigator.pop(ctx);
                if (!mounted) return;
                await _runProjectExport(
                  resolution: res,
                  fps: fps,
                  bitrateMbps: bitrate,
                  codec: codec,
                );
              },
              child: const Text('Export MP4'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _runProjectExport({
    required ExportResolution resolution,
    required int fps,
    required int bitrateMbps,
    required ExportCodec codec,
  }) async {
    if (!Platform.isAndroid) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Native MP4 export is currently available on Android.')),
      );
      return;
    }

    final baseHeight = switch (resolution) {
      ExportResolution.p720 => 720,
      ExportResolution.p1080 => 1080,
      ExportResolution.p1440_2k => 1440,
      ExportResolution.p2160_4k => 2160,
    };
    final ratioParts = _proj.aspectRatio.split(':');
    final widthUnits = int.tryParse(ratioParts.first) ?? 9;
    final heightUnits =
        int.tryParse(ratioParts.length > 1 ? ratioParts[1] : '') ?? 16;
    final multiplierUnit =
        widthUnits.isOdd || heightUnits.isOdd ? 2 : 1;
    final multiplier =
        ((baseHeight / heightUnits) / multiplierUnit).round() *
            multiplierUnit;
    final outputWidth = widthUnits * multiplier;
    final outputHeight = heightUnits * multiplier;
    final safeTitle = _proj.title.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final outputName =
        '${safeTitle}_${DateTime.now().millisecondsSinceEpoch}.mp4';
    final exportClips = <Map<String, dynamic>>[];
    var progress = 0.0;
    var complete = false;
    var preparingAudio = false;
    var preparationStatus = 'Preparing generated sound effects';
    String? savedPath;
    String? exportError;
    String? audioMixFallback;
    String? mixedAudioPath;
    StateSetter? updateDialog;
    final progressSubscription = NativeMedia.exportProgressStream.listen(
      (value) {
        progress = preparingAudio ? value * 0.1 : 0.1 + value * 0.9;
        updateDialog?.call(() {});
      },
      onError: (Object error) {
        exportError = error.toString();
        complete = true;
        updateDialog?.call(() {});
      },
    );
    final exportFuture = () async {
      for (final clip in _proj.clips) {
        final clipData = clip.toJson();
        if (clip.trackType == 'sfx') {
          final renderedPath = await _sfxRenderer.render(clip);
          if (renderedPath != null) clipData['mediaUri'] = renderedPath;
        }
        exportClips.add(clipData);
      }

      try {
        final tempDirectory = await getTemporaryDirectory();
        final audioMixFile = File(
          '${tempDirectory.path}/executer-audio-mix-${DateTime.now().microsecondsSinceEpoch}.m4a',
        );
        preparingAudio = true;
        preparationStatus = 'Mixing timeline audio';
        updateDialog?.call(() {});
        final mixed = await FFmpegService.mixTimelineAudio(
          clips: exportClips,
          outputPath: audioMixFile.path,
          durationSec: _proj.durationSec,
          onProgress: (value) {
            progress = value * 0.1;
            updateDialog?.call(() {});
          },
          onLog: (message) => debugPrint(message),
        );
        preparingAudio = false;
        if (mixed) mixedAudioPath = audioMixFile.path;
      } catch (error) {
        preparingAudio = false;
        audioMixFallback = error.toString();
        debugPrint('Using native audio mixing after FFmpeg mix failed: $error');
      }

      progress = 0.1;
      preparationStatus = 'Rendering video with hardware encoder';
      updateDialog?.call(() {});
      try {
        savedPath = await NativeMedia.exportProject({
          'outputPath': outputName,
          'width': outputWidth,
          'height': outputHeight,
          'fps': fps,
          'bitrateBps': bitrateMbps * 1000000,
          'codec': codec.name,
          'aspectRatio': _proj.aspectRatio,
          'clips': exportClips,
          if (mixedAudioPath != null) 'masterAudioPath': mixedAudioPath,
        });
        progress = 1.0;
        complete = true;
        updateDialog?.call(() {});
      } finally {
        if (mixedAudioPath != null) {
          try {
            await File(mixedAudioPath!).delete();
          } on FileSystemException catch (error) {
            debugPrint('Unable to remove temporary mixed audio: $error');
          }
        }
      }
    }().catchError((Object error) {
      exportError = error.toString();
      complete = true;
      updateDialog?.call(() {});
    });

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          updateDialog = setDialogState;
          final percent = (progress * 100).round();
          return AlertDialog(
            backgroundColor: const Color(0xFF151822),
            title: Text(complete ? (exportError == null ? 'Export complete' : 'Export failed') : 'Exporting MP4'),
            content: SizedBox(
              width: 360,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${outputWidth}x$outputHeight • ${fps}fps • $bitrateMbps Mbps • ${codec.name.toUpperCase()}',
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                  if (!complete)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        preparationStatus,
                        style: const TextStyle(color: Colors.white60, fontSize: 11),
                      ),
                    ),
                  const SizedBox(height: 18),
                  LinearProgressIndicator(value: progress),
                  const SizedBox(height: 8),
                  Text('$percent%', style: const TextStyle(color: Colors.white70)),
                  if (savedPath != null) ...[
                    const SizedBox(height: 12),
                    const Text('Saved to Gallery:', style: TextStyle(fontWeight: FontWeight.w600)),
                    SelectableText(savedPath!, style: const TextStyle(color: Color(0xFF93C5FD), fontSize: 12)),
                  ],
                  if (exportError != null) ...[
                    const SizedBox(height: 12),
                    SelectableText(exportError!, style: const TextStyle(color: Colors.redAccent, fontSize: 12)),
                  ],
                  if (audioMixFallback != null) ...[
                    const SizedBox(height: 12),
                    const Text(
                      'Audio mix used the native fallback.',
                      style: TextStyle(color: Colors.amberAccent, fontSize: 11),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              if (complete)
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Close'),
                ),
            ],
          );
        },
      ),
    );
    updateDialog = null;
    await progressSubscription.cancel();
    await exportFuture;
  }

  String _fmtTime(double sec) {
    final s = sec.clamp(0, 35999).floor();
    final mm = (s ~/ 60).toString().padLeft(2, '0');
    final ss = (s % 60).toString().padLeft(2, '0');
    return '$mm:$ss';
  }

  double _aspectValue(String ratio) {
    switch (ratio) {
      case '16:9':
        return 16 / 9;
      case '1:1':
        return 1.0;
      case '4:5':
        return 4 / 5;
      case '21:9':
        return 21 / 9;
      case '9:16':
      default:
        return 9 / 16;
    }
  }

  // ==================== BUILD ====================
  @override
  Widget build(BuildContext context) {
    if (_fullscreenPreview) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Column(
            children: [
              Expanded(child: _buildPreviewCanvas()),
              _buildTransportBar(),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: const Color(0xFF0B0D12),
      appBar: _isDesktop ? _buildDesktopHeader() : _buildMobileHeader(),
      body: SafeArea(
        child: _isDesktop ? _buildDesktopWorkspace() : _buildMobileCapCutLayout(),
      ),
    );
  }

  PreferredSizeWidget _buildMobileHeader() {
    return AppBar(
      backgroundColor: const Color(0xFF0B0D12),
      elevation: 0,
      toolbarHeight: 48,
      titleSpacing: 0,
      title: Row(
        children: [
          Flexible(
            child: Text(
              _proj.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: const Color(0xFF171B26),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFF282E40)),
            ),
            child: Text(
              '${_proj.aspectRatio} • ${VideoProject.resLabel(_proj.exportResolution)}',
              style: const TextStyle(fontSize: 11, color: Colors.white70, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: 10, top: 8, bottom: 8),
          child: FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF6D4AFF),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: _openExportDialog,
            child: const Text('Export', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
          ),
        ),
      ],
    );
  }

  PreferredSizeWidget _buildDesktopHeader() {
    return AppBar(
      backgroundColor: const Color(0xFF11141C),
      elevation: 0,
      title: Row(
        children: [
          Text(_proj.title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          const SizedBox(width: 14),
          ..._layouts.map((l) {
            final sel = l.id == _activeLayout.id;
            return Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Text(l.name, style: const TextStyle(fontSize: 12)),
                selected: sel,
                onSelected: (_) => setState(() => _activeLayout = l),
              ),
            );
          }),
          TextButton.icon(
            onPressed: () async {
              final custom = WorkspaceLayout(
                id: 'lay_${DateTime.now().millisecondsSinceEpoch}',
                name: 'Custom ${_layouts.length + 1}',
                leftPanelRatio: _activeLayout.leftPanelRatio,
                rightPanelRatio: _activeLayout.rightPanelRatio,
                timelineHeightRatio: _activeLayout.timelineHeightRatio,
              );
              await widget.store.saveLayout(custom);
              setState(() {
                _layouts.add(custom);
                _activeLayout = custom;
              });
            },
            icon: const Icon(Icons.add, size: 16),
            label: const Text('Save Layout', style: TextStyle(fontSize: 12)),
          ),
        ],
      ),
      actions: [
        Center(
          child: Padding(
            padding: const EdgeInsets.only(right: 10),
            child: Text(
              '${_proj.aspectRatio} • ${VideoProject.resLabel(_proj.exportResolution)} ${_proj.exportFps}fps',
              style: const TextStyle(fontSize: 12, color: Colors.white70),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(right: 14, top: 8, bottom: 8),
          child: FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFF6D4AFF)),
            onPressed: _openExportDialog,
            icon: const Icon(Icons.upload, size: 16),
            label: const Text('Export'),
          ),
        ),
      ],
    );
  }

  // ==================== REAL FULL-BLEED VIDEO PREVIEW ====================
  Widget _buildPreviewCanvas() {
    final activeClips = _proj.clips.where((c) => _playhead >= c.start && _playhead < c.end).toList();
    List<TimelineClip> clipsFor(String type) => activeClips.where((c) => c.trackType == type).toList()
      ..sort((a, b) => a.start.compareTo(b.start));
    final aroll = clipsFor('aroll');
    final adj = clipsFor('adj');
    final broll = clipsFor('broll');
    final images = clipsFor('image');
    final texts = clipsFor('text');
    final ctrl = _vp;
    final videoClip = aroll.firstOrNull;
    final animation = videoClip == null
        ? const <String, double>{'scale': 1.0, 'opacity': 1.0, 'dx': 0.0, 'dy': 0.0, 'rotation': 0.0}
        : _previewAnimationValues(videoClip);

    return Container(
      width: double.infinity,
      color: Colors.black,
      child: Center(
        child: AspectRatio(
          aspectRatio: _aspectValue(_proj.aspectRatio),
          child: Container(
            color: Colors.black,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final canvasSize = Size(constraints.maxWidth, constraints.maxHeight);
                final letterboxRatio = activeClips
                        .map((clip) => clip.letterboxRatio)
                        .where((ratio) => ratio > 0)
                        .fold<double>(
                          0.0,
                          (current, ratio) => current > ratio ? current : ratio,
                        )
                        .clamp(0.0, 4.0)
                        .toDouble();
                final letterboxBars = <Widget>[];
                if (letterboxRatio > 0 && canvasSize.height > 0) {
                  final canvasRatio = canvasSize.width / canvasSize.height;
                  if (letterboxRatio > canvasRatio) {
                    final barHeight =
                        (canvasSize.height - canvasSize.width / letterboxRatio) / 2;
                    letterboxBars
                      ..add(Positioned(
                        left: 0,
                        top: 0,
                        right: 0,
                        height: barHeight,
                        child: const ColoredBox(color: Colors.black),
                      ))
                      ..add(Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: barHeight,
                        child: const ColoredBox(color: Colors.black),
                      ));
                  } else {
                    final barWidth =
                        (canvasSize.width - canvasSize.height * letterboxRatio) / 2;
                    letterboxBars
                      ..add(Positioned(
                        left: 0,
                        top: 0,
                        bottom: 0,
                        width: barWidth,
                        child: const ColoredBox(color: Colors.black),
                      ))
                      ..add(Positioned(
                        top: 0,
                        right: 0,
                        bottom: 0,
                        width: barWidth,
                        child: const ColoredBox(color: Colors.black),
                      ));
                  }
                }
                final videoLayers = <Widget>[
                  const Positioned.fill(child: ColoredBox(color: Colors.black)),
                ];
                if (ctrl != null && ctrl.value.isInitialized && videoClip != null) {
                  videoLayers.add(
                    FractionalTranslation(
                      translation: Offset(
                        videoClip.posX + animation['dx']!,
                        videoClip.posY + animation['dy']!,
                      ),
                      child: Transform.rotate(
                        angle: animation['rotation']!,
                        child: Transform.scale(
                          scale: animation['scale']!,
                          child: Opacity(
                            opacity: animation['opacity']!,
                            child: _filterPreviewVideo(
                              _coverVideoFrame(ctrl),
                              videoClip,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                } else if (images.isNotEmpty &&
                    File(images.first.mediaUri).existsSync()) {
                  final imageClip = images.first;
                  final imageAnimation = _previewAnimationValues(imageClip);
                  videoLayers.add(
                    Positioned.fill(
                      child: Transform.translate(
                        offset: Offset(
                          canvasSize.width * (imageClip.posX + imageAnimation['dx']!),
                          canvasSize.height * (imageClip.posY + imageAnimation['dy']!),
                        ),
                        child: Transform.scale(
                          scale: imageAnimation['scale']!,
                          child: Opacity(
                            opacity: imageAnimation['opacity']!,
                            child: _filterPreviewVideo(
                              Image.file(
                                File(imageClip.mediaUri),
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) =>
                                    const ColoredBox(color: Colors.black),
                              ),
                              imageClip,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                } else if (aroll.isNotEmpty) {
                  videoLayers.add(
                    Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.movie_outlined, size: 36, color: Colors.white30),
                          const SizedBox(height: 6),
                          Text(
                            aroll.first.label,
                            style: const TextStyle(fontSize: 12, color: Colors.white54),
                          ),
                        ],
                      ),
                    ),
                  );
                } else if (broll.isEmpty) {
                  videoLayers.add(
                    const Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.add_to_photos_outlined, size: 36, color: Colors.white30),
                          SizedBox(height: 6),
                          Text(
                            'Tap + on timeline to add video',
                            style: TextStyle(fontSize: 12, color: Colors.white54),
                          ),
                        ],
                      ),
                    ),
                  );
                }
                videoLayers.addAll(broll.map((clip) => _buildBrollPreview(clip, canvasSize)));
                Widget videoComposition = Stack(
                  fit: StackFit.expand,
                  children: videoLayers,
                );
                for (final adjustment in adj) {
                  videoComposition = _applyGradePreview(
                    adjustment,
                    videoComposition,
                    effectOpacity: adjustment.opacity,
                  );
                }
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    Positioned.fill(child: videoComposition),
                    ...letterboxBars,
                    ...texts.map((clip) {
                      final text = clip.textContent.isEmpty ? clip.label : clip.textContent;
                      final fontSize = canvasSize.height *
                          clip.fontSizeRatio.clamp(0.005, 0.5).toDouble();
                      final styleIndex =
                          ((int.tryParse(clip.textStyleId.split('_').last) ?? 1) - 1).clamp(0, 104).toInt();
                      final styleSlot = styleIndex % 25;
                      final styleCategory = styleSlot ~/ 5;
                      const colors = <Color>[
                        Color(0xFFFFFFFF),
                        Color(0xFFFFD54F),
                        Color(0xFF00E5FF),
                        Color(0xFFFF4081),
                        Color(0xFF69F0AE),
                        Color(0xFFFF6E40),
                        Color(0xFFB388FF),
                        Color(0xFFFF5252),
                        Color(0xFF40C4FF),
                        Color(0xFFEEFF41),
                      ];
                      final styleColor = colors[(styleSlot + styleIndex ~/ 25) % colors.length];
                      final color = styleCategory == 4 ? Colors.white : styleColor;
                      final fontIndex = int.tryParse(clip.fontId.split('_').last) ?? 1;
                      final fontFamily = switch (fontIndex) {
                        >= 36 && <= 51 => 'serif',
                        >= 68 && <= 83 => 'casual',
                        >= 84 && <= 103 => 'monospace',
                        _ => 'sans-serif',
                      };
                      final uppercase = styleCategory == 0 || styleCategory == 4;
                      final bold = (fontIndex >= 19 && fontIndex <= 35) ||
                          styleCategory == 0 ||
                          styleCategory == 4;
                      final backgroundColor = styleCategory == 2
                          ? const Color(0x88000000)
                          : styleCategory == 4
                              ? styleColor.withValues(alpha: 0.85)
                              : Colors.black.withValues(alpha: 0.65);
                      final animation = _previewAnimationValues(clip);
                      final displayText = uppercase ? text.toUpperCase() : text;
                      final textStyle = TextStyle(
                        color: color,
                        fontFamily: fontFamily,
                        fontWeight: bold ? FontWeight.w700 : FontWeight.normal,
                        fontSize: fontSize,
                        letterSpacing: fontSize * (styleCategory == 3 ? 0.06 : 0.016),
                        shadows: styleCategory == 1
                            ? [
                                Shadow(
                                  color: styleColor,
                                  blurRadius: fontSize * 0.22,
                                ),
                              ]
                            : null,
                      );
                      Widget caption = Text(displayText, textAlign: TextAlign.center, style: textStyle);
                      if (styleCategory == 0 || styleCategory == 2) {
                        caption = Stack(
                          alignment: Alignment.center,
                          children: [
                            Text(
                              displayText,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                foreground: Paint()
                                  ..color = Colors.black
                                  ..style = PaintingStyle.stroke
                                  ..strokeWidth = fontSize * 0.12,
                                fontFamily: fontFamily,
                                fontWeight: bold ? FontWeight.w700 : FontWeight.normal,
                                fontSize: fontSize,
                                letterSpacing: fontSize * (styleCategory == 3 ? 0.06 : 0.016),
                              ),
                            ),
                            Text(displayText, textAlign: TextAlign.center, style: textStyle),
                          ],
                        );
                      }
                      final textWidget = Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: fontSize * (10 / 14),
                          vertical: fontSize * (4 / 14),
                        ),
                        decoration: BoxDecoration(
                          color: backgroundColor,
                          borderRadius: BorderRadius.circular(fontSize * (6 / 14)),
                        ),
                        child: caption,
                      );
                      return Align(
                        alignment: Alignment(
                          clip.textX.clamp(0.0, 1.0).toDouble() * 2 - 1,
                          clip.textY.clamp(0.0, 1.0).toDouble() * 2 - 1,
                        ),
                        child: Transform.translate(
                          offset: Offset(
                            canvasSize.width * animation['dx']!,
                            canvasSize.height * animation['dy']!,
                          ),
                          child: Transform.rotate(
                            angle: animation['rotation']!,
                            child: Transform.scale(
                              scale: animation['scale']!,
                              child: Opacity(
                                opacity: animation['opacity']!,
                                child: textWidget,
                              ),
                            ),
                          ),
                        ),
                      );
                    }),
                    if (Platform.isAndroid)
                      ...activeClips
                          .where((clip) => clip.htmlCode.trim().isNotEmpty)
                          .map((clip) => Positioned.fill(
                                child: IgnorePointer(
                                  ignoring: clip.id != _selectedClipId,
                                  child: Transform.translate(
                                    offset: Offset(
                                      canvasSize.width * clip.posX,
                                      canvasSize.height * clip.posY,
                                    ),
                                    child: Transform.rotate(
                                      angle: clip.rotation,
                                      child: Transform.scale(
                                        scale: clip.scale,
                                        child: DynamicWebViewOverlay(
                                          key: ValueKey('dynamic-overlay-${clip.id}'),
                                          htmlCode: clip.htmlCode,
                                          time: (_playhead - clip.start)
                                              .clamp(0.0, clip.end - clip.start)
                                              .toDouble(),
                                          params: _resolvedParams(clip),
                                          selected: clip.id == _selectedClipId,
                                          onTransform: clip.id == _selectedClipId
                                              ? (delta) => _updateOverlayTransform(clip, delta)
                                              : null,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              )),
                    if (Platform.isAndroid)
                      Positioned(
                        key: const ValueKey('sfx-render-host-position'),
                        left: 0,
                        top: 0,
                        width: 1,
                        height: 1,
                        child: SfxRenderHost(
                          key: const ValueKey('sfx-render-host'),
                          renderer: _sfxRenderer,
                        ),
                      ),
                    if (!Platform.isAndroid &&
                        activeClips.any((clip) => clip.htmlCode.trim().isNotEmpty))
                      Positioned(
                        left: 8,
                        bottom: 8,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.72),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                              child: Text(
                                'Dynamic HTML preview is Android-only',
                                style: TextStyle(fontSize: 10, color: Colors.white70),
                              ),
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
      ),
    );
  }

  void _updateOverlayTransform(
    TimelineClip clip,
    OverlayTransformDelta delta,
  ) {
    if (!mounted ||
        !delta.dx.isFinite ||
        !delta.dy.isFinite ||
        !delta.scale.isFinite ||
        !delta.rotation.isFinite) {
      return;
    }
    setState(() {
      clip.posX += delta.dx;
      clip.posY += delta.dy;
      clip.scale = (clip.scale * delta.scale).clamp(0.05, 5.0).toDouble();
      clip.rotation += delta.rotation;
    });
    _overlaySaveTimer?.cancel();
    _overlaySaveTimer = Timer(const Duration(milliseconds: 300), _saveProject);
  }

  Map<String, dynamic> _resolvedParams(TimelineClip clip) {
    final rawDefinitions = clip.paramsSchema['properties'] is Map
        ? Map<String, dynamic>.from(clip.paramsSchema['properties'] as Map)
        : clip.paramsSchema;
    final defaults = <String, dynamic>{
      for (final entry in rawDefinitions.entries)
        if (entry.value is Map &&
            (entry.value as Map).containsKey('default'))
          entry.key: (entry.value as Map)['default'],
    };
    return {...defaults, ...clip.paramsValues};
  }

  /// Control Bar strictly BELOW preview with Frame Step (-1f / +1f)
  Widget _buildTransportBar() {
    final total = math.max(10.0, _proj.durationSec).toDouble();
    final sel = _selectedClip;
    return Container(
      height: 42,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: const BoxDecoration(
        color: Color(0xFF10131A),
        border: Border(
          top: BorderSide(color: Color(0xFF1D2230)),
          bottom: BorderSide(color: Color(0xFF1D2230)),
        ),
      ),
      child: Row(
        children: [
          Text(
            '${_fmtTime(_playhead)} / ${_fmtTime(total)}',
            style: const TextStyle(fontSize: 11, color: Colors.white70, fontFeatures: [FontFeature.tabularFigures()]),
          ),
          const Spacer(),
          IconButton(
            tooltip: 'Previous Frame (-1f)',
            icon: const Icon(Icons.skip_previous_rounded, color: Colors.white, size: 20),
            onPressed: () => _stepFrame(-1),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 36),
          ),
          IconButton(
            tooltip: _playing ? 'Pause' : 'Play',
            icon: Icon(_playing ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white, size: 26),
            onPressed: _togglePlay,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 34, minHeight: 36),
          ),
          IconButton(
            tooltip: 'Next Frame (+1f)',
            icon: const Icon(Icons.skip_next_rounded, color: Colors.white, size: 20),
            onPressed: () => _stepFrame(1),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 36),
          ),
          const Spacer(),
          IconButton(
            tooltip: 'Undo',
            icon: Icon(Icons.undo_rounded, size: 19, color: _undoStack.isEmpty ? Colors.white24 : Colors.white),
            onPressed: _undoStack.isEmpty ? null : _undo,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 36),
          ),
          IconButton(
            tooltip: 'Redo',
            icon: Icon(Icons.redo_rounded, size: 19, color: _redoStack.isEmpty ? Colors.white24 : Colors.white),
            onPressed: _redoStack.isEmpty ? null : _redo,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 36),
          ),
          IconButton(
            tooltip: 'Split',
            icon: const Icon(Icons.content_cut_rounded, size: 18, color: Colors.white70),
            onPressed: _splitAtPlayhead,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 36),
          ),
          IconButton(
            tooltip: 'Mute Clip',
            icon: Icon((sel?.muted ?? false) ? Icons.volume_off_rounded : Icons.volume_up_rounded, size: 18, color: Colors.white70),
            onPressed: sel == null
                ? null
                : () {
                    setState(() => sel.muted = !sel.muted);
                    _seekVideoPlayer(_playhead);
                    _saveProject();
                  },
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 36),
          ),
          IconButton(
            tooltip: 'Fullscreen',
            icon: Icon(_fullscreenPreview ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded, size: 20, color: Colors.white),
            onPressed: () => setState(() => _fullscreenPreview = !_fullscreenPreview),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 36),
          ),
        ],
      ),
    );
  }

  // ==================== MOBILE CAPCUT LAYOUT ====================
  Widget _buildMobileCapCutLayout() {
    final sheetOpen = _mobileSheet != 'none';
    final compactSheet = _mobileSheet == 'animation' ||
        _mobileSheet == 'transitions' ||
        _mobileSheet == 'ratio' ||
        _mobileSheet == 'edit';
    return Column(
      children: [
        Expanded(flex: sheetOpen ? 36 : 46, child: _buildPreviewCanvas()),
        _buildTransportBar(),
        Expanded(flex: sheetOpen ? 26 : 42, child: _buildCapCutTimeline()),
        if (sheetOpen) _buildMobileToolSheet(compactSheet ? 168 : 225),
        _buildMobileBottomDock(),
      ],
    );
  }

  Widget _buildMobileBottomDock() {
    final items = [
      ('edit', Icons.content_cut_rounded, 'Edit'),
      ('audio', Icons.music_note_rounded, 'Audio'),
      ('text', Icons.text_fields_rounded, 'Text'),
      ('overlay', Icons.layers_rounded, 'Overlay'),
      ('effects', Icons.auto_fix_high_rounded, 'Effects'),
      ('animation', Icons.animation_rounded, 'Animation'),
      ('transitions', Icons.compare_rounded, 'Transitions'),
      ('luts', Icons.filter_vintage_rounded, 'Filters/LUT'),
      ('ratio', Icons.aspect_ratio_rounded, 'Ratio'),
      ('ai', Icons.auto_awesome_rounded, 'AI Studio'),
    ];
    return Container(
      height: 58,
      decoration: const BoxDecoration(
        color: Color(0xFF0E1016),
        border: Border(top: BorderSide(color: Color(0xFF1F2433))),
      ),
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        itemCount: items.length,
        itemBuilder: (_, i) {
          final (key, icon, label) = items[i];
          final active = _mobileSheet == key;
          return InkWell(
            onTap: () {
              if (key == 'overlay') {
                _importMedia('broll');
                return;
              }
              setState(() => _mobileSheet = active ? 'none' : key);
            },
            child: Container(
              width: 64,
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 20, color: active ? const Color(0xFFA78BFA) : Colors.white70),
                  const SizedBox(height: 3),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10,
                      color: active ? const Color(0xFFA78BFA) : Colors.white60,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildMobileToolSheet(double height) {
    return Container(
      height: height,
      decoration: const BoxDecoration(
        color: Color(0xFF131620),
        border: Border(top: BorderSide(color: Color(0xFF282E40))),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            child: Row(
              children: [
                Text(_sheetTitle(_mobileSheet), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                const Spacer(),
                if (_mobileSheet == 'animation' || _mobileSheet == 'luts' || _mobileSheet == 'effects' || _mobileSheet == 'edit')
                  _buildApplyModeToggle(),
                const SizedBox(width: 6),
                InkWell(
                  onTap: () => setState(() => _mobileSheet = 'none'),
                  child: const Icon(Icons.keyboard_arrow_down_rounded, color: Colors.white70, size: 20),
                ),
              ],
            ),
          ),
          Expanded(child: _buildToolPanelBody(_mobileSheet)),
        ],
      ),
    );
  }

  String _sheetTitle(String k) {
    switch (k) {
      case 'edit':
        return 'Edit Clip';
      case 'audio':
        return 'Audio Library • Play to Preview';
      case 'text':
        return 'Text, Fonts (103) & Styles (105)';
      case 'effects':
        return 'Video Effects & Adjust';
      case 'animation':
        return 'Animation (108)';
      case 'transitions':
        return 'Transitions (112)';
      case 'ratio':
        return 'Aspect Ratio';
      case 'luts':
        return 'Filters, LUTs & Plugins';
      case 'ai':
        return 'AI Studio • Unified Timeline';
      default:
        return '';
    }
  }

  Widget _buildApplyModeToggle() {
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: const Color(0xFF0B0D12),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF2B3142)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _togglePill('Direct Clip', !_applyToAdjLayer, () => setState(() => _applyToAdjLayer = false)),
          _togglePill('+ Adj Layer', _applyToAdjLayer, () => setState(() => _applyToAdjLayer = true)),
        ],
      ),
    );
  }

  Widget _togglePill(String label, bool active, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: active ? const Color(0xFF6D4AFF) : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          label,
          style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: active ? Colors.white : Colors.white54),
        ),
      ),
    );
  }

  // ==================== DESKTOP PREMIERE WORKSPACE ====================
  Widget _buildDesktopWorkspace() {
    return LayoutBuilder(
      builder: (ctx, box) {
        final totalH = box.maxHeight;
        final topH = totalH * (1.0 - _activeLayout.timelineHeightRatio);
        final tlH = totalH * _activeLayout.timelineHeightRatio;
        final leftW = box.maxWidth * _activeLayout.leftPanelRatio;
        final rightW = box.maxWidth * _activeLayout.rightPanelRatio;
        final centerW =
            math.max(240.0, box.maxWidth - leftW - rightW - 12).toDouble();

        return Column(
          children: [
            SizedBox(
              height: topH - 6,
              child: Row(
                children: [
                  SizedBox(width: leftW, child: _buildDesktopLeftPanel()),
                  _buildVerticalSplitter((dx) {
                    setState(() {
                      _activeLayout = _activeLayout.copyWith(
                        leftPanelRatio: (_activeLayout.leftPanelRatio + dx / box.maxWidth).clamp(0.16, 0.38).toDouble(),
                      );
                    });
                  }),
                  SizedBox(
                    width: centerW,
                    child: Column(
                      children: [
                        Expanded(child: _buildPreviewCanvas()),
                        _buildTransportBar(),
                      ],
                    ),
                  ),
                  _buildVerticalSplitter((dx) {
                    setState(() {
                      _activeLayout = _activeLayout.copyWith(
                        rightPanelRatio: (_activeLayout.rightPanelRatio - dx / box.maxWidth).clamp(0.16, 0.36).toDouble(),
                      );
                    });
                  }),
                  SizedBox(width: rightW, child: _buildDesktopInspector()),
                ],
              ),
            ),
            _buildHorizontalSplitter((dy) {
              setState(() {
                _activeLayout = _activeLayout.copyWith(
                  timelineHeightRatio: (_activeLayout.timelineHeightRatio - dy / totalH).clamp(0.22, 0.55).toDouble(),
                );
              });
            }),
            SizedBox(height: tlH, child: _buildCapCutTimeline()),
          ],
        );
      },
    );
  }

  Widget _buildVerticalSplitter(void Function(double dx) onDrag) {
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      child: GestureDetector(
        onHorizontalDragUpdate: (d) => onDrag(d.delta.dx),
        child: Container(width: 6, color: const Color(0xFF1A1E29)),
      ),
    );
  }

  Widget _buildHorizontalSplitter(void Function(double dy) onDrag) {
    return MouseRegion(
      cursor: SystemMouseCursors.resizeRow,
      child: GestureDetector(
        onVerticalDragUpdate: (d) => onDrag(d.delta.dy),
        child: Container(height: 6, color: const Color(0xFF1A1E29)),
      ),
    );
  }

  Widget _buildDesktopLeftPanel() {
    const tabs = ['Media', 'Transitions', 'Animations', 'Audio/SFX', 'Text/Fonts', 'Plugins', 'AI Studio'];
    const keys = ['media', 'transitions', 'animation', 'audio', 'text', 'luts', 'ai'];
    return Container(
      color: const Color(0xFF12151E),
      child: Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: List.generate(tabs.length, (i) {
                final sel = _desktopLeftTab == i;
                return InkWell(
                  onTap: () => setState(() => _desktopLeftTab = i),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(color: sel ? const Color(0xFF6D4AFF) : Colors.transparent, width: 2),
                      ),
                    ),
                    child: Text(
                      tabs[i],
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: sel ? Colors.white : Colors.white54),
                    ),
                  ),
                );
              }),
            ),
          ),
          Expanded(
            child: keys[_desktopLeftTab] == 'media'
                ? Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        FilledButton.icon(onPressed: () => _importMedia('aroll'), icon: const Icon(Icons.add), label: const Text('Import A-Roll')),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(onPressed: () => _importMedia('broll'), icon: const Icon(Icons.layers), label: const Text('Import B-Roll')),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(onPressed: () => _importMedia('bgm'), icon: const Icon(Icons.music_note), label: const Text('Import Audio')),
                      ],
                    ),
                  )
                : _buildToolPanelBody(keys[_desktopLeftTab]),
          ),
        ],
      ),
    );
  }

  Widget _buildDesktopInspector() {
    return Container(
      color: const Color(0xFF12151E),
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text('Inspector', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
              const Spacer(),
              _buildApplyModeToggle(),
            ],
          ),
          const Divider(color: Color(0xFF232838)),
          Expanded(child: _buildToolPanelBody('edit')),
        ],
      ),
    );
  }

  // ==================== SHARED TOOL PANEL BODIES ====================
  Widget _buildToolPanelBody(String key) {
    switch (key) {
      case 'transitions':
        return _buildTransitionsPanel();
      case 'animation':
        return _buildAnimationsPanel();
      case 'audio':
        return _buildAudioPanel();
      case 'text':
        return _buildTextPanel();
      case 'ratio':
        return _buildRatioPanel();
      case 'luts':
      case 'effects':
        return _buildLutsPluginsPanel();
      case 'ai':
        return _buildAiStudioPanel();
      case 'edit':
      default:
        return _buildEditPanel();
    }
  }

  Widget _buildTransitionsPanel() {
    final filtered = _trCategory == 'All'
        ? TransitionsCatalog.all
        : TransitionsCatalog.all.where((t) => t.category == _trCategory).toList();
    final sel = _selectedClip;
    return Column(
      children: [
        SizedBox(
          height: 30,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            children: TransitionsCatalog.categories.map((cat) {
              return Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(cat, style: const TextStyle(fontSize: 10)),
                  selected: _trCategory == cat,
                  onSelected: (_) => setState(() => _trCategory = cat),
                ),
              );
            }).toList(),
          ),
        ),
        Expanded(
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(8),
            itemCount: filtered.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, i) {
              final tr = filtered[i];
              return LiveTransitionCard(
                preset: tr,
                selected: sel?.transition == tr.shaderKey,
                onTap: () {
                  _pushUndo();
                  final target = _ensureTargetClipOrAdjLayer();
                  setState(() => target.transition = tr.shaderKey);
                  _saveProject();
                },
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildAnimationsPanel() {
    final filtered = AnimationsCatalog.all
        .where((a) => a.phase == _animPhase && (_animCategory == 'All' || a.category == _animCategory))
        .toList();
    final target = _selectedClip;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              _phaseTab('In', AnimationPhase.inAnim),
              _phaseTab('Out', AnimationPhase.outAnim),
              _phaseTab('Combo', AnimationPhase.combo),
              const Spacer(),
              Text('Dur: ${(target?.animDuration ?? 0.5).toStringAsFixed(1)}s', style: const TextStyle(fontSize: 10, color: Colors.white60)),
            ],
          ),
        ),
        Expanded(
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            itemCount: filtered.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, i) {
              final a = filtered[i];
              final isSel = (a.phase == AnimationPhase.inAnim && target?.inAnimation == a.curveKey) ||
                  (a.phase == AnimationPhase.outAnim && target?.outAnimation == a.curveKey) ||
                  (a.phase == AnimationPhase.combo && target?.comboAnimation == a.curveKey);
              return LiveClipAnimCard(
                preset: a,
                selected: isSel,
                onTap: () {
                  _pushUndo();
                  final t = _ensureTargetClipOrAdjLayer();
                  setState(() {
                    if (a.phase == AnimationPhase.inAnim) t.inAnimation = a.curveKey;
                    if (a.phase == AnimationPhase.outAnim) t.outAnimation = a.curveKey;
                    if (a.phase == AnimationPhase.combo) t.comboAnimation = a.curveKey;
                  });
                  _saveProject();
                },
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _phaseTab(String label, AnimationPhase phase) {
    final active = _animPhase == phase;
    return InkWell(
      onTap: () => setState(() => _animPhase = phase),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
        child: Text(
          label,
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: active ? const Color(0xFFA78BFA) : Colors.white54),
        ),
      ),
    );
  }

  Widget _buildAudioPanel() {
    final cats = _audioIsSfx ? AudioCatalog.sfxCategories : AudioCatalog.musicCategories;
    final all = _audioIsSfx ? AudioCatalog.sfx : AudioCatalog.music;
    final items = all.where((e) => _audioCategory == 'All' || e.category == _audioCategory).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              ChoiceChip(
                label: const Text('Music (104)', style: TextStyle(fontSize: 10)),
                selected: !_audioIsSfx,
                onSelected: (_) => setState(() {
                  _audioIsSfx = false;
                  _audioCategory = 'All';
                }),
              ),
              const SizedBox(width: 6),
              ChoiceChip(
                label: const Text('SFX (104)', style: TextStyle(fontSize: 10)),
                selected: _audioIsSfx,
                onSelected: (_) => setState(() {
                  _audioIsSfx = true;
                  _audioCategory = 'All';
                }),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: () => _importMedia(_audioIsSfx ? 'sfx' : 'bgm'),
                icon: const Icon(Icons.upload_file, size: 15),
                label: const Text('Upload', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 28,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            children: cats.map((c) {
              return Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(c, style: const TextStyle(fontSize: 10)),
                  selected: _audioCategory == c,
                  onSelected: (_) => setState(() => _audioCategory = c),
                ),
              );
            }).toList(),
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            itemCount: items.length,
            itemBuilder: (_, i) {
              final item = items[i];
              final isPlayingThis = _previewingAudioId == item.id;
              return ListTile(
                dense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                leading: InkWell(
                  onTap: () => _toggleAudioPreview(item),
                  child: CircleAvatar(
                    radius: 15,
                    backgroundColor: isPlayingThis ? const Color(0xFF6D4AFF) : const Color(0xFF222838),
                    child: Icon(
                      isPlayingThis ? Icons.stop_rounded : Icons.play_arrow_rounded,
                      color: Colors.white,
                      size: 18,
                    ),
                  ),
                ),
                title: Text(item.title, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                subtitle: Text('${item.category} • ${item.durationSec}s • Royalty-Free', style: const TextStyle(fontSize: 10, color: Colors.white54)),
                trailing: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF6D4AFF),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
                    minimumSize: const Size(52, 28),
                  ),
                  onPressed: () => _addAudioLibraryItem(item),
                  child: const Text('+ Use', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildTextPanel() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              ChoiceChip(label: const Text('Fonts (103)', style: TextStyle(fontSize: 10)), selected: _textTab == 0, onSelected: (_) => setState(() => _textTab = 0)),
              const SizedBox(width: 6),
              ChoiceChip(label: const Text('Styles (105)', style: TextStyle(fontSize: 10)), selected: _textTab == 1, onSelected: (_) => setState(() => _textTab = 1)),
              const SizedBox(width: 6),
              ChoiceChip(label: const Text('Anim (105)', style: TextStyle(fontSize: 10)), selected: _textTab == 2, onSelected: (_) => setState(() => _textTab = 2)),
              const Spacer(),
              TextButton.icon(
                onPressed: () => _addTextClip(text: 'Sample Text'),
                icon: const Icon(Icons.add, size: 15),
                label: const Text('Add', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
        ),
        if (_textTab == 0)
          Expanded(
            child: Column(
              children: [
                SizedBox(
                  height: 26,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    children: TextCatalog.fontCategories.map((c) {
                      return Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(c, style: const TextStyle(fontSize: 10)),
                          selected: _fontCategory == c,
                          onSelected: (_) => setState(() => _fontCategory = c),
                        ),
                      );
                    }).toList(),
                  ),
                ),
                Expanded(
                  child: GridView.builder(
                    padding: const EdgeInsets.all(8),
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      mainAxisSpacing: 6,
                      crossAxisSpacing: 6,
                      childAspectRatio: 2.3,
                    ),
                    itemCount: TextCatalog.fonts.where((f) => _fontCategory == 'All' || f.category == _fontCategory).length,
                    itemBuilder: (_, i) {
                      final list = TextCatalog.fonts.where((f) => _fontCategory == 'All' || f.category == _fontCategory).toList();
                      final f = list[i];
                      return InkWell(
                        onTap: () {
                          final sel = _selectedClip;
                          if (sel != null && sel.trackType == 'text') {
                            setState(() => sel.fontId = f.id);
                            _saveProject();
                          } else {
                            _addTextClip(text: f.name);
                          }
                        },
                        child: Container(
                          alignment: Alignment.center,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1A1E2A),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: const Color(0xFF282E40)),
                          ),
                          child: Text(
                            f.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontFamily: f.fontFamily, fontWeight: f.weight, fontSize: 11),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        if (_textTab == 1)
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.all(8),
              itemCount: TextCatalog.styles.where((s) => _styleCategory == 'All' || s.category == _styleCategory).length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, i) {
                final list = TextCatalog.styles.where((s) => _styleCategory == 'All' || s.category == _styleCategory).toList();
                final s = list[i];
                return InkWell(
                  onTap: () {
                    final sel = _selectedClip;
                    if (sel != null && sel.trackType == 'text') {
                      setState(() => sel.textStyleId = s.id);
                      _saveProject();
                    } else {
                      _addTextClip(text: s.name);
                    }
                  },
                  child: Container(
                    width: 110,
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0E1118),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFF282E40)),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                          decoration: BoxDecoration(color: s.backgroundColor, borderRadius: BorderRadius.circular(5)),
                          child: Text(
                            s.uppercase ? 'STYLE' : 'Style',
                            style: TextStyle(
                              color: s.textColor,
                              fontWeight: FontWeight.w800,
                              letterSpacing: s.letterSpacing,
                              shadows: s.glowColor != null ? [Shadow(color: s.glowColor!, blurRadius: 10)] : null,
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 10, color: Colors.white60)),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        if (_textTab == 2)
          Expanded(
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: ['In', 'Out', 'Loop'].map((p) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: ChoiceChip(
                        label: Text(p, style: const TextStyle(fontSize: 10)),
                        selected: _textAnimPhase == p,
                        onSelected: (_) => setState(() => _textAnimPhase = p),
                      ),
                    );
                  }).toList(),
                ),
                Expanded(
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.all(8),
                    itemCount: TextCatalog.animations.where((a) => a.phase == _textAnimPhase).length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (_, i) {
                      final list = TextCatalog.animations.where((a) => a.phase == _textAnimPhase).toList();
                      final a = list[i];
                      return LiveTextAnimCard(
                        preset: a,
                        selected: _selectedClip?.textAnimId == a.id,
                        onTap: () {
                          final sel = _selectedClip;
                          if (sel != null && sel.trackType == 'text') {
                            setState(() => sel.textAnimId = a.id);
                            _saveProject();
                          } else {
                            _addTextClip(text: a.name);
                          }
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildRatioPanel() {
    const ratios = ['16:9', '9:16', '1:1', '4:5', '21:9'];
    return Center(
      child: Wrap(
        spacing: 10,
        runSpacing: 10,
        children: ratios.map((r) {
          final sel = _proj.aspectRatio == r;
          return ChoiceChip(
            label: Text(r, style: const TextStyle(fontWeight: FontWeight.w700)),
            selected: sel,
            onSelected: (_) {
              setState(() => _proj.aspectRatio = r);
              _saveProject();
            },
          );
        }).toList(),
      ),
    );
  }

  Widget _buildLutsPluginsPanel() {
    return ListView(
      padding: const EdgeInsets.all(10),
      children: [
        Row(
          children: [
            const Text('LUTs, Shaders & Plugins', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
            const Spacer(),
            TextButton.icon(onPressed: _importPluginFile, icon: const Icon(Icons.add, size: 16), label: const Text('Import .cube/.ofx/.vst3', style: TextStyle(fontSize: 11))),
          ],
        ),
        ..._plugins.map((p) => ListTile(
              dense: true,
              leading: Icon(p.desktopOnly ? Icons.desktop_windows : Icons.auto_fix_high, size: 18, color: const Color(0xFFA78BFA)),
              title: Text(p.name, style: const TextStyle(fontSize: 12)),
              subtitle: Text(p.kind.name, style: const TextStyle(fontSize: 10, color: Colors.white54)),
              trailing: TextButton(
                onPressed: () {
                  _pushUndo();
                  final target = _ensureTargetClipOrAdjLayer();
                  setState(() => target.lutPath = p.path);
                  _saveProject();
                },
                child: Text(_applyToAdjLayer ? '+ Adj Layer' : 'Apply'),
              ),
            )),
      ],
    );
  }

  /// Exact Old-App 2-Step Gemini AI Studio
  Widget _buildAiStudioPanel() {
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      children: [
        const Text('1. Gemini Master Prompt', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFFA78BFA))),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: DropdownButtonFormField<String>(
                value: _aiVideoType,
                isDense: true,
                decoration: const InputDecoration(
                  filled: true,
                  fillColor: Color(0xFF0E1016),
                  contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  border: OutlineInputBorder(),
                ),
                items: const [
                  DropdownMenuItem(value: 'Explainer / Educational', child: Text('Explainer / Educational', style: TextStyle(fontSize: 11))),
                  DropdownMenuItem(value: 'Real Estate / Office Tour', child: Text('Real Estate / Office Tour', style: TextStyle(fontSize: 11))),
                  DropdownMenuItem(value: 'Product Showcase', child: Text('Product Showcase', style: TextStyle(fontSize: 11))),
                  DropdownMenuItem(value: 'Cinematic Montage', child: Text('Cinematic Montage', style: TextStyle(fontSize: 11))),
                  DropdownMenuItem(value: 'Image Slideshow / Photo-to-Video', child: Text('Image Slideshow / Photo-to-Video', style: TextStyle(fontSize: 11))),
                  DropdownMenuItem(value: 'Custom', child: Text('Custom', style: TextStyle(fontSize: 11))),
                ],
                onChanged: (value) {
                  setState(() {
                    _aiVideoType = value ?? _aiVideoType;
                    _proj.aiVideoType = _aiVideoType;
                  });
                  _saveProject();
                },
              ),
            ),
            const SizedBox(width: 8),
            Row(
              children: [
                const Text('B-Roll+Split', style: TextStyle(fontSize: 10, color: Colors.white70)),
                Switch(value: _aiBrollSplit, onChanged: (v) => setState(() => _aiBrollSplit = v)),
              ],
            ),
            FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFF6D4AFF), padding: const EdgeInsets.symmetric(horizontal: 10)),
              onPressed: _copyGeminiMasterPrompt,
              icon: const Icon(Icons.copy, size: 14),
              label: const Text('Copy Prompt', style: TextStyle(fontSize: 11)),
            ),
          ],
        ),
        const SizedBox(height: 6),
        TextField(
          controller: _aiScriptCtrl,
          style: const TextStyle(fontSize: 11),
          decoration: const InputDecoration(
            hintText: 'Video Script (optional — corrects AI word spellings)...',
            isDense: true,
            filled: true,
            fillColor: Color(0xFF0E1016),
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 6),
        TextField(
          controller: _aiCustomNoteCtrl,
          style: const TextStyle(fontSize: 11),
          decoration: const InputDecoration(
            hintText: 'Custom note / creative direction (optional)...',
            isDense: true,
            filled: true,
            fillColor: Color(0xFF0E1016),
            border: OutlineInputBorder(),
          ),
          onChanged: (value) {
            _proj.aiCustomNote = value;
          },
        ),
        const SizedBox(height: 10),
        const Text('2. Gemini JSON Recipe', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF38BDF8))),
        const SizedBox(height: 6),
        TextField(
          controller: _aiJsonCtrl,
          maxLines: 2,
          style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
          decoration: const InputDecoration(
            hintText: 'Gemini se mila JSON yahan paste karein...',
            isDense: true,
            filled: true,
            fillColor: Color(0xFF0E1016),
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            OutlinedButton(onPressed: _copyContinuePrompt, child: const Text('+ Continue', style: TextStyle(fontSize: 11))),
            OutlinedButton(onPressed: _copyBrollListFromJson, child: const Text('Copy JSON', style: TextStyle(fontSize: 11))),
            OutlinedButton.icon(
              onPressed: _queueAiJsonParts,
              icon: const Icon(Icons.playlist_add, size: 15),
              label: const Text('Paste Queue', style: TextStyle(fontSize: 11)),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFF6D4AFF)),
              onPressed: _applyGeminiBlueprint,
              child: const Text('Apply Blueprint', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
            ),
            OutlinedButton.icon(
              onPressed: _hotSwapSelectedItem,
              icon: const Icon(Icons.swap_horiz, size: 15),
              label: const Text('Hot-swap selected', style: TextStyle(fontSize: 11)),
            ),
            OutlinedButton.icon(
              onPressed: _addBgmMoodSlot,
              icon: const Icon(Icons.music_note, size: 15),
              label: const Text('Add BGM mood slot', style: TextStyle(fontSize: 11)),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildEditPanel() {
    final target = _selectedClip;
    if (target == null) {
      return Center(
        child: FilledButton.icon(
          onPressed: () => _importMedia('aroll'),
          icon: const Icon(Icons.add),
          label: const Text('Add Video Clip'),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      children: [
        if (target.trackType == 'broll') _buildBrollLayoutPicker(target),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            ActionChip(
              avatar: const Icon(Icons.auto_awesome, size: 15),
              label: const Text('Regenerate with AI', style: TextStyle(fontSize: 11)),
              onPressed: _regenerateSelectedItem,
            ),
            if (target.trackType == 'broll')
              ActionChip(
                avatar: const Icon(Icons.video_library, size: 15),
                label: const Text('Replace / Bind B-Roll', style: TextStyle(fontSize: 11)),
                onPressed: _bindSelectedMedia,
              ),
            if (target.trackType == 'bgm')
              ActionChip(
                avatar: const Icon(Icons.library_music, size: 15),
                label: const Text('Assign / Replace Music', style: TextStyle(fontSize: 11)),
                onPressed: _bindSelectedMedia,
              ),
            if (target.paramsSchema.isNotEmpty)
              ActionChip(
                avatar: const Icon(Icons.tune, size: 15),
                label: const Text('Edit parameters', style: TextStyle(fontSize: 11)),
                onPressed: () => _showParameterInspector(target),
              ),
          ],
        ),
        if (target.trackType == 'bgm') ...[
          _buildSettingSlider(
            'Fade In',
            target.fadeIn.clamp(0.0, 30.0).toDouble(),
            0.0,
            30.0,
            (value) => target.fadeIn = value,
          ),
          _buildSettingSlider(
            'Fade Out',
            target.fadeOut.clamp(0.0, 30.0).toDouble(),
            0.0,
            30.0,
            (value) => target.fadeOut = value,
          ),
          _buildSettingSlider(
            'Crossfade',
            target.crossfadeSec.clamp(0.0, 20.0).toDouble(),
            0.0,
            20.0,
            (value) => target.crossfadeSec = value,
          ),
          _buildSettingSlider(
            'Ducking Level',
            target.duckingLevel.clamp(0.0, 1.0).toDouble(),
            0.0,
            1.0,
            (value) => target.duckingLevel = value,
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Auto-duck under dialogue', style: TextStyle(fontSize: 11)),
            value: target.duckingEnabled,
            onChanged: (value) {
              setState(() => target.duckingEnabled = value);
              _saveProject();
            },
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Loop track', style: TextStyle(fontSize: 11)),
            value: target.loop,
            onChanged: (value) {
              setState(() => target.loop = value);
              _saveProject();
            },
          ),
        ],
        if (target.trackType == 'text') ...[
          _buildSettingSlider(
            'Text X',
            target.textX.clamp(0.0, 1.0).toDouble(),
            0.0,
            1.0,
            (value) => target.textX = value,
          ),
          _buildSettingSlider(
            'Text Y',
            target.textY.clamp(0.0, 1.0).toDouble(),
            0.0,
            1.0,
            (value) => target.textY = value,
          ),
          _buildSettingSlider(
            'Text Size',
            target.fontSizeRatio.clamp(0.02, 0.15).toDouble(),
            0.02,
            0.15,
            (value) => target.fontSizeRatio = value,
          ),
        ],
        if (target.trackType == 'aroll' ||
            target.trackType == 'broll' ||
            target.trackType == 'image' ||
            target.trackType == 'adj') ...[
          const Padding(
            padding: EdgeInsets.only(top: 8, bottom: 2),
            child: Text(
              'Color',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
            ),
          ),
          _buildSettingSlider(
            'Brightness',
            target.brightness.clamp(-1.0, 1.0).toDouble(),
            -1.0,
            1.0,
            (value) => target.brightness = value,
          ),
          _buildSettingSlider(
            'Contrast',
            target.contrast.clamp(0.0, 3.0).toDouble(),
            0.0,
            3.0,
            (value) => target.contrast = value,
          ),
          _buildSettingSlider(
            'Saturation',
            target.saturation.clamp(0.0, 3.0).toDouble(),
            0.0,
            3.0,
            (value) => target.saturation = value,
          ),
          _buildSettingSlider(
            'Warmth',
            target.warmth.clamp(-1.0, 1.0).toDouble(),
            -1.0,
            1.0,
            (value) => target.warmth = value,
          ),
          _buildSettingSlider(
            'Vignette',
            target.vignette.clamp(0.0, 1.0).toDouble(),
            0.0,
            1.0,
            (value) => target.vignette = value,
          ),
          _buildSettingSlider(
            'Letterbox ratio',
            target.letterboxRatio.clamp(0.0, 2.39).toDouble(),
            0.0,
            2.39,
            (value) => target.letterboxRatio = value,
          ),
          _buildSettingSlider(
            'Film grain',
            target.filmGrain.clamp(0.0, 1.0).toDouble(),
            0.0,
            1.0,
            (value) => target.filmGrain = value,
          ),
          _buildSettingSlider(
            'Glow',
            target.glowStrength.clamp(0.0, 1.0).toDouble(),
            0.0,
            1.0,
            (value) => target.glowStrength = value,
          ),
        ],
        if (target.trackType == 'image' || target.trackType == 'broll') ...[
          if (target.kenBurns == null)
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: () {
                  setState(() => target.kenBurns = KenBurns());
                  _saveProject();
                },
                icon: const Icon(Icons.zoom_in, size: 15),
                label: const Text('Add Ken Burns movement', style: TextStyle(fontSize: 11)),
              ),
            )
          else ...[
            _buildSettingSlider(
              'Ken Burns start',
              target.kenBurns!.startScale.clamp(1.0, 3.0).toDouble(),
              1.0,
              3.0,
              (value) => target.kenBurns!.startScale = value,
            ),
            _buildSettingSlider(
              'Ken Burns end',
              target.kenBurns!.endScale.clamp(1.0, 3.0).toDouble(),
              1.0,
              3.0,
              (value) => target.kenBurns!.endScale = value,
            ),
          ],
        ],
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            ActionChip(avatar: const Icon(Icons.content_cut, size: 15), label: const Text('Split', style: TextStyle(fontSize: 11)), onPressed: _splitAtPlayhead),
            ActionChip(avatar: const Icon(Icons.speed, size: 15), label: Text('Speed ${target.speed}x', style: const TextStyle(fontSize: 11)), onPressed: () {
              setState(() => target.speed = target.speed == 1.0 ? 1.5 : (target.speed == 1.5 ? 2.0 : 1.0));
              _saveProject();
            }),
            ActionChip(
              avatar: const Icon(Icons.multiple_stop, size: 15),
              label: Text(target.speedCurve.isEmpty ? 'Add speed ramp' : 'Clear speed ramp', style: const TextStyle(fontSize: 11)),
              onPressed: () {
                setState(() {
                  target.speedCurve = target.speedCurve.isEmpty
                      ? [
                          KeyframePoint(time: 0.0, value: 1.0),
                          KeyframePoint(time: target.end - target.start, value: 1.5),
                        ]
                      : [];
                });
                _saveProject();
              },
            ),
            ActionChip(avatar: const Icon(Icons.copy, size: 15), label: const Text('Duplicate', style: TextStyle(fontSize: 11)), onPressed: () {
              _pushUndo();
              final dur = target.end - target.start;
              final duplicateId = _nextTimelineId(_timelineIdPrefix(target.trackType));
              _proj.clips.add(TimelineClip.fromJson({
                ...target.toJson(),
                'id': duplicateId,
                'transitionId': '${duplicateId}_transition',
                'label': '${target.label} copy',
                'start': target.end,
                'end': target.end + dur,
              }));
              setState(() {});
              _saveProject();
            }),
            ActionChip(avatar: const Icon(Icons.ac_unit, size: 15), label: const Text('Freeze', style: TextStyle(fontSize: 11)), onPressed: _splitAtPlayhead),
            ActionChip(avatar: const Icon(Icons.delete_outline, size: 15, color: Colors.redAccent), label: const Text('Delete', style: TextStyle(fontSize: 11, color: Colors.redAccent)), onPressed: () {
              _pushUndo();
              setState(() {
                _proj.clips.removeWhere((c) => c.id == target.id);
                _selectedClipId = _proj.clips.isEmpty ? null : _proj.clips.first.id;
              });
              _saveProject();
            }),
          ],
        ),
        Row(
          children: [
            Text('Vol ${(target.volume * 100).round()}%', style: const TextStyle(fontSize: 11)),
            Expanded(
              child: Slider(
                value: target.volume.clamp(0.0, 2.0).toDouble(),
                min: 0.0,
                max: 2.0,
                onChanged: (v) => setState(() => target.volume = v),
                onChangeEnd: (_) => _saveProject(),
              ),
            ),
            Text('Scale ${target.scale.toStringAsFixed(1)}x', style: const TextStyle(fontSize: 11)),
            Expanded(
              child: Slider(
                value: target.scale.clamp(0.2, 3.0).toDouble(),
                min: 0.2,
                max: 3.0,
                onChanged: (v) => setState(() => target.scale = v),
                onChangeEnd: (_) => _saveProject(),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _showParameterInspector(TimelineClip clip) async {
    final rawDefinitions = clip.paramsSchema['properties'] is Map
        ? Map<String, dynamic>.from(clip.paramsSchema['properties'] as Map)
        : clip.paramsSchema;
    final definitions = rawDefinitions.entries.where((entry) => entry.value is Map).toList();
    if (definitions.isEmpty) return;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF151822),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              14,
              16,
              MediaQuery.of(sheetContext).viewInsets.bottom + 16,
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(sheetContext).size.height * 0.72,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${clip.label} parameters',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 12),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: definitions.map((entry) {
                        final key = entry.key;
                        final schema = Map<String, dynamic>.from(entry.value as Map);
                        final label = schema['title'] as String? ??
                            schema['label'] as String? ??
                            key;
                        final type = (schema['type'] as String? ??
                                schema['control'] as String? ??
                                'text')
                            .toLowerCase();
                        final current = clip.paramsValues[key] ?? schema['default'];

                        void update(Object? value) {
                          setState(() => clip.paramsValues[key] = value);
                          setSheetState(() {});
                          _overlaySaveTimer?.cancel();
                          _overlaySaveTimer =
                              Timer(const Duration(milliseconds: 300), _saveProject);
                        }

                        if (type == 'color') {
                          final color = _parameterColor(current?.toString());
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(label, style: const TextStyle(fontSize: 13)),
                            trailing: OutlinedButton.icon(
                              onPressed: () async {
                                final picked = await _pickParameterColor(sheetContext, color);
                                if (picked != null) {
                                  update('#${picked.value.toRadixString(16).substring(2)}');
                                }
                              },
                              icon: Icon(Icons.circle, color: color, size: 18),
                              label: Text(current?.toString() ?? '#FFFFFFFF'),
                            ),
                          );
                        }
                        if (type == 'select') {
                          final rawOptions = schema['options'] ?? schema['enum'];
                          final options = rawOptions is List
                              ? rawOptions.map((option) {
                                  if (option is Map) {
                                    return MapEntry(
                                      option['value']?.toString() ?? '',
                                      option['label']?.toString() ??
                                          option['value']?.toString() ??
                                          '',
                                    );
                                  }
                                  return MapEntry(option.toString(), option.toString());
                                }).where((option) => option.key.isNotEmpty).toList()
                              : <MapEntry<String, String>>[];
                          if (options.isEmpty) return const SizedBox.shrink();
                          final selectedValue = options.any((item) => item.key == current)
                              ? current.toString()
                              : options.first.key;
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: DropdownButtonFormField<String>(
                              value: selectedValue,
                              decoration: InputDecoration(
                                labelText: label,
                                filled: true,
                                fillColor: const Color(0xFF0E1016),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                              items: options
                                  .map((option) => DropdownMenuItem(
                                        value: option.key,
                                        child: Text(option.value),
                                      ))
                                  .toList(),
                              onChanged: (value) {
                                if (value != null) update(value);
                              },
                            ),
                          );
                        }
                        if (type == 'slider' || type == 'number') {
                          final minValue = (schema['min'] as num?)?.toDouble() ?? 0.0;
                          final maxValue = (schema['max'] as num?)?.toDouble() ?? 1.0;
                          if (!minValue.isFinite ||
                              !maxValue.isFinite ||
                              maxValue <= minValue) {
                            return ListTile(
                              title: Text(label),
                              subtitle: const Text('Invalid parameter range.'),
                            );
                          }
                          final value = ((current is num ? current.toDouble() : null) ??
                                  (schema['default'] as num?)?.toDouble() ??
                                  minValue)
                              .clamp(minValue, maxValue)
                              .toDouble();
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('$label  ${value.toStringAsFixed(2)}'),
                              Slider(
                                value: value,
                                min: minValue,
                                max: maxValue,
                                onChanged: update,
                                onChangeEnd: (_) => _saveProject(),
                              ),
                            ],
                          );
                        }
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: TextFormField(
                            key: ValueKey('${clip.id}-$key'),
                            initialValue: current?.toString() ?? '',
                            maxLines: type == 'text' ? 3 : 1,
                            decoration: InputDecoration(
                              labelText: label,
                              filled: true,
                              fillColor: const Color(0xFF0E1016),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                            onChanged: update,
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Color _parameterColor(String? value) {
    if (value != null) {
      final numeric = int.tryParse(value);
      if (numeric != null && numeric > 0) return Color(numeric);
    }
    var hex = (value ?? '').trim().replaceFirst('#', '');
    if (hex.startsWith('0x') || hex.startsWith('0X')) hex = hex.substring(2);
    if (hex.length == 6) hex = 'FF$hex';
    if (hex.length != 8) return Colors.white;
    final parsed = int.tryParse(hex, radix: 16);
    return parsed == null ? Colors.white : Color(parsed);
  }

  Future<Color?> _pickParameterColor(BuildContext context, Color initial) {
    const palette = <Color>[
      Colors.white,
      Colors.black,
      Color(0xFFFF5252),
      Color(0xFFFFAB40),
      Color(0xFFFFEE58),
      Color(0xFF69F0AE),
      Color(0xFF40C4FF),
      Color(0xFF7C4DFF),
      Color(0xFFF48FB1),
      Color(0xFFBDBDBD),
    ];
    return showDialog<Color>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Choose color'),
        content: Wrap(
          spacing: 10,
          runSpacing: 10,
          children: palette
              .map((color) => InkWell(
                    onTap: () => Navigator.pop(dialogContext, color),
                    child: CircleAvatar(
                      backgroundColor: color,
                      radius: 16,
                      child: color == initial
                          ? const Icon(Icons.check, size: 17, color: Colors.black)
                          : null,
                    ),
                  ))
              .toList(),
        ),
      ),
    );
  }

  Widget _buildBrollLayoutPicker(TimelineClip clip) {
    const options = <(String, String)>[
      ('Full', 'fullscreen'),
      ('PIP', 'pip'),
      ('PIP Circle', 'pip-circle'),
      ('Split L/R', 'split-left'),
      ('Split T/B', 'split-top'),
    ];
    final layout = TimelineClip.normalizeLayout(clip.layout);
    final isHorizontalSplit =
        layout == 'split-left' || layout == 'split-right';
    final isVerticalSplit =
        layout == 'split-top' || layout == 'split-bottom';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Overlay Layout',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 4,
            runSpacing: 2,
            children: options.map((option) {
              final selected = switch (option.$2) {
                'split-left' => isHorizontalSplit,
                'split-top' => isVerticalSplit,
                _ => layout == option.$2,
              };
              return ChoiceChip(
                label: Text(option.$1, style: const TextStyle(fontSize: 10)),
                selected: selected,
                onSelected: (_) {
                  setState(() => clip.layout = option.$2);
                  _saveProject();
                },
              );
            }).toList(),
          ),
          if (isHorizontalSplit || isVerticalSplit)
            Wrap(
              spacing: 4,
              children: (isHorizontalSplit
                      ? <(String, String)>[
                          ('Left', 'split-left'),
                          ('Right', 'split-right'),
                        ]
                      : <(String, String)>[
                          ('Top', 'split-top'),
                          ('Bottom', 'split-bottom'),
                        ])
                  .map((option) => ChoiceChip(
                        label: Text(option.$1, style: const TextStyle(fontSize: 10)),
                        selected: layout == option.$2,
                        onSelected: (_) {
                          setState(() => clip.layout = option.$2);
                          _saveProject();
                        },
                      ))
                  .toList(),
            ),
        ],
      ),
    );
  }

  Widget _buildSettingSlider(
    String label,
    double value,
    double min,
    double max,
    ValueChanged<double> update,
  ) {
    return Row(
      children: [
        SizedBox(
          width: 76,
          child: Text(label, style: const TextStyle(fontSize: 10)),
        ),
        Expanded(
          child: Slider(
            value: value,
            min: min,
            max: max,
            onChanged: (next) => setState(() => update(next)),
            onChangeEnd: (_) => _saveProject(),
          ),
        ),
        SizedBox(
          width: 34,
          child: Text(
            value.toStringAsFixed(2),
            textAlign: TextAlign.end,
            style: const TextStyle(fontSize: 9, color: Colors.white60),
          ),
        ),
      ],
    );
  }

  // ==================== CAPCUT CENTER-LOCKED FILMSTRIP TIMELINE ====================
  Widget _buildCapCutTimeline() {
    final totalSec = math.max(20.0, _proj.durationSec + 6.0).toDouble();
    final adjClips = _proj.clips.where((c) => c.trackType == 'adj').toList();
    final arollClips = _proj.clips.where((c) => c.trackType == 'aroll').toList();
    final imageClips = _proj.clips.where((c) => c.trackType == 'image').toList();
    final brollClips = _proj.clips.where((c) => c.trackType == 'broll').toList();
    final graphicClips = _proj.clips
        .where((c) => c.trackType == 'gfx' || c.trackType == 'graphics')
        .toList();
    final audioClips = _proj.clips.where((c) => c.trackType == 'bgm' || c.trackType == 'sfx').toList();
    final textClips = _proj.clips.where((c) => c.trackType == 'text').toList();

    return LayoutBuilder(
      builder: (ctx, box) {
        final halfW = box.maxWidth / 2;
        return Container(
          color: const Color(0xFF0A0C10),
          child: Stack(
            children: [
              SingleChildScrollView(
                controller: _tlScroll,
                scrollDirection: Axis.horizontal,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: halfW),
                  child: SizedBox(
                    width: totalSec * _pxPerSec + 80,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Time Ruler
                        SizedBox(
                          height: 20,
                          child: Row(
                            children: List.generate((totalSec / 2).ceil(), (i) {
                              return SizedBox(
                                width: _pxPerSec * 2,
                                child: Text(_fmtTime(i * 2.0), style: const TextStyle(fontSize: 9, color: Colors.white54)),
                              );
                            }),
                          ),
                        ),
                        Expanded(
                          child: SingleChildScrollView(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (textClips.isNotEmpty) _buildSlimTrack(textClips, const Color(0xFF7C3AED)),
                                if (graphicClips.isNotEmpty) _buildSlimTrack(graphicClips, const Color(0xFFDB2777)),
                                if (adjClips.isNotEmpty) _buildSlimTrack(adjClips, const Color(0xFFD97706)),
                                _buildMainFilmstripRow(
                                  [...arollClips, ...imageClips]
                                    ..sort((a, b) => a.start.compareTo(b.start)),
                                ),
                                if (brollClips.isNotEmpty) _buildSlimTrack(brollClips, const Color(0xFF2563EB)),
                                if (audioClips.isNotEmpty) _buildSlimTrack(audioClips, const Color(0xFF0D9488), isAudio: true),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              // Center-locked sharp white CapCut playhead needle
              Positioned(
                left: halfW - 1,
                top: 0,
                bottom: 0,
                child: IgnorePointer(
                  child: Column(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
                      ),
                      Expanded(child: Container(width: 2, color: Colors.white)),
                    ],
                  ),
                ),
              ),
              Positioned(
                top: 1,
                right: 4,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: const Color(0xE610131A),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: const Color(0xFF334155)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Zoom out',
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints.tightFor(width: 28, height: 20),
                        padding: EdgeInsets.zero,
                        onPressed: () => _setTimelineZoom(_pxPerSec / 1.15),
                        icon: const Icon(Icons.remove, size: 14, color: Colors.white),
                      ),
                      IconButton(
                        tooltip: 'Zoom in',
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints.tightFor(width: 28, height: 20),
                        padding: EdgeInsets.zero,
                        onPressed: () => _setTimelineZoom(_pxPerSec * 1.15),
                        icon: const Icon(Icons.add, size: 14, color: Colors.white),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  void _trimClip(TimelineClip clip, double deltaSeconds, {required bool trimLeft}) {
    if (_playing) _pausePlayback();
    setState(() {
      if (trimLeft) {
        final minStart = math.max(0.0, clip.start - clip.inPoint).toDouble();
        final maxStart = math.max(clip.start, clip.end - 0.4).toDouble();
        final nextStart = (clip.start + deltaSeconds)
            .clamp(minStart, maxStart)
            .toDouble();
        final appliedDelta = nextStart - clip.start;
        clip.start = nextStart;
        clip.inPoint = math.max(
          0.0,
          clip.inPoint + appliedDelta * clip.speed,
        ).toDouble();
      } else {
        clip.end = math.max(clip.start + 0.4, clip.end + deltaSeconds).toDouble();
      }
    });
  }

  Widget _trimHandle(TimelineClip clip, double height, {required bool trimLeft}) {
    return Positioned(
      left: trimLeft ? 0.0 : null,
      right: trimLeft ? null : 0.0,
      top: 0.0,
      bottom: 0.0,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragUpdate: (details) => _trimClip(
          clip,
          details.delta.dx / _pxPerSec,
          trimLeft: trimLeft,
        ),
        onHorizontalDragEnd: (_) => _saveProject(),
        child: SizedBox(
          width: 14,
          height: height,
          child: Center(
            child: Container(
              width: 4,
              height: height * 0.72,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(3),
                boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 3)],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMainFilmstripRow(List<TimelineClip> clips) {
    return Container(
      height: 54,
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          ...List.generate(clips.length, (i) {
            final c = clips[i];
            final sel = c.id == _selectedClipId;
            final w = math.max(64.0, (c.end - c.start) * _pxPerSec).toDouble();
            final thumbs = _thumbCache[c.mediaUri] ?? const [];
            return Row(
              children: [
                SizedBox(
                  width: w,
                  height: 48,
                  child: Stack(
                    children: [
                      GestureDetector(
                        onTap: () => setState(() {
                          _selectedClipId = c.id;
                          _applyToAdjLayer = false;
                        }),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Container(
                            width: w,
                            height: 48,
                            decoration: BoxDecoration(
                              color: const Color(0xFF1D2436),
                              border: Border.all(color: sel ? Colors.white : const Color(0xFF334155), width: sel ? 2 : 1),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (c.trackType == 'image' &&
                                    File(c.mediaUri).existsSync())
                                  Image.file(
                                    File(c.mediaUri),
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, __, ___) =>
                                        const ColoredBox(color: Color(0xFF1F2638)),
                                  )
                                else if (thumbs.isNotEmpty)
                                  Row(
                                    children: List.generate(
                                        (w / 48).ceil().clamp(1, 16).toInt(), (ti) {
                                      final path = thumbs[ti % thumbs.length];
                                      return Expanded(
                                        child: Image.file(
                                          File(path),
                                          height: 48,
                                          fit: BoxFit.cover,
                                          errorBuilder: (_, __, ___) => Container(color: const Color(0xFF1F2638)),
                                        ),
                                      );
                                    }),
                                  )
                                else
                                  Center(
                                    child: Text(
                                      c.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                if (_waveformCache[c.mediaUri] case final samples?)
                                  Positioned.fill(
                                    child: IgnorePointer(
                                      child: RepaintBoundary(
                                        child: CustomPaint(
                                          painter: _WaveformPainter(
                                            samples,
                                            Colors.white.withValues(alpha: 0.72),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (sel) ...[
                        _trimHandle(c, 48, trimLeft: true),
                        _trimHandle(c, 48, trimLeft: false),
                      ],
                    ],
                  ),
                ),
                if (i < clips.length - 1)
                  InkWell(
                    onTap: () {
                      setState(() {
                        _selectedClipId = clips[i + 1].id;
                        if (!_isDesktop) _mobileSheet = 'transitions';
                      });
                    },
                    child: Container(
                      width: 22,
                      height: 22,
                      margin: const EdgeInsets.symmetric(horizontal: 2),
                      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(5)),
                      child: const Icon(Icons.compare_arrows, size: 14, color: Colors.black),
                    ),
                  ),
              ],
            );
          }),
          const SizedBox(width: 8),
          InkWell(
            onTap: () => _importMedia('aroll'),
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8)),
              child: const Icon(Icons.add, color: Colors.black, size: 20),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSlimTrack(List<TimelineClip> clips, Color color, {bool isAudio = false}) {
    return Container(
      height: 30,
      margin: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: clips.map((c) {
          final sel = c.id == _selectedClipId;
          final w = math.max(52.0, (c.end - c.start) * _pxPerSec).toDouble();
          return SizedBox(
            width: w + 4.0,
            height: 26,
            child: Stack(
              children: [
                GestureDetector(
                  onTap: () => setState(() {
                    _selectedClipId = c.id;
                    if (c.trackType == 'adj') _applyToAdjLayer = true;
                  }),
                  child: Container(
                    width: w,
                    height: 26,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    decoration: BoxDecoration(
                      color: color.withOpacity(0.32),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: sel ? Colors.white : color, width: sel ? 1.8 : 1),
                    ),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (_waveformCache[c.mediaUri] case final samples?)
                          IgnorePointer(
                            child: RepaintBoundary(
                              child: CustomPaint(
                                painter: _WaveformPainter(
                                  samples,
                                  Colors.white.withValues(alpha: isAudio ? 0.78 : 0.58),
                                ),
                              ),
                            ),
                          ),
                        Row(
                          children: [
                            if (isAudio) const Icon(Icons.graphic_eq, size: 12, color: Colors.white70),
                            if (isAudio) const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                c.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 10, color: Colors.white, fontWeight: FontWeight.w600),
                              ),
                            ),
                          ],
                        ),
                        if (_waveformErrors[c.mediaUri] case final error?)
                          Align(
                            alignment: Alignment.topRight,
                            child: Tooltip(
                              message: error,
                              child: const Icon(
                                Icons.warning_amber_rounded,
                                size: 10,
                                color: Colors.amber,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (sel) ...[
                  _trimHandle(c, 26, trimLeft: true),
                  _trimHandle(c, 26, trimLeft: false),
                ],
              ],
            ),
          );
        }).toList(),
      ),
    );
  }
}

class _VignettePainter extends CustomPainter {
  final double strength;

  const _VignettePainter(this.strength);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || strength <= 0.0) return;
    final alpha = (strength * 0.75 * 255).round().clamp(0, 255).toInt();
    final rect = Rect.fromLTWH(0, 0, 1, 1);
    final gradient = RadialGradient(
      radius: 0.70710678,
      colors: [
        Colors.transparent,
        Colors.transparent,
        Color.fromARGB((alpha * 0.046875).round(), 0, 0, 0),
        Color.fromARGB((alpha * 0.1875).round(), 0, 0, 0),
        Color.fromARGB((alpha * 0.421875).round(), 0, 0, 0),
        Color.fromARGB(alpha, 0, 0, 0),
      ],
      stops: const [0.0, 0.49497475, 0.61997475, 0.74497475, 0.86997475, 1.0],
    ).createShader(rect);
    canvas.save();
    canvas.scale(size.width, size.height);
    canvas.drawRect(rect, Paint()..shader = gradient);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _VignettePainter oldDelegate) =>
      strength != oldDelegate.strength;
}

class _WaveformPainter extends CustomPainter {
  final List<double> samples;
  final Color color;

  const _WaveformPainter(this.samples, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.isEmpty || size.isEmpty) return;
    final barCount =
        math.min(samples.length, math.max(1, size.width.floor())).toInt();
    final barWidth = math.max(1.0, size.width / barCount * 0.6).toDouble();
    final centerY = size.height / 2;
    final paint = Paint()
      ..color = color
      ..isAntiAlias = false;
    for (var index = 0; index < barCount; index++) {
      final start = (index * samples.length / barCount).floor();
      final end = ((index + 1) * samples.length / barCount)
          .ceil()
          .clamp(start + 1, samples.length)
          .toInt();
      var peak = 0.0;
      for (var sampleIndex = start; sampleIndex < end; sampleIndex++) {
        peak = math.max(peak, samples[sampleIndex].clamp(0.0, 1.0).toDouble());
      }
      final height = math.max(1.0, peak * size.height * 0.8).toDouble();
      final x = (index + 0.5) * size.width / barCount;
      canvas.drawRect(
        Rect.fromLTWH(x - barWidth / 2, centerY - height / 2, barWidth, height),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _WaveformPainter oldDelegate) =>
      !identical(samples, oldDelegate.samples) || color != oldDelegate.color;
}
