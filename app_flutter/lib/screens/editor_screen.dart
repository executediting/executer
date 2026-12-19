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
import '../services/ai_recipe_parser.dart';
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
  bool _isImportingMedia = false;
  bool _showSafeZoneGuides = false;
  bool _showBeforeAfter = false;

  String? _selectedClipId;
  bool _applyToAdjLayer = false;
  bool _rippleShift = false;
  int _keyframeIndex = -1;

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
  final GlobalKey _trashDropZoneKey = GlobalKey();
  bool _syncingScroll = false;
  bool _isProgrammaticScroll = false;
  String? _draggingClipId;
  double? _dragOriginalStart;
  bool _dragOverTrash = false;
  final Set<String> _lockedTracks = {};

  // Bottom dock active sheet on Phone
  String _mobileSheet = 'none';
  int _desktopLeftTab = 0;
  String _inspectorGroup = 'Edit';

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

  // Gemini AI Edit workflow state
  String _aiVideoType = 'Explainer / Educational';
  bool _aiBrollSplit = true;
  final TextEditingController _aiScriptCtrl = TextEditingController();
  final TextEditingController _aiJsonCtrl = TextEditingController();
  final TextEditingController _aiCustomNoteCtrl = TextEditingController();
  final List<String> _queuedAiJsonParts = [];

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
    if (_syncingScroll || _isProgrammaticScroll) return;
    if (_playing) _pausePlayback();
    final rawTime = _tlScroll.offset / _pxPerSec;
    final t = _clampPlayhead(rawTime);
    if ((t - _playhead).abs() > 0.01) {
      setState(() => _playhead = t);
      _syncVideoPlayerToPlayhead();
    }
    if ((rawTime - t).abs() > 0.001) {
      _scrollTimelineTo(t);
    }
  }

  double _clampPlayhead(double value) {
    final total = math.max(0.0, _proj.durationSec).toDouble();
    final boundedValue = value.isFinite ? value : 0.0;
    final selected = _selectedClip;
    final minTime = selected?.start.clamp(0.0, total).toDouble() ?? 0.0;
    final maxTime = selected?.end.clamp(minTime, total).toDouble() ?? total;
    return boundedValue.clamp(minTime, maxTime).toDouble();
  }

  void _seekTimeline(double value) {
    if (_playing) _pausePlayback();
    final next = _clampPlayhead(value);
    setState(() => _playhead = next);
    _scrollTimelineTo(next);
    _syncVideoPlayerToPlayhead();
  }

  void _scrollTimelineTo(double t) {
    if (!_tlScroll.hasClients) return;
    _syncingScroll = true;
    final target =
        (_clampPlayhead(t) * _pxPerSec)
            .clamp(0.0, _tlScroll.position.maxScrollExtent)
            .toDouble();
    _isProgrammaticScroll = true;
    try {
      if ((_tlScroll.offset - target).abs() > 0.01) {
        _tlScroll.jumpTo(target);
      }
    } finally {
      _isProgrammaticScroll = false;
      _syncingScroll = false;
    }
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
        List<String> frames;
        try {
          frames = await NativeMedia.extractThumbnails(
            videoPath: c.mediaUri,
            outDir: thumbDir,
            count: 32,
          );
        } on Exception catch (error) {
          debugPrint('Unable to extract thumbnails for ${c.mediaUri}: $error');
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Could not generate clip thumbnails: $error')),
            );
          }
          continue;
        }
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
      } on Exception catch (error) {
        if (mounted) {
          setState(() => _waveformErrors[path] = '$error');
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
    final next = _clampPlayhead(active.start + clipPosition);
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
    final next = _clampPlayhead(_playhead + deltaFrames * step);
    setState(() => _playhead = next);
    _scrollTimelineTo(next);
    _syncVideoPlayerToPlayhead();
  }

  Future<void> _togglePlay() async {
    if (_playing) {
      _pausePlayback();
    } else {
      final total = math.max(0.0, _proj.durationSec).toDouble();
      if (total <= 0.0) return;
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
          final next = _clampPlayhead(_playhead + 0.033);
          final selected = _selectedClip;
          final reachedClipEnd = selected != null && next >= selected.end;
          setState(() {
            _playhead = next;
            if (next >= total && selected == null) {
              _playhead = 0.0;
              _seekVideoPlayer(0.0);
            }
          });
          if (reachedClipEnd) {
            _pausePlayback();
            return;
          }
          _scrollTimelineTo(_playhead);
          _syncVideoPlayerToPlayhead();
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
    if (_showBeforeAfter) return child;
    return _applyGradePreview(clip, child);
  }

  Widget _applyGradePreview(
    TimelineClip clip,
    Widget child, {
    double effectOpacity = 1.0,
  }) {
    if (_showBeforeAfter) return child;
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

  void _selectClip(TimelineClip clip) {
    final current = _playhead.clamp(0.0, _proj.durationSec).toDouble();
    final nextPlayhead = current < clip.start || current > clip.end
        ? clip.start
        : current;
    setState(() {
      _selectedClipId = clip.id;
      _playhead = nextPlayhead.clamp(0.0, _proj.durationSec).toDouble();
      _applyToAdjLayer = clip.trackType == 'adj';
      _inspectorGroup = switch (clip.trackType) {
        'text' => 'Style',
        'bgm' => 'Audio',
        'sfx' => 'Edit',
        _ => 'Edit',
      };
    });
    _scrollTimelineTo(_playhead);
    _syncVideoPlayerToPlayhead();
  }

  void _clearClipSelection() {
    setState(() {
      _selectedClipId = null;
      _mobileSheet = 'none';
      _playhead = _playhead.clamp(0.0, math.max(0.0, _proj.durationSec)).toDouble();
    });
  }

  void _deleteSelectedClip() {
    final target = _selectedClip;
    if (target == null) return;
    _pushUndo();
    setState(() {
      _proj.clips.removeWhere((clip) => clip.id == target.id);
      _selectedClipId = null;
      _mobileSheet = 'none';
    });
    _saveProject();
    _syncVideoPlayerToPlayhead();
  }

  void _duplicateSelectedClip() {
    final target = _selectedClip;
    if (target == null) return;
    _pushUndo();
    final duration = target.end - target.start;
    final id = _nextTimelineId(_timelineIdPrefix(target.trackType));
    final duplicate = TimelineClip.fromJson({
      ...target.toJson(),
      'id': id,
      'transitionId': '${id}_transition',
      'label': '${target.label} copy',
      'start': target.end,
      'end': target.end + duration,
    });
    setState(() {
      _proj.clips.add(duplicate);
      _selectedClipId = duplicate.id;
    });
    _saveProject();
    _selectClip(duplicate);
  }

  void _convertSelectedTrack() {
    final selected = _selectedClip;
    if (selected == null ||
        (selected.trackType != 'aroll' && selected.trackType != 'broll')) {
      return;
    }
    _pushUndo();
    final nextType = selected.trackType == 'aroll' ? 'broll' : 'aroll';
    final converted = TimelineClip.fromJson({
      ...selected.toJson(),
      'trackType': nextType,
      'layout': nextType == 'broll' ? 'pip' : 'fullscreen',
    });
    final index = _proj.clips.indexWhere((clip) => clip.id == selected.id);
    if (index < 0) return;
    setState(() {
      _proj.clips[index] = converted;
      _selectedClipId = converted.id;
    });
    _saveProject();
    _syncVideoPlayerToPlayhead();
    _syncBrollVideoControllers();
  }

  void _extractSelectedAudio() {
    final selected = _selectedClip;
    if (selected == null ||
        (selected.trackType != 'aroll' && selected.trackType != 'broll') ||
        !MediaLoader.isVideoPath(selected.mediaUri)) {
      return;
    }
    _pushUndo();
    final id = _nextTimelineId('sfx');
    final extracted = TimelineClip.fromJson({
      ...selected.toJson(),
      'id': id,
      'transitionId': '${id}_transition',
      'trackType': 'sfx',
      'label': '${selected.label} audio',
      'duckingEnabled': false,
    });
    setState(() {
      _proj.clips.add(extracted);
      _selectedClipId = extracted.id;
    });
    _saveProject();
  }

  void _shiftClipTime(TimelineClip clip, double delta) {
    _pushUndo();
    final oldStart = clip.start;
    final oldEnd = clip.end;
    final nextStart = math.max(0.0, oldStart + delta).toDouble();
    final appliedDelta = nextStart - oldStart;
    setState(() {
      clip.start = nextStart;
      clip.end = oldEnd + appliedDelta;
      if (_rippleShift && appliedDelta != 0.0) {
        for (final downstream in _proj.clips.where(
          (other) => other.id != clip.id && other.start >= oldEnd,
        )) {
          downstream.start = math.max(0.0, downstream.start + appliedDelta)
              .toDouble();
          downstream.end = math.max(
            downstream.start + 0.1,
            downstream.end + appliedDelta,
          ).toDouble();
        }
      }
      _playhead = _clampPlayhead(_playhead);
    });
    _saveProject();
  }

  void _setClipStart(TimelineClip clip, double start) {
    final oldStart = clip.start;
    final oldEnd = clip.end;
    final nextStart = math.max(0.0, start).toDouble();
    final appliedDelta = nextStart - oldStart;
    setState(() {
      clip.start = nextStart;
      clip.end = oldEnd + appliedDelta;
      if (_rippleShift && appliedDelta != 0.0) {
        for (final downstream in _proj.clips.where(
          (other) => other.id != clip.id && other.start >= oldEnd,
        )) {
          downstream.start = math.max(0.0, downstream.start + appliedDelta)
              .toDouble();
          downstream.end = math.max(
            downstream.start + 0.1,
            downstream.end + appliedDelta,
          ).toDouble();
        }
      }
      _playhead = _clampPlayhead(_playhead);
    });
  }

  void _setClipEnd(TimelineClip clip, double end) {
    setState(() {
      clip.end = math.max(clip.start + 0.1, end).toDouble();
      _playhead = _clampPlayhead(_playhead);
    });
  }

  void _addVolumeKeyframe(TimelineClip clip) {
    _pushUndo();
    final time = (_playhead - clip.start)
        .clamp(0.0, clip.end - clip.start)
        .toDouble();
    final existingIndex = clip.volumeKeyframes.indexWhere(
      (keyframe) => (keyframe.time - time).abs() <= 0.02,
    );
    setState(() {
      final point = KeyframePoint(time: time, value: clip.volume);
      if (existingIndex >= 0) {
        clip.volumeKeyframes[existingIndex] = point;
        _keyframeIndex = existingIndex;
      } else {
        clip.volumeKeyframes.add(point);
        clip.volumeKeyframes.sort((a, b) => a.time.compareTo(b.time));
        _keyframeIndex = clip.volumeKeyframes.indexOf(point);
      }
    });
    _saveProject();
  }

  void _stepVolumeKeyframe(TimelineClip clip, int delta) {
    if (clip.volumeKeyframes.isEmpty) return;
    final current = _keyframeIndex < 0
        ? clip.volumeKeyframes.indexWhere(
            (keyframe) => keyframe.time >= _playhead - clip.start,
          )
        : _keyframeIndex;
    final next = (current + delta)
        .clamp(0, clip.volumeKeyframes.length - 1)
        .toInt();
    setState(() {
      _keyframeIndex = next;
      _playhead = (clip.start + clip.volumeKeyframes[next].time)
          .clamp(clip.start, clip.end)
          .toDouble();
    });
    _scrollTimelineTo(_playhead);
    _syncVideoPlayerToPlayhead();
  }

  void _deleteVolumeKeyframe(TimelineClip clip) {
    if (_keyframeIndex < 0 || _keyframeIndex >= clip.volumeKeyframes.length) {
      return;
    }
    _pushUndo();
    setState(() {
      clip.volumeKeyframes.removeAt(_keyframeIndex);
      _keyframeIndex = clip.volumeKeyframes.isEmpty
          ? -1
          : _keyframeIndex.clamp(0, clip.volumeKeyframes.length - 1).toInt();
    });
    _saveProject();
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
    if (_isImportingMedia) return;
    final isAudio = trackType == 'bgm' || trackType == 'sfx';
    final result = await FilePicker.platform.pickFiles(
      type: isAudio ? FileType.audio : FileType.media,
      allowMultiple: true,
    );
    if (result == null || result.files.isEmpty) return;
    final files = result.files.where((file) {
      final path = file.path;
      if (path == null) return false;
      return isAudio
          ? true
          : MediaLoader.isImagePath(file.name) ||
              MediaLoader.isVideoPath(file.name) ||
              MediaLoader.isImagePath(path) ||
              MediaLoader.isVideoPath(path);
    }).toList();
    if (files.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Choose supported video, image, or audio files.')),
      );
      return;
    }

    setState(() => _isImportingMedia = true);
    var nextCursor = _playhead;
    final pendingClips = <TimelineClip>[];
    final preparedControllers = <String, VideoPlayerController>{};
    final errors = <String>[];
    String? importedAspectRatio;

    try {
      for (final file in files) {
        final pickedPath = file.path!;
        try {
          final path = await MediaLoader.preparePickedMedia(pickedPath);
          final isImage = MediaLoader.isImagePath(path);
          final media = await MediaLoader.load(
            path,
            projectId: _proj.id,
            isImage: isImage,
            onLog: (message) => debugPrint('FFmpeg: $message'),
          );
          final itemType = isImage && trackType != 'broll' ? 'image' : trackType;
          final duration = media.durationSec;
          final start = isAudio && trackType == 'bgm' ? _playhead : nextCursor;
          var index = 1;
          String id;
          do {
            id = '${_timelineIdPrefix(itemType)}_${index.toString().padLeft(2, '0')}';
            index++;
          } while (_proj.clips.any((clip) => clip.id == id) ||
              pendingClips.any((clip) => clip.id == id));
          final clip = TimelineClip(
            id: id,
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

          if (!isImage && !isAudio && Platform.isAndroid) {
            final controller = VideoPlayerController.file(
              File(path),
              videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
            );
            try {
              await controller.initialize();
              if (!controller.value.isInitialized ||
                  controller.value.duration <= Duration.zero) {
                throw StateError('The selected video could not be initialized.');
              }
              preparedControllers[clip.id] = controller;
            } catch (_) {
              await controller.dispose();
              rethrow;
            }
          }

          pendingClips.add(clip);
          importedAspectRatio ??= media.aspectRatio;
          if (!(isAudio && trackType == 'bgm')) nextCursor = clip.end;
        } on Exception catch (error) {
          errors.add('${file.name}: $error');
          debugPrint('Unable to import ${file.name}: $error');
        }
      }

      if (pendingClips.isNotEmpty && mounted) {
        final selected = pendingClips.last;
        final shouldUseImportedAspect =
            _proj.clips.isEmpty || _proj.aspectRatio.isEmpty;
        final current = _playhead.clamp(0.0, _proj.durationSec).toDouble();
        final nextPlayhead =
            current < selected.start || current > selected.end
                ? selected.start
                : current;
        final keepController = preparedControllers[selected.id];
        if (keepController != null && selected.trackType == 'aroll') {
          final previous = _vp;
          previous?.removeListener(_onVideoPlayerValueChanged);
          _vp = keepController;
          _vpMediaPath = selected.mediaUri;
          _vpPlaybackSpeed = selected.speed;
          if (previous != null && !identical(previous, keepController)) {
            unawaited(previous.dispose());
          }
        }
        for (final clip in pendingClips) {
          final controller = preparedControllers[clip.id];
          if (controller != null && clip.trackType == 'broll') {
            _brollControllers[clip.id] = controller;
            _brollPlaybackSpeeds[clip.id] = 1.0;
          }
        }
        _pushUndo();
        setState(() {
          _proj.clips.addAll(pendingClips);
          _selectedClipId = selected.id;
          _inspectorGroup = selected.trackType == 'bgm' ? 'Audio' : 'Edit';
          _playhead = nextPlayhead.clamp(0.0, _proj.durationSec).toDouble();
          if (importedAspectRatio != null && shouldUseImportedAspect) {
            _proj.aspectRatio = importedAspectRatio!;
          }
        });
        if (keepController != null && selected.trackType == 'aroll') {
          keepController.addListener(_onVideoPlayerValueChanged);
        }
        _scrollTimelineTo(_playhead);
        await _saveProject();
        await _syncVideoPlayerToPlayhead();
        unawaited(_extractAllThumbnails());
        unawaited(_extractAllWaveforms());
      }

      if (errors.isNotEmpty && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              pendingClips.isEmpty
                  ? 'Could not import media: ${errors.join(' • ')}'
                  : 'Some media could not be imported: ${errors.join(' • ')}',
            ),
          ),
        );
      }
    } on Exception catch (error) {
      debugPrint('Unable to complete media import: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not complete media import: $error')),
        );
      }
    } finally {
      for (final controller in preparedControllers.values) {
        final retained = identical(controller, _vp) ||
            _brollControllers.values.any(
              (cachedController) => identical(cachedController, controller),
            );
        if (!retained) await controller.dispose();
      }
      if (mounted) setState(() => _isImportingMedia = false);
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

  // ==================== GEMINI AI WORKFLOW ====================
  String _buildGeminiMasterPrompt() {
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
      final duration = (clip.end - clip.start).toStringAsFixed(1);
      final assetAspect = clip.paramsValues['sourceAspectRatio'] ??
          clip.paramsValues['aspectRatio'] ??
          _proj.aspectRatio;
      final chunks = clip.paramsValues['splitParts'];
      if (chunks is List && chunks.isNotEmpty) {
        for (final part in chunks.whereType<Map>()) {
          final start = clip.start + ((part['globalStartSec'] as num?)?.toDouble() ?? 0.0);
          final end = clip.start + ((part['globalEndSec'] as num?)?.toDouble() ?? start);
          sourceLines.add(
            '${clip.label} Part ${part['index'] ?? ''}: actual duration ${duration}s, '
            'aspect ratio $assetAspect, global ${_fmtTime(start)}–${_fmtTime(end)} '
            '(source ${_fmtTime((part['globalStartSec'] as num?)?.toDouble() ?? 0.0)}–'
            '${_fmtTime((part['globalEndSec'] as num?)?.toDouble() ?? 0.0)}): ${part['path'] ?? ''}',
          );
        }
      } else {
        sourceLines.add(
          '${clip.label}: actual duration ${duration}s, aspect ratio $assetAspect, '
          'global ${_fmtTime(clip.start)}–${_fmtTime(clip.end)} '
          '(${clip.trackType == 'image' ? 'image' : 'video'} source)',
        );
      }
    }
    final customNote = _aiCustomNoteCtrl.text.trim();
    return '''You are the timeline editor for Executer Pro. Return exactly FOUR numbered steps in this order; do not omit a step or add commentary.
Project: ${_proj.aspectRatio}, actual total duration ${dur}s, video type: $_aiVideoType.
Strict module flags: {$flags}.
$instructions
${customNote.isEmpty ? '' : 'Custom note: $customNote\n'}
${script.isEmpty ? '' : 'User script: $script\n'}
Media sources and project-global timestamp offsets:
${sourceLines.isEmpty ? '(No media sources are loaded yet.)' : sourceLines.join('\n')}
For split videos, wait until ALL listed parts have been uploaded before returning any JSON. Interpret every timestamp on the full project timeline; use the global offsets above, never restart timestamps at a chunk boundary.
STEP 1 — TIMESTAMPS & CUT SHEET
List kept cuts as start → end, speed ramps, and beat markers in a clean fenced copy-paste code block. All times are project-global seconds.
\`\`\`text
KEPT CUT 01: 0.0 → 4.5
SPEED RAMP 01: time=2.0s, speed=1.5x
BEAT MARKERS: 1.0, 2.5, 4.0
\`\`\`

STEP 2 — BACKGROUND MUSIC (BGM) PLAN
Describe mood, genre/BPM, start → end, auto-cut clipStart → clipEnd, fade in/out, ducking level, and search keywords in one clean fenced copy-paste block. Include a stable id for every track.
\`\`\`text
id=bgm_01 | mood=warm piano | genre=cinematic | BPM=90
time=0.0 → $dur | auto-cut clipStart=0.0 → clipEnd=$dur
fadeIn=2.0s | fadeOut=3.0s | ducking=true | duckingLevel=0.25
search keywords=warm piano, cinematic underscore
\`\`\`

STEP 3 — EXTERNAL B-ROLL PROMPTS
For every external B-Roll, output its own separately numbered fenced copy-paste block, ready for Meta AI / Flow / Pixabay. Include slotId, time range, layout, aspect ratio, and the complete generation/search prompt. Omit B-Roll when allow_broll is false.
\`\`\`text
B-ROLL 01
id=broll_01 | slotId=slot_01 | time=2.0 → 5.0
layout=${_aiBrollSplit ? 'split-left' : 'pip'} | aspectRatio=${_proj.aspectRatio}
prompt=Describe the exact visual, subject, camera movement, lighting, and style.
\`\`\`

STEP 4 — UNIFIED JSON BLUEPRINT (LAST)
Return one valid JSON object with cuts, brolls, captions, bgmTracks, sfx, graphics, and beatMarkers. Every timeline item has a unique stable id and start/end. Keep IDs and timestamps consistent with Steps 1–3. BGM items include musicMood, fadeIn, fadeOut, duckingEnabled, duckingLevel (0.0–1.0), crossfadeSec, loop, volumeKeyframes, and optional source auto-cut clipStart/clipEnd. Preserve optional color grading fields such as exposure, brightness, contrast, highlights, shadows, whites, blacks, saturation, vibrance, temperature, tint, sharpness, clarity, lift/gamma/gain, HSL channels, curves, LUT, vignette, filmGrain, and glowStrength.
Split JSON into approximately 200-line parts without breaking JSON content. Put every part in its own fenced copy-paste code block, with // PART X/N first and // END last (use // PART 1/1 for a short response). Return no commentary.
\`\`\`json
// PART 1/1
{"cuts":[{"start":0.0,"end":4.5,"keep":true}],"brolls":[{"id":"broll_01","slotId":"slot_01","start":2.0,"end":5.0,"layout":"${_aiBrollSplit ? 'split-left' : 'pip'}","prompt":"visual description"}],"captions":[{"id":"caption_01","start":0.5,"end":2.5,"text":"Opening hook"}],"bgmTracks":[{"id":"bgm_01","start":0.0,"end":$dur,"musicMood":"warm piano","fadeIn":2.0,"fadeOut":3.0,"duckingEnabled":true,"duckingLevel":0.25,"crossfadeSec":1.5,"loop":true,"volumeKeyframes":[]}],"sfx":[],"graphics":[],"beatMarkers":[]}
// END
\`\`\`''';
  }

  Future<void> _copyGeminiMasterPrompt() async {
    final prompt = _buildGeminiMasterPrompt();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF0E1019),
        title: const Text('Full Gemini Prompt'),
        content: SizedBox(
          width: 720,
          child: SingleChildScrollView(
            child: SelectableText(
              prompt,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: prompt));
              if (!dialogContext.mounted) return;
              Navigator.pop(dialogContext);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Gemini prompt copied.')),
              );
            },
            child: const Text('Copy'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  String _cleanAiJson(String raw) => AiRecipeParser.clean(raw);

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
    Set<String>? reservedIds,
  }) {
    final requestedId = item['id'] as String?;
    var id = requestedId != null &&
            requestedId.isNotEmpty &&
            !_proj.clips.any((clip) => clip.id == requestedId) &&
            !(reservedIds?.contains(requestedId) ?? false)
        ? requestedId
        : '';
    if (id.isEmpty) {
      var candidateIndex = 1;
      do {
        id = '${idPrefix}_${candidateIndex.toString().padLeft(2, '0')}';
        candidateIndex++;
      } while (_proj.clips.any((clip) => clip.id == id) ||
          (reservedIds?.contains(id) ?? false));
    }
    reservedIds?.add(id);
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
      lutPath: (item['lutPath'] as String?) ?? '',
      posX: (item['posX'] as num?)?.toDouble() ?? 0.0,
      posY: (item['posY'] as num?)?.toDouble() ?? 0.0,
      scale: (item['scale'] as num?)?.toDouble() ?? 1.0,
      rotation: (item['rotation'] as num?)?.toDouble() ?? 0.0,
      opacity: (item['opacity'] as num?)?.toDouble() ?? 1.0,
      brightness: (item['brightness'] as num?)?.toDouble() ?? 0.0,
      contrast: (item['contrast'] as num?)?.toDouble() ?? 1.0,
      saturation: (item['saturation'] as num?)?.toDouble() ?? 1.0,
      warmth: (item['warmth'] as num?)?.toDouble() ?? 0.0,
      vignette: (item['vignette'] as num?)?.toDouble() ?? 0.0,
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
      paramsValues: {
        ...Map<String, dynamic>.from((item['paramsValues'] as Map?) ?? const {}),
        if (item['colorGrading'] is Map)
          'colorGrading': Map<String, dynamic>.from(item['colorGrading'] as Map),
      },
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

  void _applyGeminiBlueprint({VoidCallback? onApplied}) {
    final raw = _aiJsonCtrl.text.trim();
    if (raw.isEmpty && _queuedAiJsonParts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Paste Gemini JSON recipe first.')));
      return;
    }
    try {
      final decoded = AiRecipeParser.decodeParts([
        ..._queuedAiJsonParts,
        if (raw.isNotEmpty) raw,
      ]);
      final stagedClips = <TimelineClip>[];
      final reservedAiIds = _proj.clips.map((clip) => clip.id).toSet();
      final brolls = (decoded['brolls'] as List?) ?? [];
      for (int i = 0; i < brolls.length; i++) {
        final b = Map<String, dynamic>.from(brolls[i] as Map);
        stagedClips.add(_clipFromAi(
          b,
          trackType: 'broll',
          idPrefix: 'clip',
          index: i,
          reservedIds: reservedAiIds,
        ));
      }
      final caps = (decoded['captions'] as List?) ?? [];
      for (int i = 0; i < caps.length; i++) {
        final cap = Map<String, dynamic>.from(caps[i] as Map);
        stagedClips.add(_clipFromAi(
          cap,
          trackType: 'text',
          idPrefix: 'txt',
          index: i,
          reservedIds: reservedAiIds,
        ));
      }
      final bgmTracks = (decoded['bgmTracks'] as List?) ??
          (decoded['musicTracks'] as List?) ??
          [];
      for (int i = 0; i < bgmTracks.length; i++) {
        stagedClips.add(_clipFromAi(
          Map<String, dynamic>.from(bgmTracks[i] as Map),
          trackType: 'bgm',
          idPrefix: 'bgm',
          index: i,
          reservedIds: reservedAiIds,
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
          stagedClips.add(_clipFromAi(
            Map<String, dynamic>.from(items[i] as Map),
            trackType: entry.$1,
            idPrefix: entry.$1,
            index: i,
            reservedIds: reservedAiIds,
          ));
        }
      }
      final stagedIds = stagedClips.map((clip) => clip.id).toSet();
      if (stagedIds.length != stagedClips.length) {
        throw const FormatException('Every timeline item must have a unique id.');
      }

      final cutItems = (decoded['cuts'] as List?) ?? [];
      final keptRanges = cutItems
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .where((item) => item['keep'] != false)
          .map((item) => (
                start: (item['start'] as num?)?.toDouble(),
                end: (item['end'] as num?)?.toDouble(),
              ))
          .where((range) =>
              range.start != null &&
              range.end != null &&
              range.start!.isFinite &&
              range.end!.isFinite &&
              range.start! >= 0.0 &&
              range.end! > range.start!)
          .toList()
        ..sort((a, b) => a.start!.compareTo(b.start!));
      final existingVideo = _proj.clips.where((clip) => clip.trackType == 'aroll').toList();
      final cutReplacements = <TimelineClip>[];
      if (keptRanges.isNotEmpty && existingVideo.isNotEmpty) {
        final allocatedCutIds =
            _proj.clips.map((clip) => clip.id).toSet();
        for (final clip in existingVideo) {
          var segmentIndex = 0;
          for (final range in keptRanges) {
            final start = math.max(clip.start, range.start!).toDouble();
            final end = math.min(clip.end, range.end!).toDouble();
            if (end <= start) continue;
            var id = clip.id;
            if (segmentIndex > 0) {
              var nextIndex = 1;
              do {
                id =
                    '${_timelineIdPrefix(clip.trackType)}_${nextIndex.toString().padLeft(2, '0')}';
                nextIndex++;
              } while (allocatedCutIds.contains(id));
            }
            allocatedCutIds.add(id);
            cutReplacements.add(TimelineClip.fromJson({
              ...clip.toJson(),
              'id': id,
              'transitionId': '${id}_transition',
              'label': segmentIndex == 0 ? clip.label : '${clip.label} (${segmentIndex + 1})',
              'start': start,
              'end': end,
              'inPoint': clip.inPoint + (start - clip.start) * clip.speed,
            }));
            segmentIndex++;
          }
        }
        if (cutReplacements.isEmpty) {
          throw const FormatException('The kept cuts do not overlap any imported A-Roll.');
        }
      }
      final beatMarkers = (decoded['beatMarkers'] as List?)
              ?.whereType<num>()
              .map((value) => value.toDouble())
              .where((value) => value.isFinite && value >= 0.0)
              .toList() ??
          const <double>[];
      final colorGrading = decoded['colorGrading'];
      if (colorGrading is Map && stagedClips.isNotEmpty) {
        stagedClips.first.paramsValues = {
          ...stagedClips.first.paramsValues,
          'colorGrading': Map<String, dynamic>.from(colorGrading),
        };
      }

      _pushUndo();
      if (cutReplacements.isNotEmpty) {
        final replacedIds = existingVideo.map((clip) => clip.id).toSet();
        _proj.clips.removeWhere((clip) => replacedIds.contains(clip.id));
        _proj.clips.addAll(cutReplacements);
      }
      _proj.clips.addAll(stagedClips);
      if (beatMarkers.isNotEmpty) {
        final target = _proj.clips
                .where((clip) => clip.trackType == 'aroll')
                .firstOrNull ??
            _proj.clips.firstOrNull;
        if (target != null) target.beatMarkers = beatMarkers;
      }
      _queuedAiJsonParts.clear();
      _aiJsonCtrl.clear();
      _selectedClipId = null;
      _mobileSheet = 'none';
      _playhead = _clampPlayhead(_playhead);
      setState(() {});
      _saveProject();
      _syncVideoPlayerToPlayhead();
      _extractAllThumbnails();
      _extractAllWaveforms();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Applied ${brolls.length} B-Rolls, ${caps.length} captions, '
            '${bgmTracks.length} BGM tracks, and ${sfxItems.length + graphicItems.length} effects.',
          ),
        ),
      );
      if (onApplied != null) {
        onApplied();
      } else {
        _showMaterialsWindow();
      }
    } on FormatException catch (error) {
      _reportAiImportFailure(error);
    } on TypeError catch (error) {
      _reportAiImportFailure(error);
    } on RangeError catch (error) {
      _reportAiImportFailure(error);
    } on ArgumentError catch (error) {
      _reportAiImportFailure(error);
    }
  }

  void _reportAiImportFailure(Object error) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Invalid JSON format: $error')),
    );
  }

  void _queueAiJsonPart() {
    final current = _aiJsonCtrl.text.trim();
    if (current.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Paste the current JSON part before adding another.')),
      );
      return;
    }
    setState(() {
      _queuedAiJsonParts.add(current);
      _aiJsonCtrl.clear();
    });
  }

  Future<void> _showMaterialsWindow() async {
    final visuals = _proj.clips
        .where((clip) => clip.trackType == 'broll' || clip.trackType == 'image')
        .toList()
      ..sort((a, b) => a.start.compareTo(b.start));
    final music = _proj.clips
        .where((clip) => clip.trackType == 'bgm')
        .toList()
      ..sort((a, b) => a.start.compareTo(b.start));
    final visualNeeds = visuals.where((clip) =>
        clip.mediaUri.isEmpty || clip.mediaUri.startsWith('ai://')).length;
    final musicNeeds = music.where((clip) =>
        clip.mediaUri.isEmpty || clip.mediaUri.startsWith('bgm_query://')).length;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF090B12),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(sheetContext).size.height * 0.84,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 14, 10),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Upload Needed Materials',
                        style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: const Color(0x2900E5FF),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: const Color(0x7A00E5FF)),
                      ),
                      child: Text(
                        '$visualNeeds visuals · $musicNeeds music',
                        style: const TextStyle(
                          color: Color(0xFF7DF3FF),
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                  children: [
                    const _MaterialsSectionTitle(title: 'BGM SLOTS'),
                    if (music.isEmpty)
                      const _MaterialsEmptyState(message: 'No music slots in this recipe.')
                    else
                      ...music.map((clip) {
                        final needsUpload = clip.mediaUri.isEmpty ||
                            clip.mediaUri.startsWith('bgm_query://');
                        final name = clip.musicMood.isNotEmpty
                            ? clip.musicMood
                            : clip.label;
                        return _MaterialSlotCard(
                          title: name,
                          description:
                              '${_fmtTime(clip.start)}–${_fmtTime(clip.end)} · auto-cut offset ${clip.inPoint.toStringAsFixed(1)}s · ${clip.mediaUri}',
                          prompt: name,
                          status: needsUpload ? 'Upload Needed' : 'Uploaded ✓',
                          isNeeded: needsUpload,
                          actions: [
                            _materialAction(
                              icon: Icons.copy_rounded,
                              label: 'Copy Name',
                              onPressed: () => Clipboard.setData(
                                ClipboardData(text: name),
                              ),
                            ),
                            _materialAction(
                              icon: Icons.play_arrow_rounded,
                              label: 'Preview',
                              onPressed: () {
                                Navigator.pop(sheetContext);
                                _selectClip(clip);
                                if (!_playing) _togglePlay();
                              },
                            ),
                            _materialAction(
                              icon: Icons.upload_file_rounded,
                              label: needsUpload ? 'Upload Music' : 'Replace Music',
                              onPressed: () {
                                Navigator.pop(sheetContext);
                                _selectClip(clip);
                                _bindSelectedMedia();
                              },
                            ),
                          ],
                        );
                      }),
                    const SizedBox(height: 8),
                    const _MaterialsSectionTitle(title: 'VISUAL / B-ROLL SLOTS'),
                    if (visuals.isEmpty)
                      const _MaterialsEmptyState(message: 'No visual slots in this recipe.')
                    else
                      ...visuals.map((clip) {
                        final needsUpload = clip.mediaUri.isEmpty ||
                            clip.mediaUri.startsWith('ai://');
                        final prompt = clip.brollPrompt.isNotEmpty
                            ? clip.brollPrompt
                            : clip.label;
                        return _MaterialSlotCard(
                          title: clip.slotId.isEmpty ? clip.label : clip.slotId,
                          description:
                              '${_fmtTime(clip.start)}–${_fmtTime(clip.end)} · ${clip.layout} · $prompt',
                          prompt: prompt,
                          status: needsUpload ? 'Upload Needed' : 'Uploaded ✓',
                          isNeeded: needsUpload,
                          actions: [
                            _materialAction(
                              icon: Icons.copy_rounded,
                              label: 'Copy Prompt',
                              onPressed: () => Clipboard.setData(
                                ClipboardData(text: prompt),
                              ),
                            ),
                            _materialAction(
                              icon: Icons.upload_file_rounded,
                              label: needsUpload ? 'Upload / Bind' : 'Replace',
                              onPressed: () {
                                Navigator.pop(sheetContext);
                                _selectClip(clip);
                                _bindSelectedMedia();
                              },
                            ),
                          ],
                        );
                      }),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
                child: Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: () async {
                        final needed = [
                          ...music
                              .where((clip) => clip.mediaUri.isEmpty ||
                                  clip.mediaUri.startsWith('bgm_query://'))
                              .map((clip) => clip.musicMood.isNotEmpty
                                  ? clip.musicMood
                                  : clip.label),
                          ...visuals
                              .where((clip) => clip.mediaUri.isEmpty ||
                                  clip.mediaUri.startsWith('ai://'))
                              .map((clip) => clip.brollPrompt.isNotEmpty
                                  ? clip.brollPrompt
                                  : clip.label),
                        ];
                        await Clipboard.setData(
                          ClipboardData(text: needed.join('\n\n')),
                        );
                      },
                      icon: const Icon(Icons.copy_all_rounded, size: 17),
                      label: const Text('Copy All Needed'),
                    ),
                    const Spacer(),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF00E5FF),
                        foregroundColor: const Color(0xFF021018),
                      ),
                      onPressed: () => Navigator.pop(sheetContext),
                      child: const Text('Done → Timeline'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _materialAction({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
  }) =>
      TextButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 15),
        label: Text(label, style: const TextStyle(fontSize: 11)),
      );

  Future<void> _showAiEditSheet({bool focusJson = false}) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF090B12),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          child: SizedBox(
            height: MediaQuery.of(sheetContext).size.height * 0.92,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 14, 14, 8),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'AI Edit',
                          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close',
                        onPressed: () => Navigator.pop(sheetContext),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                    children: [
                      const _MaterialsSectionTitle(title: '1 · SCRIPT'),
                      TextField(
                        controller: _aiScriptCtrl,
                        minLines: 3,
                        maxLines: 6,
                        style: const TextStyle(fontSize: 13),
                        decoration: const InputDecoration(
                          hintText: 'Optional script or dialogue notes',
                          filled: true,
                          fillColor: Color(0xFF0E1019),
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 14),
                      const _MaterialsSectionTitle(title: '2 · VIDEO TYPE PRESET'),
                      DropdownButtonFormField<String>(
                        value: _aiVideoType,
                        decoration: const InputDecoration(
                          filled: true,
                          fillColor: Color(0xFF0E1019),
                          border: OutlineInputBorder(),
                        ),
                        items: const [
                          'Explainer / Educational',
                          'Real Estate / Office Tour',
                          'Product Showcase',
                          'Cinematic Montage',
                          'Image Slideshow / Photo-to-Video',
                          'Custom',
                        ]
                            .map((value) => DropdownMenuItem(
                                  value: value,
                                  child: Text(value),
                                ))
                            .toList(),
                        onChanged: (value) {
                          if (value == null) return;
                          setSheetState(() {
                            _aiVideoType = value;
                            _proj.aiVideoType = value;
                          });
                          _saveProject();
                        },
                      ),
        if ((target.trackType == 'aroll' || target.trackType == 'broll') &&
                        group == 'Audio')
                      OutlinedButton.icon(
                        onPressed: _extractSelectedAudio,
                        icon: const Icon(Icons.audio_file_rounded, size: 15),
                        label: const Text('Extract Audio', style: TextStyle(fontSize: 11)),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _aiCustomNoteCtrl,
                        minLines: 1,
                        maxLines: 3,
                        decoration: const InputDecoration(
                          labelText: 'Custom Note',
                          hintText: 'Optional creative direction',
                          filled: true,
                          fillColor: Color(0xFF0E1019),
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (value) => _proj.aiCustomNote = value,
                      ),
                      const SizedBox(height: 14),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF00E5FF),
                          foregroundColor: const Color(0xFF021018),
                        ),
                        onPressed: _copyGeminiMasterPrompt,
                        icon: const Icon(Icons.subject_rounded),
                        label: const Text('Prompt'),
                      ),
                      const SizedBox(height: 14),
                      const _MaterialsSectionTitle(title: '4 · DIRECT JSON RECIPE'),
                      if (_queuedAiJsonParts.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Wrap(
                            spacing: 6,
                            children: List.generate(
                              _queuedAiJsonParts.length,
                              (index) => Chip(
                                label: Text('Part ${index + 1} saved'),
                                visualDensity: VisualDensity.compact,
                              ),
                            ),
                          ),
                        ),
                      TextField(
                        controller: _aiJsonCtrl,
                        autofocus: focusJson,
                        minLines: 6,
                        maxLines: 12,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 11,
                        ),
                        onChanged: (_) => setSheetState(() {}),
                        decoration: const InputDecoration(
                          hintText: '// PART 1/2\n{ ... }\n// END',
                          filled: true,
                          fillColor: Color(0xFF0E1019),
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          OutlinedButton.icon(
                            onPressed: _aiJsonCtrl.text.trim().isEmpty
                                ? null
                                : () {
                                    _queueAiJsonPart();
                                    setSheetState(() {});
                                  },
                            icon: const Icon(Icons.add_rounded, size: 17),
                            label: Text('+ Part ${_queuedAiJsonParts.length + 2}'),
                          ),
                          const Spacer(),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF00E5FF),
                              foregroundColor: const Color(0xFF021018),
                            ),
                            onPressed: _aiJsonCtrl.text.trim().isEmpty &&
                                    _queuedAiJsonParts.isEmpty
                                ? null
                                : () => _applyGeminiBlueprint(
                                      onApplied: () {
                                        Navigator.pop(sheetContext);
                                        WidgetsBinding.instance
                                            .addPostFrameCallback(
                                          (_) => _showMaterialsWindow(),
                                        );
                                      },
                                    ),
                            child: const Text('Apply'),
                          ),
                        ],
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

  Future<void> _openStudioTools() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: const Color(0xFF0E1019),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _studioTool('AI Edit', Icons.auto_awesome_rounded, 'ai'),
              _studioTool('JSON Recipe', Icons.data_object_rounded, 'json'),
              _studioTool('Materials', Icons.inventory_2_rounded, 'materials'),
              _studioTool('Media & Audio', Icons.perm_media_rounded, 'audio'),
              _studioTool('Cues & SFX', Icons.graphic_eq_rounded, 'sfx'),
              _studioTool('Captions', Icons.subtitles_rounded, 'captions'),
            ],
          ),
        ),
      ),
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'ai':
        await _showAiEditSheet();
        return;
      case 'json':
        await _showAiEditSheet(focusJson: true);
        return;
      case 'materials':
        await _showMaterialsWindow();
        return;
      case 'audio':
        setState(() => _mobileSheet = 'audio');
        return;
      case 'sfx':
        setState(() {
          _audioIsSfx = true;
          _mobileSheet = 'audio';
        });
        return;
      case 'captions':
        setState(() => _mobileSheet = 'text');
        return;
    }
  }

  Widget _studioTool(String label, IconData icon, String value) => ActionChip(
        avatar: Icon(icon, size: 17, color: const Color(0xFF00E5FF)),
        label: Text(label),
        onPressed: () => Navigator.pop(context, value),
      );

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
    if (_isImportingMedia) return;
    final selected = _selectedClip;
    if (selected == null) return;
    final isAudio = selected.trackType == 'bgm' || selected.trackType == 'sfx';
    final result = await FilePicker.platform.pickFiles(
      type: isAudio ? FileType.audio : FileType.media,
      allowMultiple: false,
    );
    final path = result?.files.firstOrNull?.path;
    if (path == null) return;
    final pickedName = result!.files.first.name;
    if (isAudio &&
        !MediaLoader.isAudioPath(pickedName) &&
        !MediaLoader.isAudioPath(path)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Choose a supported local audio file.')),
      );
      return;
    }
    final isImagePick =
        MediaLoader.isImagePath(pickedName) || MediaLoader.isImagePath(path);
    final isVideoPick =
        MediaLoader.isVideoPath(pickedName) || MediaLoader.isVideoPath(path);
    if (!isAudio && !isImagePick && !isVideoPick) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Choose a supported video or image for this B-Roll slot.')),
      );
      return;
    }
    setState(() => _isImportingMedia = true);
    VideoPlayerController? preparedController;
    var controllerCommitted = false;
    try {
      final localPath = await MediaLoader.preparePickedMedia(path);
      final isImage = MediaLoader.isImagePath(localPath);
      final media = await MediaLoader.load(
        localPath,
        projectId: _proj.id,
        isImage: isImage,
        onLog: (message) => debugPrint('FFmpeg: $message'),
      );
      if (!isAudio && !isImage && Platform.isAndroid) {
        preparedController = VideoPlayerController.file(
          File(localPath),
          videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
        );
        await preparedController.initialize();
        if (!preparedController.value.isInitialized ||
            preparedController.value.duration <= Duration.zero) {
          throw StateError('The selected video could not be initialized.');
        }
      }

      final replacementType = isAudio
          ? selected.trackType
          : isImage
              ? (selected.trackType == 'aroll' ? 'image' : selected.trackType)
              : (selected.trackType == 'image' ? 'aroll' : selected.trackType);
      final updated = replacementType == selected.trackType
          ? selected
          : TimelineClip.fromJson({
              ...selected.toJson(),
              'trackType': replacementType,
            });
      final oldBroll = _brollControllers.remove(selected.id);
      _brollPlaybackSpeeds.remove(selected.id);
      if (updated.trackType == 'aroll' && preparedController != null) {
        final old = _vp;
        old?.removeListener(_onVideoPlayerValueChanged);
        _vp = preparedController;
        _vpMediaPath = localPath;
        _vpPlaybackSpeed = updated.speed;
        if (old != null && !identical(old, preparedController)) {
          unawaited(old.dispose());
        }
      } else if (oldBroll != null) {
        await oldBroll.dispose();
      }
      if (updated.trackType == 'broll' && preparedController != null) {
        _brollControllers[updated.id] = preparedController;
        _brollPlaybackSpeeds[updated.id] = 1.0;
      }
      if (updated.trackType == 'aroll' && preparedController != null) {
        preparedController.addListener(_onVideoPlayerValueChanged);
      }
      _pushUndo();
      setState(() {
        updated.mediaUri = localPath;
        updated.label = pickedName;
        if (media.splitParts.isNotEmpty) {
          updated.paramsValues['splitParts'] = media.splitParts;
        }
        final index = _proj.clips.indexWhere((clip) => clip.id == selected.id);
        if (index >= 0) _proj.clips[index] = updated;
      });
      controllerCommitted = true;
      await _saveProject();
      await _syncVideoPlayerToPlayhead();
      unawaited(_extractAllThumbnails());
      unawaited(_extractAllWaveforms());
    } on Exception catch (error) {
      if (!controllerCommitted) await preparedController?.dispose();
      debugPrint('Unable to replace media for ${selected.id}: $error');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not bind media: $error')),
      );
    } finally {
      if (mounted) setState(() => _isImportingMedia = false);
    }
  }

  Future<void> _importPluginFile() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['cube', 'fs', 'json', 'srt', 'ofx', 'vst3'],
    );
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
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFF00E5FF), foregroundColor: const Color(0xFF021018)),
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
    final s = sec.clamp(0.0, 35999.0).toInt();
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
      backgroundColor: const Color(0xFF04050A),
      appBar: _isDesktop ? _buildDesktopHeader() : _buildMobileHeader(),
      body: SafeArea(
        child: Stack(
          children: [
            Positioned.fill(
              child: _isDesktop
                  ? _buildDesktopWorkspace()
                  : _buildMobileCapCutLayout(),
            ),
            if (_isImportingMedia)
              Positioned(
                top: 8,
                left: 0,
                right: 0,
                child: Center(
                  child: IgnorePointer(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xF0121620),
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(color: const Color(0x6600E5FF)),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Color(0xFF00E5FF),
                            ),
                          ),
                          SizedBox(width: 8),
                          Text(
                            'Preparing media…',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  PreferredSizeWidget _buildMobileHeader() {
    return AppBar(
      backgroundColor: const Color(0xFF090B12),
      elevation: 0,
      toolbarHeight: 48,
      titleSpacing: 0,
      leading: IconButton(
        tooltip: 'Back',
        icon: const Icon(Icons.arrow_back_rounded, size: 20),
        onPressed: () => Navigator.maybePop(context),
      ),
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
              border: Border.all(color: const Color(0x29FFFFFF)),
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
          padding: const EdgeInsets.only(right: 10, top: 6, bottom: 6),
          child: _buildExportButton(),
        ),
      ],
    );
  }

  Widget _buildExportButton({bool withIcon = false}) => DecoratedBox(
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFF7DF3FF), Color(0xFF00E5FF)],
          ),
          borderRadius: BorderRadius.circular(10),
        ),
        child: FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: Colors.transparent,
            foregroundColor: const Color(0xFF021018),
            shadowColor: Colors.transparent,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          onPressed: _openExportDialog,
          icon: withIcon ? const Icon(Icons.file_upload_outlined, size: 16) : const SizedBox.shrink(),
          label: const Text('Export', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
        ),
      );

  PreferredSizeWidget _buildDesktopHeader() {
    return AppBar(
      backgroundColor: const Color(0xFF090B12),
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
          padding: const EdgeInsets.only(right: 14, top: 6, bottom: 6),
          child: _buildExportButton(withIcon: true),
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
                    Positioned.fill(
                      child: IgnorePointer(
                        child: CustomPaint(
                          painter: _PreviewGuidePainter(
                            showSafeZones: _showSafeZoneGuides,
                            portrait: _aspectValue(_proj.aspectRatio) < 0.8,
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
    return Container(
      height: 72,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: const BoxDecoration(
        color: Color(0xFF090B12),
        border: Border(
          top: BorderSide(color: Color(0x17FFFFFF)),
          bottom: BorderSide(color: Color(0x17FFFFFF)),
        ),
      ),
      child: Column(
        children: [
          Expanded(
            child: Row(
              children: [
                Text(
                  '${_fmtTime(_playhead)} / ${_fmtTime(total)}',
                  style: const TextStyle(
                    fontSize: 11,
                    color: Color(0xFF7DF3FF),
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                const Spacer(),
                SizedBox(
                  height: 28,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _showSafeZoneGuides
                          ? const Color(0xFF7DF3FF)
                          : Colors.white70,
                      side: BorderSide(
                        color: _showSafeZoneGuides
                            ? const Color(0xFF00E5FF)
                            : const Color(0x332DD4BF),
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(54, 28),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(7),
                      ),
                      textStyle: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    onPressed: () => setState(
                      () => _showSafeZoneGuides = !_showSafeZoneGuides,
                    ),
                    icon: const Icon(Icons.grid_on_rounded, size: 13),
                    label: const Text('Safe'),
                  ),
                ),
                _transportIcon(
                  tooltip: 'Zoom out',
                  icon: Icons.remove_rounded,
                  onPressed: () => _setTimelineZoom(_pxPerSec / 1.15),
                ),
                SizedBox(
                  width: 35,
                  child: Text(
                    '${(_pxPerSec / 7.2).round()}x',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 11,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                _transportIcon(
                  tooltip: 'Zoom in',
                  icon: Icons.add_rounded,
                  onPressed: () => _setTimelineZoom(_pxPerSec * 1.15),
                ),
                _transportIcon(
                  tooltip: 'Fullscreen preview',
                  icon: _fullscreenPreview
                      ? Icons.fullscreen_exit_rounded
                      : Icons.fullscreen_rounded,
                  onPressed: () =>
                      setState(() => _fullscreenPreview = !_fullscreenPreview),
                ),
              ],
            ),
          ),
          Expanded(
            child: Row(
              children: [
                _transportIcon(
                  tooltip: 'Undo',
                  icon: Icons.undo_rounded,
                  onPressed: _undoStack.isEmpty ? null : _undo,
                  color: _undoStack.isEmpty ? Colors.white24 : Colors.white70,
                ),
                _transportIcon(
                  tooltip: 'Redo',
                  icon: Icons.redo_rounded,
                  onPressed: _redoStack.isEmpty ? null : _redo,
                  color: _redoStack.isEmpty ? Colors.white24 : Colors.white70,
                ),
                const Spacer(),
                _transportIcon(
                  tooltip: 'Jump to start',
                  icon: Icons.skip_previous_rounded,
                  onPressed: () => _seekTimeline(0.0),
                ),
                TextButton(
                  onPressed: () => _stepFrame(-1),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(40, 30),
                    padding: EdgeInsets.zero,
                    foregroundColor: Colors.white70,
                  ),
                  child: const Text('‹1f', style: TextStyle(fontSize: 12)),
                ),
                IconButton(
                  tooltip: _playing ? 'Pause' : 'Play',
                  onPressed: _togglePlay,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(width: 38, height: 32),
                  icon: Icon(
                    _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    color: const Color(0xFF00E5FF),
                    size: 27,
                  ),
                ),
                TextButton(
                  onPressed: () => _stepFrame(1),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(40, 30),
                    padding: EdgeInsets.zero,
                    foregroundColor: Colors.white70,
                  ),
                  child: const Text('1f›', style: TextStyle(fontSize: 12)),
                ),
                _transportIcon(
                  tooltip: 'Jump to end',
                  icon: Icons.skip_next_rounded,
                  onPressed: () => _seekTimeline(_proj.durationSec),
                ),
                const Spacer(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _transportIcon({
    required String tooltip,
    required IconData icon,
    required VoidCallback? onPressed,
    Color color = Colors.white70,
  }) =>
      Container(
        width: 32,
        height: 32,
        margin: const EdgeInsets.symmetric(horizontal: 1),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: const Color(0x332DD4BF)),
        ),
        child: IconButton(
          tooltip: tooltip,
          onPressed: onPressed,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(width: 30, height: 30),
          icon: Icon(icon, size: 18, color: color),
        ),
      );

  // ==================== MOBILE CAPCUT LAYOUT ====================
  Widget _buildMobileCapCutLayout() {
    final sheetOpen = _mobileSheet != 'none';
    final compactSheet = _mobileSheet == 'animation' ||
        _mobileSheet == 'transitions' ||
        _mobileSheet == 'ratio';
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
    final selected = _selectedClip;
    final items = selected == null
        ? [
            ('ai', Icons.auto_awesome_rounded, 'AI Edit'),
            ('materials', Icons.inventory_2_rounded, 'Materials'),
            ('audio', Icons.music_note_rounded, 'Audio'),
            ('effects', Icons.tune_rounded, 'Adjust'),
            ('overlay', Icons.layers_rounded, 'Overlay'),
            ('graphics', Icons.auto_awesome_motion_rounded, 'Graphics'),
            ('text', Icons.text_fields_rounded, 'Text / SFX'),
            ('captions', Icons.subtitles_rounded, 'Captions'),
            ('ratio', Icons.settings_rounded, 'Settings'),
          ]
        : [
            if (selected.trackType == 'text') ...[
              ('Style', Icons.text_fields_rounded, 'Style'),
              ('Layout', Icons.crop_free_rounded, 'Layout'),
              ('Animate', Icons.auto_awesome_motion_rounded, 'Animate'),
            ] else if (selected.trackType == 'bgm') ...[
              ('Audio', Icons.graphic_eq_rounded, 'Audio'),
              ('Keyframe', Icons.timeline_rounded, 'Keyframe'),
            ] else if (selected.trackType == 'sfx') ...[
              ('edit', Icons.graphic_eq_rounded, 'SFX'),
            ] else ...[
              ('Edit', Icons.tune_rounded, 'Edit'),
              ('Transform', Icons.crop_free_rounded, 'Transform'),
              ('Color', Icons.color_lens_rounded, 'Color'),
              ('Animate', Icons.auto_awesome_motion_rounded, 'Animate'),
              ('Audio', Icons.volume_up_rounded, 'Audio'),
            ],
            ('split', Icons.content_cut_rounded, 'Split'),
            ('delete', Icons.delete_outline_rounded, 'Delete'),
          ];
    return Container(
      height: 58,
      decoration: const BoxDecoration(
        color: Color(0xFF090B12),
        border: Border(top: BorderSide(color: Color(0x17FFFFFF))),
      ),
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        itemCount: items.length + 1,
        itemBuilder: (_, i) {
          if (i == 0) {
            if (selected == null) {
              return SizedBox(
                width: 68,
                child: TextButton.icon(
                  onPressed: _openStudioTools,
                  icon: const Icon(Icons.grid_view_rounded, size: 18),
                  label: const Text('Edit', style: TextStyle(fontSize: 10)),
                ),
              );
            }
            return SizedBox(
              width: 52,
              child: IconButton(
                tooltip: 'Back to main dock',
                onPressed: _clearClipSelection,
                icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
              ),
            );
          }
          final (key, icon, label) = items[i - 1];
          final active = _mobileSheet == key || _inspectorGroup == key;
          return InkWell(
            onTap: () {
              if (selected == null) {
                switch (key) {
                  case 'ai':
                    _showAiEditSheet();
                    return;
                  case 'materials':
                    _showMaterialsWindow();
                    return;
                  case 'audio':
                    setState(() => _mobileSheet = 'audio');
                    return;
                  case 'effects':
                    setState(() => _mobileSheet = 'effects');
                    return;
                  case 'overlay':
                    _importMedia('broll');
                    return;
                  case 'graphics':
                    setState(() => _mobileSheet = 'effects');
                    return;
                  case 'text':
                  case 'captions':
                    setState(() => _mobileSheet = 'text');
                    return;
                  case 'ratio':
                    setState(() => _mobileSheet = 'ratio');
                    return;
                }
              } else {
                switch (key) {
                  case 'delete':
                    _deleteSelectedClip();
                    return;
                  case 'split':
                    _splitAtPlayhead();
                    return;
                  case 'Style':
                  case 'Layout':
                  case 'Edit':
                  case 'Transform':
                  case 'Color':
                  case 'Animate':
                  case 'Audio':
                  case 'Keyframe':
                    setState(() {
                      _inspectorGroup = key;
                      _mobileSheet = 'edit';
                    });
                    return;
                  case 'edit':
                    setState(() => _mobileSheet = 'edit');
                    return;
                }
              }
              setState(() => _mobileSheet = active ? 'none' : key);
            },
            child: Container(
              width: 64,
              margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
              padding: const EdgeInsets.symmetric(vertical: 3),
              decoration: BoxDecoration(
                color: active ? const Color(0x2917D9F3) : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: active
                      ? const Color(0xAA00E5FF)
                      : const Color(0x222DD4BF),
                ),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 20, color: active ? const Color(0xFF00E5FF) : Colors.white70),
                  const SizedBox(height: 3),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10,
                      color: active ? const Color(0xFF00E5FF) : Colors.white60,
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
        border: Border(top: BorderSide(color: Color(0x17FFFFFF))),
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
        return 'AI Edit';
      default:
        return '';
    }
  }

  Widget _buildApplyModeToggle() {
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: const Color(0xFF04050A),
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
          color: active ? const Color(0xFF00E5FF) : Colors.transparent,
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
    const tabs = ['Media', 'Transitions', 'Animations', 'Audio/SFX', 'Text/Fonts', 'Plugins', 'AI Edit'];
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
                        bottom: BorderSide(color: sel ? const Color(0xFF00E5FF) : Colors.transparent, width: 2),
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
        return _buildAiEditLauncher();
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
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: active ? const Color(0xFF00E5FF) : Colors.white54),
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
                    backgroundColor: isPlayingThis ? const Color(0xFF00E5FF) : const Color(0xFF222838),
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
                    backgroundColor: const Color(0xFF00E5FF),
                    foregroundColor: const Color(0xFF021018),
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
                            border: Border.all(color: const Color(0x29FFFFFF)),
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
                      color: const Color(0xFF161926),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0x29FFFFFF)),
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
              leading: Icon(p.desktopOnly ? Icons.desktop_windows : Icons.auto_fix_high, size: 18, color: const Color(0xFF00E5FF)),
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

  /// Opens the shared AI Edit and JSON recipe panel.
  Widget _buildAiEditLauncher() {
    return Center(
      child: Wrap(
        spacing: 10,
        runSpacing: 10,
        alignment: WrapAlignment.center,
        children: [
          FilledButton.icon(
            onPressed: _showAiEditSheet,
            icon: const Icon(Icons.auto_awesome_rounded),
            label: const Text('Open AI Edit'),
          ),
          OutlinedButton.icon(
            onPressed: () => _showAiEditSheet(focusJson: true),
            icon: const Icon(Icons.data_object_rounded),
            label: const Text('JSON Recipe'),
          ),
          OutlinedButton.icon(
            onPressed: _showMaterialsWindow,
            icon: const Icon(Icons.inventory_2_rounded),
            label: const Text('Materials'),
          ),
        ],
      ),
    );
  }

  void _nudgeClipPosition(TimelineClip clip, double dx, double dy) {
    _pushUndo();
    setState(() {
      if (clip.trackType == 'text') {
        clip.textX = (clip.textX + dx).clamp(0.0, 1.0).toDouble();
        clip.textY = (clip.textY + dy).clamp(0.0, 1.0).toDouble();
      } else {
        clip.posX = (clip.posX + dx).clamp(-1.0, 1.0).toDouble();
        clip.posY = (clip.posY + dy).clamp(-1.0, 1.0).toDouble();
      }
    });
    _saveProject();
  }

  Widget _positionNudgeButton(
    TimelineClip clip,
    IconData icon,
    double dx,
    double dy,
  ) =>
      IconButton(
        tooltip: 'Nudge position',
        constraints: const BoxConstraints(minWidth: 44, minHeight: 38),
        onPressed: () => _nudgeClipPosition(clip, dx, dy),
        icon: Icon(icon, size: 17),
      );

  Widget _buildPositionControls(TimelineClip clip) {
    final delta = clip.trackType == 'text' ? 0.01 : 0.02;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 8, bottom: 2),
          child: Text(
            'Position',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
          ),
        ),
        Row(
          children: [
            SizedBox(
              width: 144,
              child: Column(
                children: [
                  _positionNudgeButton(
                    clip,
                    Icons.keyboard_arrow_up_rounded,
                    0.0,
                    -delta,
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _positionNudgeButton(
                        clip,
                        Icons.keyboard_arrow_left_rounded,
                        -delta,
                        0.0,
                      ),
                      const SizedBox(
                        width: 24,
                        child: Icon(
                          Icons.adjust_rounded,
                          size: 12,
                          color: Colors.white38,
                        ),
                      ),
                      _positionNudgeButton(
                        clip,
                        Icons.keyboard_arrow_right_rounded,
                        delta,
                        0.0,
                      ),
                    ],
                  ),
                  _positionNudgeButton(
                    clip,
                    Icons.keyboard_arrow_down_rounded,
                    0.0,
                    delta,
                  ),
                ],
              ),
            ),
            Expanded(
              child: Column(
                children: [
                  _buildSettingSlider(
                    'X',
                    clip.trackType == 'text' ? clip.textX : clip.posX,
                    clip.trackType == 'text' ? 0.0 : -1.0,
                    1.0,
                    (value) {
                      if (clip.trackType == 'text') {
                        clip.textX = value;
                      } else {
                        clip.posX = value;
                      }
                    },
                    resetValue: clip.trackType == 'text' ? 0.5 : 0.0,
                  ),
                  _buildSettingSlider(
                    'Y',
                    clip.trackType == 'text' ? clip.textY : clip.posY,
                    clip.trackType == 'text' ? 0.0 : -1.0,
                    1.0,
                    (value) {
                      if (clip.trackType == 'text') {
                        clip.textY = value;
                      } else {
                        clip.posY = value;
                      }
                    },
                    resetValue: clip.trackType == 'text' ? 0.78 : 0.0,
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildTimingControls(TimelineClip clip) {
    final maximum =
        math.max(_proj.durationSec + 30.0, clip.end + 1.0).toDouble();
    final endMinimum = clip.start + 0.1;
    final endMaximum = math.max(maximum, endMinimum + 0.1).toDouble();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 6, bottom: 2),
          child: Text(
            'Timing / Shift',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
          ),
        ),
        PrecisionSliderRow(
          label: 'Start',
          value: clip.start.clamp(0.0, maximum).toDouble(),
          min: 0.0,
          max: maximum,
          step: 0.1,
          resetValue: 0.0,
          onChangeStart: (_) => _pushUndo(),
          onChanged: (value) => _setClipStart(clip, value),
          onChangeEnd: (_) => _saveProject(),
        ),
        PrecisionSliderRow(
          label: 'End',
          value: clip.end.clamp(endMinimum, endMaximum).toDouble(),
          min: endMinimum,
          max: endMaximum,
          step: 0.1,
          resetValue: endMinimum,
          onChangeStart: (_) => _pushUndo(),
          onChanged: (value) => _setClipEnd(clip, value),
          onChangeEnd: (_) => _saveProject(),
        ),
        Row(
          children: [
            TextButton(
              onPressed: () => _shiftClipTime(clip, -0.1),
              child: const Text('−0.1s', style: TextStyle(fontSize: 10)),
            ),
            TextButton(
              onPressed: () => _shiftClipTime(clip, 0.1),
              child: const Text('+0.1s', style: TextStyle(fontSize: 10)),
            ),
            const Spacer(),
            const Text('Ripple', style: TextStyle(fontSize: 10)),
            Switch(
              value: _rippleShift,
              onChanged: (value) => setState(() => _rippleShift = value),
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
    if (target.trackType == 'sfx') {
      return ListView(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        children: [
          Text(
            target.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            children: [
              OutlinedButton.icon(
                onPressed: () => NativeMedia.previewAudio(
                  id: target.id,
                  isSfx: true,
                  category: 'custom',
                  filePath: target.mediaUri,
                ),
                icon: const Icon(Icons.play_arrow_rounded, size: 15),
                label: const Text('Preview', style: TextStyle(fontSize: 11)),
              ),
              OutlinedButton.icon(
                onPressed: _bindSelectedMedia,
                icon: const Icon(Icons.swap_horiz_rounded, size: 15),
                label: const Text('Sound / Replace', style: TextStyle(fontSize: 11)),
              ),
              OutlinedButton.icon(
                onPressed: _duplicateSelectedClip,
                icon: const Icon(Icons.copy_rounded, size: 15),
                label: const Text('Duplicate', style: TextStyle(fontSize: 11)),
              ),
              OutlinedButton.icon(
                onPressed: _deleteSelectedClip,
                icon: const Icon(Icons.delete_outline_rounded, size: 15),
                label: const Text('Delete', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _buildSettingSlider(
            'Volume (${(target.volume * 100).round()}%)',
            target.volume.clamp(0.0, 2.0).toDouble(),
            0.0,
            2.0,
            (value) => target.volume = value,
            resetValue: 0.9,
          ),
          _buildTimingControls(target),
        ],
      );
    }

    final groups = switch (target.trackType) {
      'text' => const ['Style', 'Layout', 'Animate'],
      'bgm' => const ['Audio', 'Keyframe'],
      'aroll' || 'broll' || 'image' =>
        const ['Edit', 'Transform', 'Color', 'Animate', 'Audio'],
      _ => const ['Edit', 'Color'],
    };
    final group = groups.contains(_inspectorGroup) ? _inspectorGroup : groups.first;
    return Column(
      children: [
        _buildInspectorGroupTabs(groups, group),
        Expanded(
          child: ListView(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      children: [
        if (group == 'Transform' && target.trackType == 'broll')
          _buildBrollLayoutPicker(target),
        if (group == 'Edit' ||
            (group == 'Audio' && target.trackType == 'bgm') ||
            (group == 'Keyframe' && target.trackType == 'bgm') ||
            (group == 'Animate' && target.trackType == 'text'))
          _buildTimingControls(target),
        if ((group == 'Transform' &&
                (target.trackType == 'aroll' ||
                    target.trackType == 'broll' ||
                    target.trackType == 'image')) ||
            (group == 'Layout' && target.trackType == 'text'))
          _buildPositionControls(target),
        if (group == 'Style' && target.trackType == 'text') ...[
          TextFormField(
            key: ValueKey(target.id),
            initialValue: target.textContent,
            minLines: 1,
            maxLines: 4,
            decoration: const InputDecoration(
              labelText: 'Text',
              filled: true,
              fillColor: Color(0xFF0E1019),
              border: OutlineInputBorder(),
            ),
            onChanged: (value) {
              target.textContent = value;
              target.label = value.isEmpty ? 'Text' : value;
              _saveProject();
            },
          ),
          _buildSettingSlider(
            'Font size',
            target.fontSizeRatio.clamp(0.02, 0.15).toDouble(),
            0.02,
            0.15,
            (value) => target.fontSizeRatio = value,
            resetValue: 0.055,
          ),
          OutlinedButton.icon(
            onPressed: () => setState(() {
              if (_isDesktop) {
                _desktopLeftTab = 4;
              } else {
                _mobileSheet = 'text';
              }
              _textTab = 1;
            }),
            icon: const Icon(Icons.palette_outlined, size: 15),
            label: const Text('Style presets & fonts', style: TextStyle(fontSize: 11)),
          ),
        ],
        if (group == 'Edit') ...[
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            ActionChip(
              avatar: const Icon(Icons.auto_awesome, size: 15),
              label: const Text('Regenerate with AI', style: TextStyle(fontSize: 11)),
              onPressed: _regenerateSelectedItem,
            ),
            if (target.trackType == 'aroll' || target.trackType == 'broll')
              ActionChip(
                avatar: const Icon(Icons.swap_horiz_rounded, size: 15),
                label: Text(
                  target.trackType == 'aroll' ? 'Convert A→B' : 'Convert B→A',
                  style: const TextStyle(fontSize: 11),
                ),
                onPressed: _convertSelectedTrack,
              ),
          ],
        ),
        if (target.trackType == 'aroll' || target.trackType == 'broll')
          Wrap(
            spacing: 6,
            children: [
              OutlinedButton.icon(
                onPressed: _bindSelectedMedia,
                icon: const Icon(Icons.swap_horiz_rounded, size: 15),
                label: const Text('Replace', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
        if (target.paramsSchema.isNotEmpty)
          OutlinedButton.icon(
            onPressed: () => _showParameterInspector(target),
            icon: const Icon(Icons.tune, size: 15),
            label: const Text('Clip parameters', style: TextStyle(fontSize: 11)),
          ),
        ],
        if (target.trackType == 'bgm' && group == 'Audio') ...[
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
            title: const Text('Auto-duck', style: TextStyle(fontSize: 11)),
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
        if (target.trackType == 'bgm' &&
            (group == 'Audio' || group == 'Keyframe'))
          _buildSettingSlider(
            'Offset / Cut',
            target.inPoint.clamp(0.0, math.max(0.0, target.end - target.start)).toDouble(),
            0.0,
            math.max(0.1, target.end - target.start).toDouble(),
            (value) => target.inPoint = value,
          ),
        if ((target.trackType == 'aroll' || target.trackType == 'broll') &&
            group == 'Audio')
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Mute original clip audio', style: TextStyle(fontSize: 11)),
            value: target.muted,
            onChanged: (value) {
              _pushUndo();
              setState(() => target.muted = value);
              _saveProject();
            },
          ),
        if ((target.trackType == 'bgm' && group == 'Keyframe') ||
            ((target.trackType == 'aroll' || target.trackType == 'broll') &&
                group == 'Animate')) ...[
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              'Volume Keyframes',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
            ),
          ),
          Wrap(
            spacing: 4,
            children: [
              OutlinedButton(
                onPressed: () => _addVolumeKeyframe(target),
                child: const Text('+ KF', style: TextStyle(fontSize: 10)),
              ),
              OutlinedButton(
                onPressed: () => _stepVolumeKeyframe(target, -1),
                child: const Text('‹ Prev', style: TextStyle(fontSize: 10)),
              ),
              OutlinedButton(
                onPressed: () => _stepVolumeKeyframe(target, 1),
                child: const Text('Next ›', style: TextStyle(fontSize: 10)),
              ),
              OutlinedButton(
                onPressed: () => _deleteVolumeKeyframe(target),
                child: const Text('Delete KF', style: TextStyle(fontSize: 10)),
              ),
            ],
          ),
        ],
        if (group == 'Color' &&
            (target.trackType == 'aroll' ||
                target.trackType == 'broll' ||
                target.trackType == 'image' ||
                target.trackType == 'adj')) ...[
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
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Before / After', style: TextStyle(fontSize: 11)),
            value: _showBeforeAfter,
            onChanged: (value) => setState(() => _showBeforeAfter = value),
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Apply to All', style: TextStyle(fontSize: 11)),
            value: _applyToAdjLayer,
            onChanged: (value) => setState(() => _applyToAdjLayer = value),
          ),
          if (target.paramsSchema.isNotEmpty)
            OutlinedButton.icon(
              onPressed: () => _showParameterInspector(target),
              icon: const Icon(Icons.color_lens_outlined, size: 15),
              label: const Text('Advanced color controls', style: TextStyle(fontSize: 11)),
            ),
          OutlinedButton.icon(
            onPressed: () => setState(() {
              if (_isDesktop) {
                _desktopLeftTab = 5;
              } else {
                _mobileSheet = 'luts';
              }
            }),
            icon: const Icon(Icons.filter_vintage_rounded, size: 15),
            label: const Text('LUT library', style: TextStyle(fontSize: 11)),
          ),
        ],
        if ((target.trackType == 'image' || target.trackType == 'broll') &&
            group == 'Animate') ...[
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
              resetValue: 1.0,
            ),
            _buildSettingSlider(
              'Ken Burns end',
              target.kenBurns!.endScale.clamp(1.0, 3.0).toDouble(),
              1.0,
              3.0,
              (value) => target.kenBurns!.endScale = value,
              resetValue: 1.1,
            ),
          ],
        ],
        if (group == 'Edit')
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
              _duplicateSelectedClip();
            }),
            ActionChip(avatar: const Icon(Icons.ac_unit, size: 15), label: const Text('Freeze', style: TextStyle(fontSize: 11)), onPressed: _splitAtPlayhead),
            ActionChip(avatar: const Icon(Icons.delete_outline, size: 15, color: Color(0xFFFF4D6D)), label: const Text('Delete', style: TextStyle(fontSize: 11, color: Color(0xFFFF4D6D))), onPressed: _deleteSelectedClip),
          ],
        ),
        if (group == 'Audio' &&
            (target.trackType == 'bgm' ||
                target.trackType == 'aroll' ||
                target.trackType == 'broll'))
          _buildSettingSlider(
          'Volume (${(target.volume * 100).round()}%)',
          target.volume.clamp(0.0, 2.0).toDouble(),
          0.0,
          2.0,
          (value) => target.volume = value,
          resetValue: switch (target.trackType) {
            'bgm' => 0.45,
            'sfx' => 0.9,
            _ => 1.0,
          },
        ),
        if (group == 'Audio' &&
            (target.trackType == 'aroll' || target.trackType == 'broll'))
          _buildSettingSlider(
            'Fade In',
            target.fadeIn.clamp(0.0, 30.0).toDouble(),
            0.0,
            30.0,
            (value) => target.fadeIn = value,
          ),
        if (group == 'Audio' &&
            (target.trackType == 'aroll' || target.trackType == 'broll'))
          _buildSettingSlider(
            'Fade Out',
            target.fadeOut.clamp(0.0, 30.0).toDouble(),
            0.0,
            30.0,
            (value) => target.fadeOut = value,
          ),
        if ((target.trackType == 'aroll' ||
                target.trackType == 'broll' ||
                target.trackType == 'image' ||
                target.trackType == 'text') &&
            (group == 'Transform' || group == 'Layout'))
          _buildSettingSlider(
            'Scale',
            target.scale.clamp(0.2, 3.0).toDouble(),
            0.2,
            3.0,
            (value) => target.scale = value,
            resetValue: 1.0,
          ),
        if ((target.trackType == 'aroll' ||
                target.trackType == 'broll' ||
                target.trackType == 'image' ||
                target.trackType == 'text') &&
            (group == 'Transform' || group == 'Layout'))
          _buildSettingSlider(
            'Rotation',
            target.rotation.clamp(-math.pi, math.pi).toDouble(),
            -math.pi,
            math.pi,
            (value) => target.rotation = value,
          ),
        if ((target.trackType == 'aroll' ||
                target.trackType == 'broll' ||
                target.trackType == 'image' ||
                target.trackType == 'text') &&
            (group == 'Transform' || group == 'Layout'))
          _buildSettingSlider(
            'Opacity',
            target.opacity.clamp(0.0, 1.0).toDouble(),
            0.0,
            1.0,
            (value) => target.opacity = value,
            resetValue: 1.0,
          ),
        if ((group == 'Animate' && target.trackType == 'text') ||
            (group == 'Animate' &&
                (target.trackType == 'aroll' || target.trackType == 'broll')))
          SizedBox(
            height: 190,
            child: _buildAnimationsPanel(),
          ),
        if (group == 'Animate' &&
            (target.trackType == 'aroll' || target.trackType == 'broll'))
          SizedBox(
            height: 150,
            child: _buildTransitionsPanel(),
          ),
      ],
          ),
        ),
      ],
    );
  }

  Widget _buildInspectorGroupTabs(List<String> groups, String selected) {
    return Container(
      height: 36,
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Color(0x332DD4BF))),
      ),
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        children: groups.map((group) {
          final active = selected == group;
          return Padding(
            padding: const EdgeInsets.only(right: 5),
            child: InkWell(
              borderRadius: BorderRadius.circular(7),
              onTap: () => setState(() => _inspectorGroup = group),
              child: Container(
                constraints: const BoxConstraints(minWidth: 54),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: active ? const Color(0x2917D9F3) : const Color(0xFF0B0E16),
                  borderRadius: BorderRadius.circular(7),
                  border: Border.all(
                    color: active
                        ? const Color(0xAA00E5FF)
                        : const Color(0x332DD4BF),
                  ),
                ),
                child: Text(
                  group,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: active ? const Color(0xFF7DF3FF) : Colors.white70,
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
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
                                fillColor: const Color(0xFF0E1019),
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
                              fillColor: const Color(0xFF0E1019),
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
    ValueChanged<double> update, {
    double? resetValue,
  }) {
    return PrecisionSliderRow(
      label: label,
      value: value,
      min: min,
      max: max,
      step: (max - min) / 100,
      onChangeStart: (_) => _pushUndo(),
      onChanged: (next) => setState(() => update(next)),
      onChangeEnd: (_) => _saveProject(),
      resetValue: resetValue,
    );
  }

  // ==================== CAPCUT CENTER-LOCKED FILMSTRIP TIMELINE ====================
  Widget _buildCapCutTimeline() {
    return LayoutBuilder(
      builder: (ctx, box) {
        const railWidth = 68.0;
        const rulerHeight = 22.0;
        const trackHeight = 40.0;
        final totalSec = math.max(20.0, _proj.durationSec + 6.0).toDouble();
        final viewportWidth = math.max(0.0, box.maxWidth - railWidth).toDouble();
        final halfW = viewportWidth / 2;
        final contentWidth = totalSec * _pxPerSec + viewportWidth;
        final tracks = <_TimelineTrack>[
          _TimelineTrack(
            label: 'VID',
            lockKey: 'VID',
            clips: _proj.clips
                .where((clip) =>
                    clip.trackType == 'aroll' || clip.trackType == 'image')
                .toList(),
            color: const Color(0xFF25344D),
            isVideo: true,
          ),
          _TimelineTrack(
            label: 'M1',
            lockKey: 'M1',
            clips: _proj.clips.where((clip) => clip.trackType == 'broll').toList(),
            color: const Color(0xFF3A3220),
            isVideo: true,
          ),
          _TimelineTrack(
            label: 'T1',
            lockKey: 'T1',
            clips: _proj.clips
                .where((clip) =>
                    clip.trackType == 'text' ||
                    clip.trackType == 'gfx' ||
                    clip.trackType == 'graphics')
                .toList(),
            color: const Color(0xFF28223D),
          ),
          _TimelineTrack(
            label: 'CAM',
            lockKey: 'CAM',
            clips: _proj.clips.where((clip) => clip.trackType == 'adj').toList(),
            color: const Color(0xFF1C3A31),
          ),
          _TimelineTrack(
            label: 'BGM',
            lockKey: 'BGM',
            clips: _proj.clips.where((clip) => clip.trackType == 'bgm').toList(),
            color: const Color(0xFF084263),
            isAudio: true,
          ),
          _TimelineTrack(
            label: 'SFX',
            lockKey: 'SFX',
            clips: _proj.clips.where((clip) => clip.trackType == 'sfx').toList(),
            color: const Color(0xFF3A1E2B),
            isAudio: true,
          ),
        ];
        return Container(
          color: const Color(0xFF04050A),
          child: Stack(
            children: [
              Row(
                children: [
                  SizedBox(
                    width: railWidth,
                    child: Column(
                      children: [
                        const SizedBox(
                          height: rulerHeight,
                          child: Center(
                            child: Text(
                              'TRACK',
                              style: TextStyle(
                                color: Colors.white38,
                                fontSize: 8,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                        ),
                        ...tracks.map((track) => SizedBox(
                              height: trackHeight,
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: 25,
                                    child: Text(
                                      track.label,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: Colors.white70,
                                        fontSize: 9,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                  _trackControl(
                                    'M',
                                    active: track.clips.isNotEmpty &&
                                        track.clips.every((clip) => clip.muted),
                                    onTap: track.clips.isEmpty
                                        ? null
                                        : () => _toggleTrackMute(track),
                                  ),
                                  _trackControl(
                                    'L',
                                    active: _lockedTracks.contains(track.lockKey),
                                    onTap: () => setState(() {
                                      if (!_lockedTracks.remove(track.lockKey)) {
                                        _lockedTracks.add(track.lockKey);
                                      }
                                    }),
                                  ),
                                ],
                              ),
                            )),
                      ],
                    ),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                        controller: _tlScroll,
                        scrollDirection: Axis.horizontal,
                        child: SizedBox(
                          width: contentWidth,
                          height: rulerHeight + tracks.length * trackHeight,
                          child: Stack(
                            children: [
                              Positioned.fill(
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: _clearClipSelection,
                                ),
                              ),
                              Positioned(
                                left: halfW,
                                top: 0,
                                height: rulerHeight,
                                width: totalSec * _pxPerSec,
                                child: _buildTimeRuler(totalSec),
                              ),
                              for (var index = 0; index < tracks.length; index++)
                                tracks[index].isVideo
                                    ? _buildMainFilmstripRow(
                                        tracks[index].clips,
                                        top: rulerHeight + index * trackHeight,
                                        leftOffset: halfW,
                                        contentWidth: contentWidth,
                                        track: tracks[index],
                                      )
                                    : _buildSlimTrack(
                                        tracks[index].clips,
                                        tracks[index].color,
                                        top: rulerHeight + index * trackHeight,
                                        leftOffset: halfW,
                                        contentWidth: contentWidth,
                                        track: tracks[index],
                                      ),
                            ],
                          ),
                        ),
                    ),
                  ),
                ],
              ),
              Positioned(
                left: railWidth + halfW - 1,
                top: 0,
                bottom: 0,
                child: IgnorePointer(
                  child: Column(
                    children: [
                      Container(
                        width: 0,
                        height: 0,
                        decoration: const BoxDecoration(
                          border: Border(
                            left: BorderSide(color: Colors.transparent, width: 6),
                            right: BorderSide(color: Colors.transparent, width: 6),
                            top: BorderSide(color: Colors.white, width: 8),
                          ),
                        ),
                      ),
                      Expanded(child: Container(width: 2, color: Colors.white)),
                    ],
                  ),
                ),
              ),
              if (_draggingClipId != null)
                Positioned(
                  top: 8,
                  right: 12,
                  child: AnimatedContainer(
                    key: _trashDropZoneKey,
                    duration: const Duration(milliseconds: 120),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                    decoration: BoxDecoration(
                      color: _dragOverTrash
                          ? const Color(0xFFFF4D6D)
                          : const Color(0xCCFF4D6D),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.white54),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.delete_outline_rounded, size: 17),
                        SizedBox(width: 5),
                        Text(
                          'Drop to delete',
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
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

  Widget _buildTimeRuler(double totalSec) {
    final tickSeconds = _pxPerSec >= 60.0 ? 1.0 : 2.0;
    final tickCount = (totalSec / tickSeconds).floor();
    return Row(
      children: List.generate(
        tickCount,
        (index) {
          final time = index * tickSeconds;
          final overlapsPlayhead =
              (time - _playhead).abs() <= math.max(0.5, 28.0 / _pxPerSec);
          return SizedBox(
            width: tickSeconds * _pxPerSec,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                overlapsPlayhead ? '' : _fmtTime(time),
                style: const TextStyle(
                  color: Colors.white54,
                  fontSize: 9,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _trackControl(
    String label, {
    required bool active,
    required VoidCallback? onTap,
  }) =>
      SizedBox(
        width: 20,
        child: InkWell(
          onTap: onTap,
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                color: active ? const Color(0xFF00E5FF) : Colors.white38,
                fontSize: 8,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ),
      );

  void _toggleTrackMute(_TimelineTrack track) {
    if (track.clips.isEmpty) return;
    _pushUndo();
    final mute = !track.clips.every((clip) => clip.muted);
    setState(() {
      for (final clip in track.clips) {
        clip.muted = mute;
      }
    });
    _saveProject();
  }

  void _moveClipTo(TimelineClip clip, double requestedStart) {
    final duration = clip.end - clip.start;
    var nextStart = math.max(0.0, requestedStart).toDouble();
    final snapPoints = <double>[
      _playhead,
      for (final other in _proj.clips.where((other) => other.id != clip.id))
        other.start,
      for (final other in _proj.clips.where((other) => other.id != clip.id))
        other.end,
    ];
    for (final point in snapPoints) {
      if ((point - nextStart).abs() <= 0.12) {
        nextStart = point;
        break;
      }
    }
    setState(() {
      clip.start = nextStart;
      clip.end = nextStart + duration;
      _selectedClipId = clip.id;
      _playhead = _clampPlayhead(_playhead);
    });
  }

  bool _isOverTrash(Offset globalPosition) {
    final renderObject = _trashDropZoneKey.currentContext?.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) return false;
    final local = renderObject.globalToLocal(globalPosition);
    return Rect.fromLTWH(0, 0, renderObject.size.width, renderObject.size.height)
        .contains(local);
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
      _playhead = _clampPlayhead(_playhead);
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
        onHorizontalDragStart: (_) {
          if (!_lockedTracks.contains(_trackKeyForClip(clip))) _pushUndo();
        },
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

  String _trackKeyForClip(TimelineClip clip) => switch (clip.trackType) {
        'aroll' || 'image' => 'VID',
        'broll' => 'M1',
        'text' || 'gfx' || 'graphics' => 'T1',
        'adj' => 'CAM',
        'bgm' => 'BGM',
        'sfx' => 'SFX',
        _ => 'VID',
      };

  Widget _buildMainFilmstripRow(
    List<TimelineClip> clips, {
    required double top,
    required double leftOffset,
    required double contentWidth,
    required _TimelineTrack track,
  }) =>
      _buildTimelineTrack(
        clips,
        top: top,
        leftOffset: leftOffset,
        contentWidth: contentWidth,
        track: track,
        isVideo: true,
      );

  Widget _buildSlimTrack(
    List<TimelineClip> clips,
    Color color, {
    required double top,
    required double leftOffset,
    required double contentWidth,
    required _TimelineTrack track,
  }) =>
      _buildTimelineTrack(
        clips,
        top: top,
        leftOffset: leftOffset,
        contentWidth: contentWidth,
        track: track,
        isVideo: false,
        color: color,
      );

  Widget _buildTimelineTrack(
    List<TimelineClip> clips, {
    required double top,
    required double leftOffset,
    required double contentWidth,
    required _TimelineTrack track,
    required bool isVideo,
    Color color = const Color(0xFF25344D),
  }) =>
      Positioned(
        left: 0,
        top: top,
        width: contentWidth,
        height: 40,
        child: DecoratedBox(
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: Color(0x17FFFFFF))),
          ),
          child: Stack(
            clipBehavior: Clip.hardEdge,
            children: clips.map((clip) {
              final width = math.max(
                1.0,
                (clip.end - clip.start) * _pxPerSec,
              ).toDouble();
              final selected = clip.id == _selectedClipId;
              final thumbs = _thumbCache[clip.mediaUri] ?? const <String>[];
              final locked = _lockedTracks.contains(track.lockKey);
              return Positioned(
                left: leftOffset + clip.start * _pxPerSec,
                top: 3,
                width: width,
                height: 34,
                child: GestureDetector(
                  onTap: () => _selectClip(clip),
                  onLongPressStart: locked
                      ? null
                      : (_) {
                          if (_playing) _pausePlayback();
                          _pushUndo();
                          _dragOriginalStart = clip.start;
                          _selectClip(clip);
                          setState(() => _draggingClipId = clip.id);
                        },
                  onLongPressMoveUpdate: locked
                      ? null
                      : (details) {
                          final overTrash = _isOverTrash(details.globalPosition);
                          if (overTrash != _dragOverTrash) {
                            setState(() => _dragOverTrash = overTrash);
                          }
                          if (!overTrash && _dragOriginalStart != null) {
                            _moveClipTo(
                              clip,
                              _dragOriginalStart! +
                                  details.offsetFromOrigin.dx / _pxPerSec,
                            );
                          }
                        },
                  onLongPressEnd: locked
                      ? null
                      : (_) {
                          final dropDelete = _dragOverTrash;
                          setState(() {
                            _draggingClipId = null;
                            _dragOriginalStart = null;
                            _dragOverTrash = false;
                            if (dropDelete) {
                              _proj.clips.removeWhere(
                                (item) => item.id == clip.id,
                              );
                              _selectedClipId = null;
                              _mobileSheet = 'none';
                            }
                          });
                          _saveProject();
                          _syncVideoPlayerToPlayhead();
                        },
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: color.withValues(
                              alpha: track.isAudio ? 0.62 : 0.82,
                            ),
                            border: Border.all(
                              color: selected
                                  ? const Color(0xFF00E5FF)
                                  : color.withValues(alpha: 0.95),
                              width: selected ? 2 : 1,
                            ),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              if (isVideo &&
                                  clip.trackType == 'image' &&
                                  File(clip.mediaUri).existsSync())
                                Image.file(
                                  File(clip.mediaUri),
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) =>
                                      ColoredBox(color: color),
                                )
                              else if (isVideo && thumbs.isNotEmpty)
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: List.generate(
                                    (width / 48).ceil().clamp(1, 64).toInt(),
                                    (index) => SizedBox(
                                      width: 48,
                                      height: 34,
                                      child: Image.file(
                                        File(thumbs[
                                            index % thumbs.length]),
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, __, ___) =>
                                            ColoredBox(color: color),
                                      ),
                                    ),
                                  ),
                                ),
                              if (_waveformCache[clip.mediaUri]
                                  case final samples?)
                                Positioned(
                                  left: 0,
                                  right: 0,
                                  bottom: 0,
                                  height: 10,
                                  child: IgnorePointer(
                                    child: CustomPaint(
                                      painter: _WaveformPainter(
                                        samples,
                                        Colors.white.withValues(alpha: 0.42),
                                      ),
                                    ),
                                  ),
                                ),
                              Align(
                                alignment: Alignment.centerLeft,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                  ),
                                  child: Text(
                                    clip.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 9,
                                      fontWeight: FontWeight.w700,
                                      shadows: [
                                        Shadow(
                                          color: Colors.black87,
                                          blurRadius: 3,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              if (_waveformErrors[clip.mediaUri]
                                  case final error?)
                                Align(
                                  alignment: Alignment.topRight,
                                  child: Tooltip(
                                    message: error,
                                    child: const Icon(
                                      Icons.warning_amber_rounded,
                                      size: 11,
                                      color: Colors.amber,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      if (selected && !locked) ...[
                        _trimHandle(clip, 34, trimLeft: true),
                        _trimHandle(clip, 34, trimLeft: false),
                      ],
                    ],
                  ),
                ),
              );
            }).toList(),
          ),
        ),
      );
}

class _TimelineTrack {
  final String label;
  final String lockKey;
  final List<TimelineClip> clips;
  final Color color;
  final bool isVideo;
  final bool isAudio;

  const _TimelineTrack({
    required this.label,
    required this.lockKey,
    required this.clips,
    required this.color,
    this.isVideo = false,
    this.isAudio = false,
  });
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

class _PreviewGuidePainter extends CustomPainter {
  final bool showSafeZones;
  final bool portrait;

  const _PreviewGuidePainter({
    required this.showSafeZones,
    required this.portrait,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final framePaint = Paint()
      ..color = const Color(0x477DF3FF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    canvas.drawRect(
      Rect.fromLTWH(
        0.5,
        0.5,
        math.max(0.0, size.width - 1),
        math.max(0.0, size.height - 1),
      ),
      framePaint,
    );
    if (!showSafeZones) return;

    final guidePaint = Paint()
      ..color = const Color(0x3DFFFFFF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.7;
    for (var index = 1; index < 3; index++) {
      final x = size.width * index / 3;
      final y = size.height * index / 3;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), guidePaint);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), guidePaint);
    }

    final safeRect = portrait
        ? Rect.fromLTWH(
            size.width * 0.08,
            size.height * 0.12,
            size.width * 0.72,
            size.height * 0.68,
          )
        : Rect.fromLTWH(
            size.width * 0.1,
            size.height * 0.1,
            size.width * 0.8,
            size.height * 0.8,
          );
    final safePaint = Paint()
      ..color = const Color(0x667DF3FF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.9;
    canvas.drawRect(safeRect, safePaint);
    if (portrait) {
      canvas.drawLine(
        Offset(size.width * 0.8, size.height * 0.12),
        Offset(size.width * 0.8, size.height * 0.8),
        safePaint,
      );
      canvas.drawLine(
        Offset(size.width * 0.08, size.height * 0.8),
        Offset(size.width * 0.8, size.height * 0.8),
        safePaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _PreviewGuidePainter oldDelegate) =>
      showSafeZones != oldDelegate.showSafeZones || portrait != oldDelegate.portrait;
}

class _MaterialsSectionTitle extends StatelessWidget {
  final String title;

  const _MaterialsSectionTitle({required this.title});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 8, 2, 6),
        child: Text(
          title,
          style: const TextStyle(
            color: Color(0xFF7DF3FF),
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.8,
          ),
        ),
      );
}

class _MaterialsEmptyState extends StatelessWidget {
  final String message;

  const _MaterialsEmptyState({required this.message});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 14),
        child: Text(
          message,
          style: const TextStyle(color: Colors.white54, fontSize: 12),
        ),
      );
}

class _MaterialSlotCard extends StatelessWidget {
  final String title;
  final String description;
  final String prompt;
  final String status;
  final bool isNeeded;
  final List<Widget> actions;

  const _MaterialSlotCard({
    required this.title,
    required this.description,
    required this.prompt,
    required this.status,
    required this.isNeeded,
    required this.actions,
  });

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(11),
        decoration: BoxDecoration(
          color: const Color(0xFF0E1019),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0x29FFFFFF)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: isNeeded
                        ? const Color(0x29FF4D6D)
                        : const Color(0x292DD4BF),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    status,
                    style: TextStyle(
                      color: isNeeded
                          ? const Color(0xFFFF7890)
                          : const Color(0xFF2DD4BF),
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              description,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white60, fontSize: 11),
            ),
            if (prompt.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                prompt,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white54, fontSize: 10),
              ),
            ],
            const SizedBox(height: 4),
            Wrap(spacing: 2, runSpacing: 0, children: actions),
          ],
        ),
      );
}

class PrecisionSliderRow extends StatelessWidget {
      final String label;
      final double value;
      final double min;
      final double max;
      final double step;
      final double? resetValue;
      final ValueChanged<double>? onChangeStart;
      final ValueChanged<double> onChanged;
      final ValueChanged<double>? onChangeEnd;

      const PrecisionSliderRow({
        super.key,
        required this.label,
        required this.value,
        required this.min,
        required this.max,
        required this.step,
        required this.onChanged,
        this.onChangeStart,
        this.resetValue,
        this.onChangeEnd,
      });

      double _clamp(double next) => next.clamp(min, max).toDouble();

      void _setAndCommit(double next) {
        final bounded = _clamp(next);
        onChangeStart?.call(bounded);
        onChanged(bounded);
        onChangeEnd?.call(bounded);
      }

      @override
      Widget build(BuildContext context) {
        final boundedValue = _clamp(value);
        final reset = _clamp(
          resetValue ?? (min <= 0.0 && max >= 0.0 ? 0.0 : min),
        );
        return Row(
          children: [
            SizedBox(
              width: 76,
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 10),
              ),
            ),
            SizedBox(
              width: 28,
              height: 28,
              child: IconButton(
                tooltip: 'Decrease $label',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(width: 28, height: 28),
                onPressed: boundedValue <= min
                    ? null
                    : () => _setAndCommit(boundedValue - step),
                icon: const Icon(Icons.remove_rounded, size: 15),
              ),
            ),
            Expanded(
              child: Slider(
                activeColor: const Color(0xFF00E5FF),
                value: boundedValue,
                min: min,
                max: max,
                onChangeStart: onChangeStart,
                onChanged: onChanged,
                onChangeEnd: onChangeEnd,
              ),
            ),
            SizedBox(
              width: 28,
              height: 28,
              child: IconButton(
                tooltip: 'Increase $label',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(width: 28, height: 28),
                onPressed: boundedValue >= max
                    ? null
                    : () => _setAndCommit(boundedValue + step),
                icon: const Icon(Icons.add_rounded, size: 15),
              ),
            ),
            Container(
              width: 42,
              margin: const EdgeInsets.symmetric(horizontal: 3),
              padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0x2900E5FF),
                borderRadius: BorderRadius.circular(5),
              ),
              child: Text(
                boundedValue.toStringAsFixed(2),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFF7DF3FF),
                  fontSize: 9,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            TextButton(
              onPressed: boundedValue == reset ? null : () => _setAndCommit(reset),
              style: TextButton.styleFrom(
                minimumSize: const Size(44, 30),
                padding: EdgeInsets.zero,
              ),
              child: const Text('Reset', style: TextStyle(fontSize: 9)),
            ),
          ],
        );
      }
}
