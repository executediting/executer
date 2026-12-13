import 'package:flutter/material.dart';
import '../models/project_model.dart';
import '../services/engine_ffi.dart';
import '../services/project_store.dart';
import 'editor_screen.dart';

class ProjectsHubScreen extends StatefulWidget {
  final EngineBridge engine;
  final DeviceProfile profile;
  const ProjectsHubScreen({super.key, required this.engine, required this.profile});

  @override
  State<ProjectsHubScreen> createState() => _ProjectsHubScreenState();
}

class _ProjectsHubScreenState extends State<ProjectsHubScreen> {
  final ProjectStore _store = ProjectStore();
  List<VideoProject> _projects = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final list = await _store.listProjects();
    if (mounted) setState(() { _projects = list; _loading = false; });
  }

  Future<void> _createNewProject() async {
    final id = 'proj_${DateTime.now().millisecondsSinceEpoch}';
    final proj = VideoProject(
      id: id,
      title: 'Video ${_projects.length + 1}',
      updatedAt: DateTime.now(),
      exportResolution: ExportResolution.p1080,
      exportFps: 30,
      exportBitrateMbps: 15,
      proxyMode: ProxyMode.auto,
    );
    await _store.saveProject(proj);
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => EditorScreen(project: proj, store: _store, engine: widget.engine, profile: widget.profile)),
    );
    _reload();
  }

  Future<void> _confirmDelete(VideoProject p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF141A28),
        title: const Text('Delete Project?'),
        content: Text('"${p.title}" permanently delete ho jayega. Tab tak saare projects safe rahenge.'),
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
      await _store.deleteProject(p.id);
      _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final prof = widget.profile;
    return Scaffold(
      backgroundColor: const Color(0xFF0A0D14),
      appBar: AppBar(
        backgroundColor: const Color(0xFF101522),
        title: const Text('Executor Studio v2', style: TextStyle(fontWeight: FontWeight.w700)),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Chip(
              backgroundColor: const Color(0xFF1B2438),
              label: Text(
                '${prof.isDesktop ? "Desktop" : "Mobile"} · ${(prof.totalRamMb / 1024).toStringAsFixed(1)}GB · ${prof.cpuCores}c',
                style: const TextStyle(fontSize: 11, color: Colors.cyanAccent),
              ),
            ),
          )
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _createNewProject,
        backgroundColor: Colors.cyanAccent,
        foregroundColor: Colors.black,
        icon: const Icon(Icons.add),
        label: const Text('New Project', style: TextStyle(fontWeight: FontWeight.w700)),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _projects.isEmpty
              ? const Center(
                  child: Text(
                    'Koi project nahi hai abhi.\n"New Project" dabakar direct manual ya AI edit shuru karein.\nHar project permanently save rahega jab tak aap khud delete na karein.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white70, height: 1.5),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(14),
                  itemCount: _projects.length,
                  itemBuilder: (_, i) {
                    final p = _projects[i];
                    return Card(
                      color: const Color(0xFF121722),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(color: Colors.white.withOpacity(0.07)),
                      ),
                      margin: const EdgeInsets.only(bottom: 10),
                      child: ListTile(
                        title: Text(p.title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                        subtitle: Text(
                          '${p.clips.length} clips · ${p.durationSec.toStringAsFixed(1)}s · ${p.exportResolution.name.toUpperCase()} @ ${p.exportFps}fps · ${p.exportBitrateMbps}Mbps',
                          style: const TextStyle(color: Colors.white60, fontSize: 12),
                        ),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                          onPressed: () => _confirmDelete(p),
                        ),
                        onTap: () async {
                          await Navigator.push(
                            context,
                            MaterialPageRoute(builder: (_) => EditorScreen(project: p, store: _store, engine: widget.engine, profile: widget.profile)),
                          );
                          _reload();
                        },
                      ),
                    );
                  },
                ),
    );
  }
}
