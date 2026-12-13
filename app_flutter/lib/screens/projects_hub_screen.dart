import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import '../models/project_model.dart';
import '../services/engine_ffi.dart';
import '../services/project_store.dart';
import 'editor_screen.dart';

class ProjectsHubScreen extends StatefulWidget {
  const ProjectsHubScreen({super.key});

  @override
  State<ProjectsHubScreen> createState() => _ProjectsHubScreenState();
}

class _ProjectsHubScreenState extends State<ProjectsHubScreen> {
  final ProjectStore _store = ProjectStore();
  List<VideoProject> _projects = [];
  bool _loading = true;
  DeviceProfileSnap? _hw;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    await _store.init();
    EngineFfi.instance.init(_store.rootPath);
    final hw = EngineFfi.instance.probeDevice();
    final list = await _store.loadAll();
    if (!mounted) return;
    setState(() {
      _hw = hw;
      _projects = list;
      _loading = false;
    });
  }

  Future<void> _showNewProjectModal() async {
    final nameCtrl = TextEditingController(text: 'Video ${_projects.length + 1}');
    String selectedRatio = '16:9';

    final ratios = [
      ('16:9', 'YouTube • Landscape', Icons.crop_16_9),
      ('9:16', 'Reels / Shorts', Icons.crop_portrait),
      ('1:1', 'Square • Post', Icons.crop_square),
      ('4:5', 'Portrait • Feed', Icons.crop_5_4),
      ('21:9', 'Cinema • Wide', Icons.panorama_wide_angle),
    ];

    final created = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF151821),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: EdgeInsets.fromLTRB(
            18,
            14,
            18,
            MediaQuery.of(ctx).viewInsets.bottom + 20,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    const Text(
                      'New Project',
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                    ),
                    const Spacer(),
                    IconButton(
                      icon: const Icon(Icons.close, color: Colors.white60),
                      onPressed: () => Navigator.pop(ctx, false),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                const Text('Project Name', style: TextStyle(fontSize: 12, color: Colors.white60)),
                const SizedBox(height: 6),
                TextField(
                  controller: nameCtrl,
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: const Color(0xFF0E1016),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: Color(0xFF282D3D)),
                    ),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: const Color(0xFF202534),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    'Default: 1080p • 30fps',
                    style: TextStyle(fontSize: 12, color: Color(0xFF93C5FD), fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Select Aspect Ratio (before adding video)',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 10),
                GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: 2.15,
                  ),
                  itemCount: ratios.length,
                  itemBuilder: (_, i) {
                    final (ratio, sub, icon) = ratios[i];
                    final sel = selectedRatio == ratio;
                    return InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => setSheet(() => selectedRatio = ratio),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: sel ? const Color(0xFF28224A) : const Color(0xFF0E1016),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: sel ? const Color(0xFF7C5CFF) : const Color(0xFF262B3A),
                            width: sel ? 1.8 : 1,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(icon, color: sel ? const Color(0xFFA78BFA) : Colors.white60, size: 22),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    ratio,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 14,
                                      color: sel ? Colors.white : Colors.white70,
                                    ),
                                  ),
                                  Text(
                                    sub,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 10, color: Colors.white54),
                                  ),
                                ],
                              ),
                            ),
                            if (sel) const Icon(Icons.check_circle, size: 16, color: Color(0xFFA78BFA)),
                          ],
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF6D4AFF),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    icon: const Icon(Icons.video_call_rounded),
                    label: const Text(
                      'Create & Import Video',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                    ),
                    onPressed: () => Navigator.pop(ctx, true),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (created != true) return;

    final title = nameCtrl.text.trim().isEmpty ? 'Video ${_projects.length + 1}' : nameCtrl.text.trim();
    final proj = VideoProject(
      id: 'proj_${DateTime.now().millisecondsSinceEpoch}',
      title: title,
      updatedAt: DateTime.now(),
      aspectRatio: selectedRatio,
      exportResolution: ExportResolution.p1080, // Always 1080p default on both Phone & Desktop
      exportFps: 30,
    );

    // Immediately let user pick their first video clip right after choosing ratio
    final picked = await FilePicker.platform.pickFiles(type: FileType.video, allowMultiple: true);
    if (picked != null && picked.files.isNotEmpty) {
      double cursor = 0.0;
      for (final f in picked.files) {
        if (f.path == null) continue;
        proj.clips.add(TimelineClip(
          id: 'clip_${DateTime.now().microsecondsSinceEpoch}_${proj.clips.length}',
          trackType: 'aroll',
          mediaUri: f.path!,
          label: f.name,
          start: cursor,
          end: cursor + 10.0,
        ));
        cursor += 10.0;
      }
    }

    await _store.save(proj);
    await _openProject(proj);
  }

  Future<void> _openProject(VideoProject project) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => EditorScreen(
          project: project,
          store: _store,
          hardware: _hw,
        ),
      ),
    );
    final refreshed = await _store.loadAll();
    if (!mounted) return;
    setState(() => _projects = refreshed);
  }

  Future<void> _confirmDelete(VideoProject project) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF171A24),
        title: const Text('Delete Project?'),
        content: Text('Delete "${project.title}" permanently? Projects stay saved unless you delete them.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await _store.delete(project.id);
      final refreshed = await _store.loadAll();
      if (!mounted) return;
      setState(() => _projects = refreshed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDesktop = (_hw?.isDesktop ?? false) || MediaQuery.of(context).size.width >= 900;
    return Scaffold(
      backgroundColor: const Color(0xFF0D0F14),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0D0F14),
        elevation: 0,
        title: const Row(
          children: [
            Icon(Icons.movie_filter_rounded, color: Color(0xFF7C5CFF)),
            SizedBox(width: 10),
            Text('Executer Pro', style: TextStyle(fontWeight: FontWeight.w700)),
          ],
        ),
        actions: [
          if (_hw != null)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Chip(
                backgroundColor: const Color(0xFF181C26),
                side: const BorderSide(color: Color(0xFF282D3D)),
                label: Text(
                  '${isDesktop ? "Desktop" : "Phone"} • ${(_hw!.totalRamMb / 1024).toStringAsFixed(1)}GB',
                  style: const TextStyle(fontSize: 11, color: Colors.white70),
                ),
              ),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _projects.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 78,
                        height: 78,
                        decoration: BoxDecoration(
                          color: const Color(0xFF1A1E2B),
                          borderRadius: BorderRadius.circular(22),
                        ),
                        child: const Icon(Icons.add_to_photos_rounded, size: 38, color: Color(0xFF7C5CFF)),
                      ),
                      const SizedBox(height: 16),
                      const Text('Create your first project', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 6),
                      const Text(
                        'Pick aspect ratio first, then import clips.\nProjects stay saved until you delete them.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white54, fontSize: 13),
                      ),
                      const SizedBox(height: 20),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF6D4AFF),
                          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
                        ),
                        onPressed: _showNewProjectModal,
                        icon: const Icon(Icons.add),
                        label: const Text('New Project', style: TextStyle(fontWeight: FontWeight.w700)),
                      ),
                    ],
                  ),
                )
              : GridView.builder(
                  padding: const EdgeInsets.all(16),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: isDesktop ? 4 : 2,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 12,
                    childAspectRatio: 1.18,
                  ),
                  itemCount: _projects.length,
                  itemBuilder: (_, i) {
                    final p = _projects[i];
                    return InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () => _openProject(p),
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFF151822),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: const Color(0xFF242938)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Container(
                                width: double.infinity,
                                decoration: BoxDecoration(
                                  color: const Color(0xFF0B0D12),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Stack(
                                  children: [
                                    const Center(child: Icon(Icons.play_circle_outline, size: 36, color: Colors.white30)),
                                    Positioned(
                                      top: 6,
                                      left: 6,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: Colors.black87,
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                        child: Text(p.aspectRatio, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
                                      ),
                                    ),
                                    Positioned(
                                      top: 6,
                                      right: 6,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF28224A),
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          VideoProject.resLabel(p.exportResolution),
                                          style: const TextStyle(fontSize: 10, color: Color(0xFFA78BFA), fontWeight: FontWeight.w700),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    p.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                                  ),
                                ),
                                InkWell(
                                  onTap: () => _confirmDelete(p),
                                  child: const Icon(Icons.delete_outline, size: 18, color: Colors.white54),
                                ),
                              ],
                            ),
                            Text(
                              '${p.clips.length} clips • ${p.durationSec.toStringAsFixed(1)}s',
                              style: const TextStyle(fontSize: 11, color: Colors.white54),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
      floatingActionButton: _projects.isEmpty
          ? null
          : FloatingActionButton.extended(
              backgroundColor: const Color(0xFF6D4AFF),
              onPressed: _showNewProjectModal,
              icon: const Icon(Icons.add),
              label: const Text('New Project', style: TextStyle(fontWeight: FontWeight.w700)),
            ),
    );
  }
}
