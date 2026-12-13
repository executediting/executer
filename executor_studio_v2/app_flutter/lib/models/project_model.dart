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
  String easing; // linear | easeInOut

  KeyframePoint({required this.time, required this.value, this.easing = 'linear'});

  Map<String, dynamic> toJson() => {'time': time, 'value': value, 'easing': easing};
  factory KeyframePoint.fromJson(Map<String, dynamic> j) => KeyframePoint(
        time: (j['time'] as num).toDouble(),
        value: (j['value'] as num).toDouble(),
        easing: (j['easing'] as String?) ?? 'linear',
      );
}

class TimelineClip {
  final String id;
  final String trackType; // aroll | broll | bgm | sfx | text
  final String mediaUri;
  final String label;
  double start;
  double end;
  double inPoint;
  double volume;
  double speed;
  String layout; // fullscreen | pip | pip-circle | split-left | split-right | split-top | split-bottom
  String transition;
  String lutPath;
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
    this.layout = 'fullscreen',
    this.transition = 'cut',
    this.lutPath = '',
    this.origin = ClipOrigin.manual,
    List<KeyframePoint>? volumeKeyframes,
  }) : volumeKeyframes = volumeKeyframes ?? [];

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
        'layout': layout,
        'transition': transition,
        'lutPath': lutPath,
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
        layout: (j['layout'] as String?) ?? 'fullscreen',
        transition: (j['transition'] as String?) ?? 'cut',
        lutPath: (j['lutPath'] as String?) ?? '',
        origin: (j['origin'] == 'ai') ? ClipOrigin.ai : ClipOrigin.manual,
        volumeKeyframes: ((j['volumeKeyframes'] as List?) ?? [])
            .map((e) => KeyframePoint.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
      );
}

class VideoProject {
  final String id;
  String title;
  DateTime updatedAt;
  String aspectRatio;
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
        aspectRatio: (j['aspectRatio'] as String?) ?? '9:16',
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
