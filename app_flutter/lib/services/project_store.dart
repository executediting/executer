import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import '../models/project_model.dart';
import '../models/workspace_layout.dart';

class ProjectStore {
  String? _rootPath;
  final WorkspaceLayoutStore _layoutStore = WorkspaceLayoutStore();

  String get rootPath {
    final path = _rootPath;
    if (path == null) {
      throw StateError('ProjectStore must be initialized before reading rootPath');
    }
    return path;
  }

  Future<void> init() async {
    _rootPath = (await _rootDir()).path;
  }

  Future<Directory> _rootDir() async {
    final base = await getApplicationDocumentsDirectory();
    final workspace = Directory('${base.path}/ExecutorStudioV2');
    final dir = Directory('${workspace.path}/projects');
    if (!await dir.exists()) await dir.create(recursive: true);
    _rootPath = workspace.path;
    return dir;
  }

  Future<List<VideoProject>> loadAll() => listProjects();

  Future<String> save(VideoProject project) => saveProject(project);

  Future<void> delete(String projectId) => deleteProject(projectId);

  Future<List<WorkspaceLayout>> loadLayouts() => _layoutStore.loadAll();

  Future<void> saveLayout(WorkspaceLayout layout) async {
    final builtInIds =
        WorkspaceLayout.defaults().map((item) => item.id).toSet();
    final layouts = (await _layoutStore.loadAll())
        .where((item) => !builtInIds.contains(item.id))
        .toList();
    final index = layouts.indexWhere((item) => item.id == layout.id);
    if (index == -1) {
      layouts.add(layout);
    } else {
      layouts[index] = layout;
    }
    await _layoutStore.saveAll(layouts);
  }

  Future<List<VideoProject>> listProjects() async {
    final dir = await _rootDir();
    final out = <VideoProject>[];
    await for (final ent in dir.list()) {
      if (ent is Directory) {
        final f = File('${ent.path}/project.json');
        if (await f.exists()) {
          try {
            final data = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
            out.add(VideoProject.fromJson(data));
          } catch (_) {}
        }
      }
    }
    out.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return out;
  }

  Future<String> saveProject(VideoProject project) async {
    project.updatedAt = DateTime.now();
    final dir = await _rootDir();
    final pDir = Directory('${dir.path}/${project.id}');
    if (!await pDir.exists()) await pDir.create(recursive: true);
    final tmp = File('${pDir.path}/project.json.tmp');
    final target = File('${pDir.path}/project.json');
    await tmp.writeAsString(jsonEncode(project.toJson()));
    await tmp.rename(target.path);
    return target.path;
  }

  Future<void> deleteProject(String projectId) async {
    final dir = await _rootDir();
    final pDir = Directory('${dir.path}/$projectId');
    if (await pDir.exists()) await pDir.delete(recursive: true);
  }
}
