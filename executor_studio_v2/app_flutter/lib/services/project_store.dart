import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import '../models/project_model.dart';

class ProjectStore {
  Future<Directory> _rootDir() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/ExecutorStudioV2/projects');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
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
