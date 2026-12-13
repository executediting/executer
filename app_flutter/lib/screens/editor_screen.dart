import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import '../models/project_model.dart';
import '../models/workspace_layout.dart';
import '../services/engine_ffi.dart';
import '../services/project_store.dart';

class EditorScreen extends StatefulWidget {
  final VideoProject project;
  final ProjectStore store;
  final EngineBridge engine;
  final DeviceProfile profile;

  const EditorScreen({
    super.key,
    required this.project,
    required this.store,
    required this.engine,
    required this.profile,
  });

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> {
  final WorkspaceLayoutStore _wsStore = WorkspaceLayoutStore();
  List<DesktopWorkspaceLayout> _layouts = DesktopWorkspaceLayout.defaults();
  late DesktopWorkspaceLayout _ws;
  TimelineClip? _selected;

  @override
  void initState() {
    super.initState();
    _ws = _layouts.first;
    _loadWorkspaces();
  }

  Future<void> _loadWorkspaces() async {
    final loaded = await _wsStore.loadAll();
    if (mounted && loaded.isNotEmpty) {
      setState(() {
        _layouts = loaded;
        _ws = loaded.first;
      });
    }
  }

  Future<void> _save() async {
    final path = await widget.store.saveProject(widget.project);
    widget.engine.openProject(widget.project.id, path);
  }

  Future<void> _saveCustomWorkspace() async {
    final ctrl = TextEditingController(text: '${_ws.name} Custom');
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF141A28),
        title: const Text('Save Workspace Layout'),
        content: TextField(controller: ctrl, decoration: const InputDecoration(labelText: 'Workspace Name')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    final saved = _ws.copyWith(name: name);
    setState(() {
      _layouts.removeWhere((l) => l.name == name);
      _layouts.add(saved);
      _ws = saved;
    });
    await _wsStore.saveAll(_layouts);
  }

  Future<void> _openExportDialog() async {
    final proj = widget.project;
    final prof = widget.profile;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          backgroundColor: const Color(0xFF121722),
          title: const Text('Export Settings'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Resolution (1080p Default)', style: TextStyle(fontSize: 12, color: Colors.white70)),
                DropdownButton<ExportResolution>(
                  isExpanded: true,
                  value: proj.exportResolution,
                  items: [
                    const DropdownMenuItem(value: ExportResolution.p720, child: Text('720p HD (Fast Web)')),
                    const DropdownMenuItem(value: ExportResolution.p1080, child: Text('1080p Full HD (Default)')),
                    if (prof.isDesktop)
                      DropdownMenuItem(value: ExportResolution.p1440_2k, child: Text('2K 1440p (${prof.supports2k ? "GPU Fast ✓" : "Heavy"})')),
                    if (prof.isDesktop)
                      DropdownMenuItem(value: ExportResolution.p2160_4k, child: Text('4K 2160p (${prof.supports4k ? "GPU Fast ✓" : "Slow"})')),
                  ],
                  onChanged: (v) => setDlg(() => proj.exportResolution = v ?? ExportResolution.p1080),
                ),
                const SizedBox(height: 10),
                const Text('Frame Rate (FPS)', style: TextStyle(fontSize: 12, color: Colors.white70)),
                SegmentedButton<int>(
                  segments: const [
                    ButtonSegment(value: 24, label: Text('24 fps')),
                    ButtonSegment(value: 30, label: Text('30 fps')),
                    ButtonSegment(value: 60, label: Text('60 fps')),
                  ],
                  selected: {proj.exportFps},
                  onSelectionChanged: (s) => setDlg(() => proj.exportFps = s.first),
                ),
                const SizedBox(height: 10),
                Text('Bitrate: ${proj.exportBitrateMbps} Mbps', style: const TextStyle(fontSize: 12, color: Colors.white70)),
                Slider(
                  min: 4,
                  max: 80,
                  divisions: 19,
                  value: proj.exportBitrateMbps.toDouble().clamp(4, 80),
                  onChanged: (v) => setDlg(() => proj.exportBitrateMbps = v.round()),
                ),
                const Text('Codec', style: TextStyle(fontSize: 12, color: Colors.white70)),
                SegmentedButton<ExportCodec>(
                  segments: const [
                    ButtonSegment(value: ExportCodec.h264, label: Text('H.264 MP4')),
                    ButtonSegment(value: ExportCodec.h265, label: Text('H.265 HEVC')),
                  ],
                  selected: {proj.exportCodec},
                  onSelectionChanged: (s) => setDlg(() => proj.exportCodec = s.first),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
            FilledButton(
              onPressed: () async {
                await _save();
                if (!mounted) return;
                Navigator.pop(ctx);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Exporting ${proj.exportResolution.name} @ ${proj.exportFps}fps · ${proj.exportBitrateMbps}Mbps (${proj.exportCodec.name.toUpperCase()})')),
                );
              },
              child: const Text('Start Export'),
            ),
          ],
        ),
      ),
    );
    setState(() {});
  }

  Future<void> _addClipManual(String trackType) async {
    final res = await FilePicker.platform.pickFiles(
      type: trackType == 'bgm' || trackType == 'sfx' ? FileType.audio : FileType.media,
    );
    if (res == null || res.files.isEmpty) return;
    final f = res.files.first;
    final start = widget.project.clips
        .where((c) => c.trackType == trackType)
        .fold<double>(0.0, (mx, c) => c.end > mx ? c.end : mx);
    final clip = TimelineClip(
      id: 'c_${DateTime.now().millisecondsSinceEpoch}',
      trackType: trackType,
      mediaUri: f.path ?? '',
      label: f.name,
      start: start,
      end: start + 10.0,
      origin: ClipOrigin.manual,
    );
    setState(() {
      widget.project.clips.add(clip);
      _selected = clip;
    });
    await _save();
  }

  Widget _panelCard(String title, Widget child) => Container(
        decoration: BoxDecoration(
          color: const Color(0xFF121722),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.white.withOpacity(0.07)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.03),
                border: Border(bottom: BorderSide(color: Colors.white.withOpacity(0.06))),
              ),
              child: Text(title, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Colors.white70)),
            ),
            Expanded(child: child),
          ],
        ),
      );

  Widget _buildLibraryPanel() => _panelCard(
        'MEDIA · TRANSITIONS · AUDIO · PLUGINS',
        DefaultTabController(
          length: 4,
          initialIndex: _ws.activeLeftTab,
          child: Column(
            children: [
              const TabBar(
                isScrollable: true,
                labelStyle: TextStyle(fontSize: 11),
                tabs: [Tab(text: 'Media'), Tab(text: 'Transitions'), Tab(text: 'Audio/SFX'), Tab(text: 'Plugins/LUT')],
              ),
              Expanded(
                child: TabBarView(
                  children: [
                    ListView(padding: const EdgeInsets.all(8), children: [
                      FilledButton.tonal(onPressed: () => _addClipManual('aroll'), child: const Text('+ Add A-Roll')),
                      const SizedBox(height: 6),
                      FilledButton.tonal(onPressed: () => _addClipManual('broll'), child: const Text('+ Add B-Roll')),
                    ]),
                    GridView.count(
                      crossAxisCount: 2,
                      padding: const EdgeInsets.all(8),
                      mainAxisSpacing: 6,
                      crossAxisSpacing: 6,
                      children: ['Zoom In', 'Whip Pan', 'Curtain', 'Glitch'].map((tr) => Container(
                        decoration: BoxDecoration(color: const Color(0xFF1A2234), borderRadius: BorderRadius.circular(8)),
                        child: Center(child: Text('$tr\n(Live Preview)', textAlign: TextAlign.center, style: const TextStyle(fontSize: 11, color: Colors.cyanAccent))),
                      )).toList(),
                    ),
                    ListView(padding: const EdgeInsets.all(8), children: [
                      FilledButton.tonal(onPressed: () => _addClipManual('bgm'), child: const Text('+ Upload Music / SFX')),
                      const SizedBox(height: 8),
                      const Text('Built-in SFX: Whoosh · Pop · Riser · Ding', style: TextStyle(fontSize: 11, color: Colors.white54)),
                    ]),
                    const Padding(
                      padding: EdgeInsets.all(10),
                      child: Text('Supported: .cube LUTs · GLSL/ISF · Lottie .json · Desktop OFX & VST3', style: TextStyle(fontSize: 11, color: Colors.white60)),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );

  Widget _buildTimelinePanel() => _panelCard(
        'UNIFIED TIMELINE (MANUAL + AI)',
        ListView(
          padding: const EdgeInsets.all(8),
          children: ['aroll', 'broll', 'bgm', 'text'].map((tr) {
            final trClips = widget.project.clips.where((c) => c.trackType == tr).toList();
            return Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(color: const Color(0xFF0E131D), borderRadius: BorderRadius.circular(8)),
              child: Wrap(
                spacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('${tr.toUpperCase()}:', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Colors.white54)),
                  if (trClips.isEmpty)
                    const Text('Empty', style: TextStyle(fontSize: 11, color: Colors.white24))
                  else
                    ...trClips.map((c) => ChoiceChip(
                          selected: _selected?.id == c.id,
                          label: Text('${c.label} (${(c.end - c.start).toStringAsFixed(1)}s)', style: const TextStyle(fontSize: 11)),
                          onSelected: (_) => setState(() => _selected = c),
                        )),
                ],
              ),
            );
          }).toList(),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final proj = widget.project;
    final isWide = MediaQuery.of(context).size.width >= 900;
    return Scaffold(
      backgroundColor: const Color(0xFF0A0D14),
      appBar: AppBar(
        backgroundColor: const Color(0xFF101522),
        title: Text(proj.title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        actions: [
          if (isWide) ...[
            DropdownButton<DesktopWorkspaceLayout>(
              value: _ws,
              underline: const SizedBox(),
              dropdownColor: const Color(0xFF151C2C),
              style: const TextStyle(fontSize: 12, color: Colors.white),
              items: _layouts.map((l) => DropdownMenuItem(value: l, child: Text('Layout: ${l.name}'))).toList(),
              onChanged: (l) => setState(() { if (l != null) _ws = l; }),
            ),
            IconButton(tooltip: 'Save Workspace', icon: const Icon(Icons.bookmark_add_outlined, size: 18), onPressed: _saveCustomWorkspace),
          ],
          DropdownButton<ProxyMode>(
            value: proj.proxyMode,
            underline: const SizedBox(),
            dropdownColor: const Color(0xFF151C2C),
            style: const TextStyle(fontSize: 12, color: Colors.cyanAccent),
            items: const [
              DropdownMenuItem(value: ProxyMode.auto, child: Text('Proxy: Auto')),
              DropdownMenuItem(value: ProxyMode.original, child: Text('Proxy: Original')),
              DropdownMenuItem(value: ProxyMode.p720, child: Text('Proxy: 720p')),
              DropdownMenuItem(value: ProxyMode.p480, child: Text('Proxy: 480p')),
            ],
            onChanged: (m) async {
              if (m == null) return;
              setState(() => proj.proxyMode = m);
              widget.engine.setProxyMode(m.index);
              await _save();
            },
          ),
          const SizedBox(width: 8),
          FilledButton.icon(
            onPressed: _openExportDialog,
            icon: const Icon(Icons.upload_rounded, size: 16),
            label: Text('Export (${proj.exportResolution.name.toUpperCase()})', style: const TextStyle(fontSize: 12)),
          ),
          const SizedBox(width: 10),
        ],
      ),
      body: isWide
          ? LayoutBuilder(builder: (_, box) {
              final leftW = box.maxWidth * _ws.leftPanelFraction;
              final rightW = box.maxWidth * _ws.rightPanelFraction;
              final botH = box.maxHeight * _ws.bottomTimelineFraction;
              return Column(
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        SizedBox(width: leftW, child: Padding(padding: const EdgeInsets.all(6), child: _buildLibraryPanel())),
                        MouseRegion(
                          cursor: SystemMouseCursors.resizeColumn,
                          child: GestureDetector(
                            onHorizontalDragUpdate: (d) => setState(() {
                              _ws.leftPanelFraction = (_ws.leftPanelFraction + d.delta.dx / box.maxWidth).clamp(0.14, 0.40);
                            }),
                            child: Container(width: 4, color: Colors.white10),
                          ),
                        ),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.all(6),
                            child: _panelCard('PROGRAM PREVIEW (GPU SURFACE)', const Center(child: Text('Native C++ GPU Preview', style: TextStyle(color: Colors.white54)))),
                          ),
                        ),
                        MouseRegion(
                          cursor: SystemMouseCursors.resizeColumn,
                          child: GestureDetector(
                            onHorizontalDragUpdate: (d) => setState(() {
                              _ws.rightPanelFraction = (_ws.rightPanelFraction - d.delta.dx / box.maxWidth).clamp(0.14, 0.40);
                            }),
                            child: Container(width: 4, color: Colors.white10),
                          ),
                        ),
                        SizedBox(
                          width: rightW,
                          child: Padding(
                            padding: const EdgeInsets.all(6),
                            child: _panelCard(
                              'INSPECTOR · CAPTIONS (SRT/XML) · AI',
                              Center(
                                child: Text(
                                  _selected == null ? 'Select any clip to edit manually' : 'Editing: ${_selected!.label}',
                                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  MouseRegion(
                    cursor: SystemMouseCursors.resizeRow,
                    child: GestureDetector(
                      onVerticalDragUpdate: (d) => setState(() {
                        _ws.bottomTimelineFraction = (_ws.bottomTimelineFraction - d.delta.dy / box.maxHeight).clamp(0.22, 0.60);
                      }),
                      child: Container(height: 4, color: Colors.white10),
                    ),
                  ),
                  SizedBox(height: botH, child: Padding(padding: const EdgeInsets.all(6), child: _buildTimelinePanel())),
                ],
              );
            })
          : Column(
              children: [
                Expanded(flex: 4, child: Padding(padding: const EdgeInsets.all(8), child: _panelCard('PREVIEW', const Center(child: Text('Native GPU Preview', style: TextStyle(color: Colors.white54)))))),
                Expanded(flex: 3, child: Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: _buildLibraryPanel())),
                Expanded(flex: 4, child: Padding(padding: const EdgeInsets.all(8), child: _buildTimelinePanel())),
              ],
            ),
    );
  }
}
