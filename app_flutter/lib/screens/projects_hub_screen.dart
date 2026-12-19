import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';
import '../models/project_model.dart';
import '../services/engine_ffi.dart';
import '../services/media_loader.dart';
import '../services/native_media.dart';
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
  bool _checkingForUpdates = false;
  bool _updateDialogVisible = false;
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
    unawaited(_checkForUpdates());
  }

  Future<Map<String, dynamic>> _getReleaseJson(
    HttpClient client,
    Uri uri, {
    String accept = 'application/json',
  }) async {
    final request = await client.getUrl(uri).timeout(const Duration(seconds: 12));
    request.headers
      ..set(HttpHeaders.userAgentHeader, 'ExecuterPro-Android')
      ..set(HttpHeaders.acceptHeader, accept);
    final response = await request.close().timeout(const Duration(seconds: 12));
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      throw HttpException('HTTP ${response.statusCode} from ${uri.host}.', uri: uri);
    }
    final body = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 12));
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('GitHub returned an invalid release response.');
    }
    return decoded;
  }

  Future<void> _checkForUpdates({bool manual = false}) async {
    if (!Platform.isAndroid || _checkingForUpdates) return;
    _checkingForUpdates = true;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      final currentVersion = await NativeMedia.getAppVersionCode();
      Map<String, dynamic>? releaseMetadata;
      Object? metadataError;
      try {
        final metadata = await _getReleaseJson(
          client,
          Uri.https(
            'github.com',
            '/executediting/executer/releases/latest/download/version.json',
          ),
        );
        final versionCode = metadata['versionCode'];
        final versionName = metadata['versionName'];
        final apkName = metadata['apkName'];
        final apkUrl = metadata['apkUrl'];
        if (versionCode is! num ||
            versionName is! String ||
            apkName is! String ||
            !apkName.toLowerCase().endsWith('.apk') ||
            apkUrl is! String) {
          throw const FormatException('The release version metadata is invalid.');
        }
        releaseMetadata = {
          'versionCode': versionCode.toInt(),
          'versionName': versionName,
          'apkName': apkName,
          'apkUrl': apkUrl,
        };
      } on Exception catch (error) {
        metadataError = error;
      }

      if (releaseMetadata == null) {
        try {
          final release = await _getReleaseJson(
            client,
            Uri.https('api.github.com', '/repos/executediting/executer/releases/latest'),
            accept: 'application/vnd.github+json',
          );
          final tag = release['tag_name'];
          final match = tag is String ? RegExp(r'^v?2\.0\.(\d+)$').firstMatch(tag) : null;
          final assets = release['assets'];
          if (match == null || assets is! List) {
            throw const FormatException('The latest GitHub release has invalid version or asset metadata.');
          }
          final apkAsset = assets.whereType<Map<String, dynamic>>().firstWhere(
                (asset) =>
                    asset['name'] is String &&
                    (asset['name'] as String).toLowerCase().endsWith('.apk'),
                orElse: () => <String, dynamic>{},
              );
          final apkName = apkAsset['name'];
          final apkUrl = apkAsset['browser_download_url'];
          final versionCode = release['versionCode'] is num
              ? (release['versionCode'] as num).toInt()
              : int.tryParse(match.group(1)!);
          if (versionCode == null || apkName is! String || apkUrl is! String) {
            throw const FormatException('The latest GitHub release has no downloadable APK asset.');
          }
          releaseMetadata = {
            'versionCode': versionCode,
            'versionName': tag!.replaceFirst(RegExp(r'^v'), ''),
            'apkName': apkName,
            'apkUrl': apkUrl,
          };
        } on Exception catch (fallbackError) {
          throw HttpException(
            'version.json request failed: $metadataError; GitHub API fallback failed: $fallbackError.',
          );
        }
      }

      final latestVersion = releaseMetadata['versionCode'] as int;
      final versionName = releaseMetadata['versionName'] as String;
      final apkName = releaseMetadata['apkName'] as String;
      final apkUrl = releaseMetadata['apkUrl'] as String;
      if (latestVersion <= currentVersion) {
        if (manual && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Executer Pro is up to date.')),
          );
        }
        return;
      }

      final parsedApkUrl = Uri.tryParse(apkUrl);
      if (parsedApkUrl == null ||
          parsedApkUrl.scheme != 'https' ||
          parsedApkUrl.host != 'github.com' ||
          !apkName.toLowerCase().endsWith('.apk')) {
        throw const FormatException('The release APK URL is invalid.');
      }

      if (!mounted || _updateDialogVisible) return;
      _updateDialogVisible = true;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) {
          var downloading = false;
          String? downloadError;
          return StatefulBuilder(
            builder: (context, setDialogState) => AlertDialog(
              backgroundColor: const Color(0xFF171A24),
              title: const Text('Update Available'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Executer Pro $versionName is ready to install.'),
                  if (downloading) ...[
                    const SizedBox(height: 18),
                    const Center(child: CircularProgressIndicator()),
                    const SizedBox(height: 10),
                    const Center(child: Text('Downloading update…', style: TextStyle(color: Colors.white60))),
                  ],
                  if (downloadError != null) ...[
                    const SizedBox(height: 12),
                    Text(downloadError!, style: const TextStyle(color: Colors.redAccent)),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: downloading ? null : () => Navigator.pop(dialogContext),
                  child: const Text('Later'),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: const Color(0xFF00E5FF), foregroundColor: const Color(0xFF021018)),
                  onPressed: downloading
                      ? null
                      : () async {
                          setDialogState(() {
                            downloading = true;
                            downloadError = null;
                          });
                          try {
                            await NativeMedia.downloadAndInstallApk(parsedApkUrl.toString());
                            if (dialogContext.mounted) Navigator.pop(dialogContext);
                          } on PlatformException catch (error) {
                            if (!dialogContext.mounted) return;
                            setDialogState(() {
                              downloading = false;
                              downloadError = error.message ?? 'The update could not be installed.';
                            });
                          } on MissingPluginException {
                            if (!dialogContext.mounted) return;
                            setDialogState(() {
                              downloading = false;
                              downloadError = 'The Android update installer is unavailable.';
                            });
                          }
                        },
                  child: const Text('Update Now'),
                ),
              ],
            ),
          );
        },
      );
    } on Exception catch (error) {
      debugPrint('Executer Pro update check failed: $error');
      if (manual && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not check for updates: $error')),
        );
      }
    } finally {
      client.close(force: true);
      _updateDialogVisible = false;
      _checkingForUpdates = false;
    }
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
                    fillColor: const Color(0xFF0E1019),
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
                          color: sel ? const Color(0x2900E5FF) : const Color(0xFF0E1019),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: sel ? const Color(0xFF00E5FF) : const Color(0x29FFFFFF),
                            width: sel ? 1.8 : 1,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(icon, color: sel ? const Color(0xFF00E5FF) : Colors.white60, size: 22),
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
                            if (sel) const Icon(Icons.check_circle, size: 16, color: Color(0xFF00E5FF)),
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
                      backgroundColor: const Color(0xFF00E5FF),
                      foregroundColor: const Color(0xFF021018),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    icon: const Icon(Icons.video_call_rounded),
                    label: const Text(
                      'Create & Import Media',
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

    final picked = await FilePicker.platform.pickFiles(
      type: FileType.media,
      allowMultiple: true,
    );
    if (picked != null && picked.files.isNotEmpty) {
      double cursor = 0.0;
      var firstSource = true;
      for (final file in picked.files) {
        final path = file.path;
        if (path == null ||
            (!MediaLoader.isImagePath(file.name) &&
                !MediaLoader.isVideoPath(file.name) &&
                !MediaLoader.isImagePath(path) &&
                !MediaLoader.isVideoPath(path))) {
          continue;
        }
        try {
          final localPath = await MediaLoader.preparePickedMedia(path);
          final isImage = MediaLoader.isImagePath(localPath);
          final media = await MediaLoader.load(
            localPath,
            projectId: proj.id,
            isImage: isImage,
            onLog: (message) => debugPrint('FFmpeg: $message'),
          );
          if (!isImage && Platform.isAndroid) {
            final controller = VideoPlayerController.file(File(localPath));
            try {
              await controller.initialize();
              if (!controller.value.isInitialized ||
                  controller.value.duration <= Duration.zero) {
                throw StateError('The selected video could not be initialized.');
              }
            } finally {
              await controller.dispose();
            }
          }
          var index = 1;
          final prefix = isImage ? 'img' : 'clip';
          while (proj.clips.any(
            (clip) => clip.id == '${prefix}_${index.toString().padLeft(2, '0')}',
          )) {
            index++;
          }
          final duration = media.durationSec;
          proj.clips.add(TimelineClip(
            id: '${prefix}_${index.toString().padLeft(2, '0')}',
            trackType: isImage ? 'image' : 'aroll',
            mediaUri: localPath,
            label: file.name,
            start: cursor,
            end: cursor + duration,
            paramsValues: media.splitParts.isEmpty
                ? {}
                : {'splitParts': media.splitParts},
          ));
          if (firstSource && media.aspectRatio != null) {
            proj.aspectRatio = media.aspectRatio!;
            firstSource = false;
          }
          cursor += duration;
        } on Exception catch (error) {
          debugPrint('Unable to import ${file.name}: $error');
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Could not load ${file.name}: $error')),
            );
          }
        }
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
            Icon(Icons.movie_filter_rounded, color: Color(0xFF00E5FF)),
            SizedBox(width: 10),
            Text('Executer Pro', style: TextStyle(fontWeight: FontWeight.w700)),
          ],
        ),
        actions: [
          if (Platform.isAndroid)
            IconButton(
              tooltip: 'Check for updates',
              onPressed: _checkingForUpdates ? null : () => _checkForUpdates(manual: true),
              icon: const Icon(Icons.system_update_alt_rounded),
            ),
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
                        child: const Icon(Icons.add_to_photos_rounded, size: 38, color: Color(0xFF00E5FF)),
                      ),
                      const SizedBox(height: 16),
                      const Text('Create your first project', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 6),
                      const Text(
                        'Pick aspect ratio first, then import videos and images.\nProjects stay saved until you delete them.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white54, fontSize: 13),
                      ),
                      const SizedBox(height: 20),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF00E5FF),
                          foregroundColor: const Color(0xFF021018),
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
                                  color: const Color(0xFF04050A),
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
                                          style: const TextStyle(fontSize: 10, color: Color(0xFF00E5FF), fontWeight: FontWeight.w700),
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
              backgroundColor: const Color(0xFF00E5FF),
              foregroundColor: const Color(0xFF021018),
              onPressed: _showNewProjectModal,
              icon: const Icon(Icons.add),
              label: const Text('New Project', style: TextStyle(fontWeight: FontWeight.w700)),
            ),
    );
  }
}
