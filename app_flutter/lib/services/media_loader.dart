import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'ffmpeg_service.dart';
import 'native_media.dart';

class LoadedMedia {
  final double durationSec;
  final String? aspectRatio;
  final List<Map<String, dynamic>> splitParts;

  const LoadedMedia({
    required this.durationSec,
    required this.aspectRatio,
    this.splitParts = const [],
  });
}

class MediaLoader {
  const MediaLoader._();

  static const _imageExtensions = {'jpg', 'jpeg', 'png', 'webp', 'bmp', 'gif'};
  static const _videoExtensions = {'mp4', 'mov', 'mkv', 'webm', 'm4v', 'avi'};
  static const _audioExtensions = {'mp3', 'wav', 'm4a', 'aac', 'ogg', 'flac'};

  static bool isImagePath(String path) =>
      _imageExtensions.contains(_extension(path).toLowerCase());

  static bool isVideoPath(String path) =>
      _videoExtensions.contains(_extension(path).toLowerCase());

  static bool isAudioPath(String path) =>
      _audioExtensions.contains(_extension(path).toLowerCase());

  static Future<String> preparePickedMedia(String path) async {
    if (path.isEmpty) {
      throw ArgumentError.value(path, 'path', 'A selected media path is required.');
    }
    return NativeMedia.copyMediaToCache(path);
  }

  static Future<LoadedMedia> load(
    String path, {
    required String projectId,
    required bool isImage,
    void Function(double progress)? onProgress,
    void Function(String message)? onLog,
  }) async {
    final probe = await FFmpegService.probeMedia(path, onLog: onLog);
    final durationSec = isImage ? 5.0 : probe.durationSec;
    if (!isImage && (!durationSec.isFinite || durationSec <= 0.0)) {
      throw FormatException('Could not detect a valid duration for $path.');
    }

    if (isImage || !probe.hasVideo || durationSec < 300.0) {
      return LoadedMedia(durationSec: durationSec, aspectRatio: probe.aspectRatio);
    }

    final temp = await getTemporaryDirectory();
    final splitDir = Directory('${temp.path}/executer_parts/${_safeName(projectId)}');
    await splitDir.create(recursive: true);
    final extension = _extension(path);
    final stem = _safeName(_withoutExtension(_fileName(path)));
    final outputPattern = '${splitDir.path}/$stem-${DateTime.now().microsecondsSinceEpoch}_part_%03d.$extension';
    await FFmpegService.execute(
      '-i ${_quote(path)} -c copy -map 0 -segment_time 270 -f segment -reset_timestamps 1 ${_quote(outputPattern)}',
      expectedDuration: Duration(milliseconds: (durationSec * 1000).round()),
      onProgress: onProgress,
      onLog: onLog,
    );

    final partPrefix = outputPattern.substring(0, outputPattern.indexOf('%03d'));
    final files = await splitDir
        .list()
        .where((entry) => entry is File && entry.path.startsWith(partPrefix))
        .map((entry) => entry as File)
        .toList();
    files.sort((a, b) => a.path.compareTo(b.path));
    if (files.isEmpty) {
      throw FileSystemException('FFmpeg completed but produced no split media parts.', splitDir.path);
    }

    var offsetSec = 0.0;
    final parts = <Map<String, dynamic>>[];
    for (var index = 0; index < files.length; index++) {
      final partProbe = await FFmpegService.probeMedia(files[index].path, onLog: onLog);
      if (partProbe.durationSec <= 0.0) {
        throw FormatException('Could not detect the duration of split part ${index + 1}.');
      }
      final endSec = offsetSec + partProbe.durationSec;
      parts.add({
        'index': index + 1,
        'path': files[index].path,
        'offsetSec': offsetSec,
        'durationSec': partProbe.durationSec,
        'globalStartSec': offsetSec,
        'globalEndSec': endSec,
      });
      offsetSec = endSec;
    }
    return LoadedMedia(
      durationSec: durationSec,
      aspectRatio: probe.aspectRatio,
      splitParts: parts,
    );
  }

  static String _quote(String value) => '"${value.replaceAll('"', r'\"')}"';

  static String _fileName(String path) =>
      path.split(Platform.pathSeparator).last;

  static String _extension(String path) {
    final name = _fileName(path);
    final dot = name.lastIndexOf('.');
    return dot < 0 ? 'mp4' : name.substring(dot + 1);
  }

  static String _withoutExtension(String name) {
    final dot = name.lastIndexOf('.');
    return dot < 0 ? name : name.substring(0, dot);
  }

  static String _safeName(String value) =>
      value.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
}
