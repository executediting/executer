import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';

class DesktopWorkspaceLayout {
  String name;
  double leftPanelFraction;     // Media / Plugins / Audio Library
  double rightPanelFraction;    // Inspector / Effects / AI Assist
  double bottomTimelineFraction;// Timeline height fraction
  int activeLeftTab;            // 0: Media, 1: Transitions, 2: Audio/SFX, 3: Plugins/LUTs
  int activeRightTab;           // 0: Inspector, 1: Captions, 2: AI Assist

  DesktopWorkspaceLayout({
    required this.name,
    this.leftPanelFraction = 0.24,
    this.rightPanelFraction = 0.24,
    this.bottomTimelineFraction = 0.36,
    this.activeLeftTab = 0,
    this.activeRightTab = 0,
  });

  DesktopWorkspaceLayout copyWith({String? name}) => DesktopWorkspaceLayout(
        name: name ?? this.name,
        leftPanelFraction: leftPanelFraction,
        rightPanelFraction: rightPanelFraction,
        bottomTimelineFraction: bottomTimelineFraction,
        activeLeftTab: activeLeftTab,
        activeRightTab: activeRightTab,
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'leftPanelFraction': leftPanelFraction,
        'rightPanelFraction': rightPanelFraction,
        'bottomTimelineFraction': bottomTimelineFraction,
        'activeLeftTab': activeLeftTab,
        'activeRightTab': activeRightTab,
      };

  factory DesktopWorkspaceLayout.fromJson(Map<String, dynamic> j) => DesktopWorkspaceLayout(
        name: (j['name'] as String?) ?? 'Editing',
        leftPanelFraction: ((j['leftPanelFraction'] as num?)?.toDouble() ?? 0.24).clamp(0.14, 0.40),
        rightPanelFraction: ((j['rightPanelFraction'] as num?)?.toDouble() ?? 0.24).clamp(0.14, 0.40),
        bottomTimelineFraction: ((j['bottomTimelineFraction'] as num?)?.toDouble() ?? 0.36).clamp(0.22, 0.60),
        activeLeftTab: (j['activeLeftTab'] as num?)?.toInt() ?? 0,
        activeRightTab: (j['activeRightTab'] as num?)?.toInt() ?? 0,
      );

  static List<DesktopWorkspaceLayout> defaults() => [
        DesktopWorkspaceLayout(name: 'Editing', leftPanelFraction: 0.24, rightPanelFraction: 0.24, bottomTimelineFraction: 0.36, activeLeftTab: 0, activeRightTab: 0),
        DesktopWorkspaceLayout(name: 'Color & LUTs', leftPanelFraction: 0.26, rightPanelFraction: 0.28, bottomTimelineFraction: 0.30, activeLeftTab: 3, activeRightTab: 0),
        DesktopWorkspaceLayout(name: 'Audio & Captions', leftPanelFraction: 0.24, rightPanelFraction: 0.26, bottomTimelineFraction: 0.40, activeLeftTab: 2, activeRightTab: 1),
      ];
}

class WorkspaceLayoutStore {
  Future<File> _file() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/ExecutorStudioV2');
    if (!await dir.exists()) await dir.create(recursive: true);
    return File('${dir.path}/workspace_layouts.json');
  }

  Future<List<DesktopWorkspaceLayout>> loadAll() async {
    try {
      final f = await _file();
      if (await f.exists()) {
        final list = jsonDecode(await f.readAsString()) as List;
        if (list.isNotEmpty) {
          return list.map((e) => DesktopWorkspaceLayout.fromJson(Map<String, dynamic>.from(e as Map))).toList();
        }
      }
    } catch (_) {}
    return DesktopWorkspaceLayout.defaults();
  }

  Future<void> saveAll(List<DesktopWorkspaceLayout> layouts) async {
    final f = await _file();
    await f.writeAsString(jsonEncode(layouts.map((l) => l.toJson()).toList()));
  }
}
