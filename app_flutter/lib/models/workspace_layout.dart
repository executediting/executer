import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';

class WorkspaceLayout {
  String id;
  String name;
  double leftPanelRatio;
  double rightPanelRatio;
  double timelineHeightRatio;
  int activeLeftTab;
  int activeRightTab;

  WorkspaceLayout({
    String? id,
    required this.name,
    double? leftPanelRatio,
    double? rightPanelRatio,
    double? timelineHeightRatio,
    double? leftPanelFraction,
    double? rightPanelFraction,
    double? bottomTimelineFraction,
    this.activeLeftTab = 0,
    this.activeRightTab = 0,
  })  : id = id ?? name,
        leftPanelRatio = leftPanelRatio ?? leftPanelFraction ?? 0.24,
        rightPanelRatio = rightPanelRatio ?? rightPanelFraction ?? 0.24,
        timelineHeightRatio =
            timelineHeightRatio ?? bottomTimelineFraction ?? 0.36;

  double get leftPanelFraction => leftPanelRatio;
  double get rightPanelFraction => rightPanelRatio;
  double get bottomTimelineFraction => timelineHeightRatio;

  WorkspaceLayout copyWith({
    String? id,
    String? name,
    double? leftPanelRatio,
    double? rightPanelRatio,
    double? timelineHeightRatio,
  }) =>
      WorkspaceLayout(
        id: id ?? this.id,
        name: name ?? this.name,
        leftPanelRatio: leftPanelRatio ?? this.leftPanelRatio,
        rightPanelRatio: rightPanelRatio ?? this.rightPanelRatio,
        timelineHeightRatio: timelineHeightRatio ?? this.timelineHeightRatio,
        activeLeftTab: activeLeftTab,
        activeRightTab: activeRightTab,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'leftPanelFraction': leftPanelRatio,
        'rightPanelFraction': rightPanelRatio,
        'bottomTimelineFraction': timelineHeightRatio,
        'activeLeftTab': activeLeftTab,
        'activeRightTab': activeRightTab,
      };

  factory WorkspaceLayout.fromJson(Map<String, dynamic> j) => WorkspaceLayout(
        id: (j['id'] as String?) ?? (j['name'] as String?) ?? 'Editing',
        name: (j['name'] as String?) ?? 'Editing',
        leftPanelRatio: ((j['leftPanelFraction'] as num?)?.toDouble() ?? 0.24).clamp(0.14, 0.40).toDouble(),
        rightPanelRatio: ((j['rightPanelFraction'] as num?)?.toDouble() ?? 0.24).clamp(0.14, 0.40).toDouble(),
        timelineHeightRatio: ((j['bottomTimelineFraction'] as num?)?.toDouble() ?? 0.36).clamp(0.22, 0.60).toDouble(),
        activeLeftTab: (j['activeLeftTab'] as num?)?.toInt() ?? 0,
        activeRightTab: (j['activeRightTab'] as num?)?.toInt() ?? 0,
      );

  static List<WorkspaceLayout> defaults() => [
        WorkspaceLayout(name: 'Editing', leftPanelRatio: 0.24, rightPanelRatio: 0.24, timelineHeightRatio: 0.36, activeLeftTab: 0, activeRightTab: 0),
        WorkspaceLayout(name: 'Color & LUTs', leftPanelRatio: 0.26, rightPanelRatio: 0.28, timelineHeightRatio: 0.30, activeLeftTab: 3, activeRightTab: 0),
        WorkspaceLayout(name: 'Audio & Captions', leftPanelRatio: 0.24, rightPanelRatio: 0.26, timelineHeightRatio: 0.40, activeLeftTab: 2, activeRightTab: 1),
      ];

  static List<WorkspaceLayout> builtInPresets() => defaults();
}

typedef DesktopWorkspaceLayout = WorkspaceLayout;

class WorkspaceLayoutStore {
  Future<File> _file() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/ExecutorStudioV2');
    if (!await dir.exists()) await dir.create(recursive: true);
    return File('${dir.path}/workspace_layouts.json');
  }

  Future<List<WorkspaceLayout>> loadAll() async {
    try {
      final f = await _file();
      if (await f.exists()) {
        final list = jsonDecode(await f.readAsString()) as List;
        if (list.isNotEmpty) {
          return list.map((e) => WorkspaceLayout.fromJson(Map<String, dynamic>.from(e as Map))).toList();
        }
      }
    } catch (_) {}
    return WorkspaceLayout.defaults();
  }

  Future<void> saveAll(List<WorkspaceLayout> layouts) async {
    final f = await _file();
    await f.writeAsString(jsonEncode(layouts.map((l) => l.toJson()).toList()));
  }
}
