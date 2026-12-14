enum ProxyMode { auto, original, p720, p480 }

enum ExportResolution { p720, p1080, p1440_2k, p2160_4k }

enum ExportCodec { h264, h265 }

enum ClipOrigin { manual, ai }

enum PluginKind { glTransition, isfShader, cubeLut, lottie, ofxDesktop, vst3Desktop }

class PluginItem {
  final String id;
  final String name;
  final PluginKind kind;
  final String path;
  final bool desktopOnly;

  const PluginItem({
    required this.id,
    required this.name,
    required this.kind,
    required this.path,
    this.desktopOnly = false,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'kind': kind.name,
        'path': path,
        'desktopOnly': desktopOnly,
      };
  factory PluginItem.fromJson(Map<String, dynamic> j) => PluginItem(
        id: j['id'] as String,
        name: j['name'] as String,
        kind: PluginKind.values.firstWhere((e) => e.name == j['kind'], orElse: () => PluginKind.glTransition),
        path: (j['path'] as String?) ?? '',
        desktopOnly: (j['desktopOnly'] as bool?) ?? false,
      );
}

class KeyframePoint {
  double time;
  double value;
  String easing;

  KeyframePoint({required this.time, required this.value, this.easing = 'linear'});

  Map<String, dynamic> toJson() => {'time': time, 'value': value, 'easing': easing};
  factory KeyframePoint.fromJson(Map<String, dynamic> j) => KeyframePoint(
        time: (j['time'] as num).toDouble(),
        value: (j['value'] as num).toDouble(),
        easing: (j['easing'] as String?) ?? 'linear',
      );
}

class TimelineClip {
  static const videoLayouts = <String>[
    'fullscreen',
    'pip',
    'pip-circle',
    'split-left',
    'split-right',
    'split-top',
    'split-bottom',
  ];

  static String normalizeLayout(Object? value) {
    final normalizedLayout = switch (value) {
      'full' => 'fullscreen',
      'pip_circle' => 'pip-circle',
      'split_left' => 'split-left',
      'split_right' => 'split-right',
      'split_top' => 'split-top',
      'split_bottom' => 'split-bottom',
      final String rawLayout => rawLayout,
      _ => 'fullscreen',
    };
    return videoLayouts.contains(normalizedLayout) ? normalizedLayout : 'fullscreen';
  }

  final String id;
  final String trackType; // aroll | broll | adj | bgm | sfx | text
  final String mediaUri;
  String label;
  double start;
  double end;
  double inPoint;
  double volume;
  double speed;
  bool muted;
  bool duckingEnabled;
  String layout; // fullscreen | pip | pip-circle | split-left | split-right | split-top | split-bottom
  String transition;
  double transitionDuration;
  String inAnimation;
  String outAnimation;
  String comboAnimation;
  double animDuration;
  String lutPath;
  double posX;
  double posY;
  double scale;
  double rotation;
  double opacity;
  double brightness;
  double contrast;
  double saturation;
  double warmth;
  double vignette;
  String textContent;
  double textX;
  double textY;
  double fontSizeRatio;
  String fontId;
  String textStyleId;
  String textAnimId;
  ClipOrigin origin;
  List<KeyframePoint> volumeKeyframes;

  TimelineClip({
    required this.id,
    required this.trackType,
    required this.mediaUri,
    required this.label,
    required this.start,
    required this.end,
    this.inPoint = 0,
    this.volume = 1.0,
    this.speed = 1.0,
    this.muted = false,
    this.duckingEnabled = true,
    this.layout = 'fullscreen',
    this.transition = 'cut',
    this.transitionDuration = 0.5,
    this.inAnimation = '',
    this.outAnimation = '',
    this.comboAnimation = '',
    this.animDuration = 0.5,
    this.lutPath = '',
    this.posX = 0.0,
    this.posY = 0.0,
    this.scale = 1.0,
    this.rotation = 0.0,
    this.opacity = 1.0,
    this.brightness = 0.0,
    this.contrast = 1.0,
    this.saturation = 1.0,
    this.warmth = 0.0,
    this.vignette = 0.0,
    this.textContent = '',
    this.textX = 0.5,
    this.textY = 0.78,
    this.fontSizeRatio = 0.055,
    this.fontId = 'font_001',
    this.textStyleId = 'tstyle_001',
    this.textAnimId = 'tanim_001',
    this.origin = ClipOrigin.manual,
    List<KeyframePoint>? volumeKeyframes,
  }) : volumeKeyframes = volumeKeyframes ?? [];

  bool get isAdjustmentLayer => trackType == 'adj';

  Map<String, dynamic> toJson() => {
        'id': id,
        'trackType': trackType,
        'mediaUri': mediaUri,
        'label': label,
        'start': start,
        'end': end,
        'inPoint': inPoint,
        'volume': volume,
        'speed': speed,
        'muted': muted,
        'duckingEnabled': duckingEnabled,
        'layout': layout,
        'transition': transition,
        'transitionDuration': transitionDuration,
        'inAnimation': inAnimation,
        'outAnimation': outAnimation,
        'comboAnimation': comboAnimation,
        'animDuration': animDuration,
        'lutPath': lutPath,
        'posX': posX,
        'posY': posY,
        'scale': scale,
        'rotation': rotation,
        'opacity': opacity,
        'brightness': brightness,
        'contrast': contrast,
        'saturation': saturation,
        'warmth': warmth,
        'vignette': vignette,
        'textContent': textContent,
        'textX': textX,
        'textY': textY,
        'fontSizeRatio': fontSizeRatio,
        'fontId': fontId,
        'textStyleId': textStyleId,
        'textAnimId': textAnimId,
        'origin': origin.name,
        'volumeKeyframes': volumeKeyframes.map((k) => k.toJson()).toList(),
      };

  factory TimelineClip.fromJson(Map<String, dynamic> j) => TimelineClip(
        id: j['id'] as String,
        trackType: j['trackType'] as String,
        mediaUri: (j['mediaUri'] as String?) ?? '',
        label: (j['label'] as String?) ?? 'Clip',
        start: (j['start'] as num).toDouble(),
        end: (j['end'] as num).toDouble(),
        inPoint: (j['inPoint'] as num?)?.toDouble() ?? 0,
        volume: (j['volume'] as num?)?.toDouble() ?? 1.0,
        speed: (j['speed'] as num?)?.toDouble() ?? 1.0,
        muted: (j['muted'] as bool?) ?? false,
        duckingEnabled: (j['duckingEnabled'] as bool?) ?? true,
        layout: normalizeLayout(j['layout']),
        transition: (j['transition'] as String?) ?? 'cut',
        transitionDuration: (j['transitionDuration'] as num?)?.toDouble() ?? 0.5,
        inAnimation: (j['inAnimation'] as String?) ?? '',
        outAnimation: (j['outAnimation'] as String?) ?? '',
        comboAnimation: (j['comboAnimation'] as String?) ?? '',
        animDuration: (j['animDuration'] as num?)?.toDouble() ?? 0.5,
        lutPath: (j['lutPath'] as String?) ?? '',
        posX: (j['posX'] as num?)?.toDouble() ?? 0.0,
        posY: (j['posY'] as num?)?.toDouble() ?? 0.0,
        scale: (j['scale'] as num?)?.toDouble() ?? 1.0,
        rotation: (j['rotation'] as num?)?.toDouble() ?? 0.0,
        opacity: (j['opacity'] as num?)?.toDouble() ?? 1.0,
        brightness: (j['brightness'] as num?)?.toDouble() ?? 0.0,
        contrast: (j['contrast'] as num?)?.toDouble() ?? 1.0,
        saturation: (j['saturation'] as num?)?.toDouble() ?? 1.0,
        warmth: (j['warmth'] as num?)?.toDouble() ?? 0.0,
        vignette: (j['vignette'] as num?)?.toDouble() ?? 0.0,
        textContent: (j['textContent'] as String?) ?? '',
        textX: (j['textX'] as num?)?.toDouble() ??
            (j['trackType'] == 'text'
                ? 0.5 + ((j['posX'] as num?)?.toDouble() ?? 0.0)
                : 0.5),
        textY: (j['textY'] as num?)?.toDouble() ??
            (j['trackType'] == 'text'
                ? 0.78 + ((j['posY'] as num?)?.toDouble() ?? 0.0)
                : 0.78),
        fontSizeRatio: (j['fontSizeRatio'] as num?)?.toDouble() ?? 0.055,
        fontId: (j['fontId'] as String?) ?? 'font_001',
        textStyleId: (j['textStyleId'] as String?) ?? 'tstyle_001',
        textAnimId: (j['textAnimId'] as String?) ?? 'tanim_001',
        origin: (j['origin'] == 'ai') ? ClipOrigin.ai : ClipOrigin.manual,
        volumeKeyframes: ((j['volumeKeyframes'] as List?) ?? [])
            .map((e) => KeyframePoint.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
      );
}

class VideoProject {
  static const aspectRatios = <String>['16:9', '9:16', '1:1', '4:5', '21:9'];

  final String id;
  String title;
  DateTime updatedAt;
  String aspectRatio; // '16:9', '9:16', '1:1', '4:5', '21:9'
  ProxyMode proxyMode;
  ExportResolution exportResolution;
  int exportFps;
  int exportBitrateMbps;
  ExportCodec exportCodec;
  List<TimelineClip> clips;

  VideoProject({
    required this.id,
    required this.title,
    required this.updatedAt,
    this.aspectRatio = '9:16',
    this.proxyMode = ProxyMode.auto,
    this.exportResolution = ExportResolution.p1080, // Always 1080p default on Phone & Desktop
    this.exportFps = 30,
    this.exportBitrateMbps = 15,
    this.exportCodec = ExportCodec.h264,
    List<TimelineClip>? clips,
  }) : clips = clips ?? [];

  double get durationSec => clips.isEmpty ? 0.0 : clips.map((c) => c.end).reduce((a, b) => a > b ? a : b);

  static String resLabel(ExportResolution r) {
    switch (r) {
      case ExportResolution.p720:
        return '720p';
      case ExportResolution.p1080:
        return '1080p';
      case ExportResolution.p1440_2k:
        return '2K';
      case ExportResolution.p2160_4k:
        return '4K';
    }
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'updatedAt': updatedAt.toIso8601String(),
        'aspectRatio': aspectRatio,
        'proxyMode': proxyMode.name,
        'exportResolution': exportResolution.name,
        'exportFps': exportFps,
        'exportBitrateMbps': exportBitrateMbps,
        'exportCodec': exportCodec.name,
        'clips': clips.map((c) => c.toJson()).toList(),
      };

  factory VideoProject.fromJson(Map<String, dynamic> j) => VideoProject(
        id: j['id'] as String,
        title: (j['title'] as String?) ?? 'Untitled Project',
        updatedAt: DateTime.tryParse((j['updatedAt'] as String?) ?? '') ?? DateTime.now(),
        aspectRatio: aspectRatios.contains(j['aspectRatio'])
            ? j['aspectRatio'] as String
            : '9:16',
        proxyMode: ProxyMode.values.firstWhere((e) => e.name == j['proxyMode'], orElse: () => ProxyMode.auto),
        exportResolution: ExportResolution.values.firstWhere((e) => e.name == j['exportResolution'], orElse: () => ExportResolution.p1080),
        exportFps: (j['exportFps'] as num?)?.toInt() ?? 30,
        exportBitrateMbps: (j['exportBitrateMbps'] as num?)?.toInt() ?? 15,
        exportCodec: ExportCodec.values.firstWhere((e) => e.name == j['exportCodec'], orElse: () => ExportCodec.h264),
        clips: ((j['clips'] as List?) ?? [])
            .map((e) => TimelineClip.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
      );
}
