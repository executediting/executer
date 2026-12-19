import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';

class NativeMedia {
  static const MethodChannel _ch = MethodChannel('executer_pro/media');
  static const EventChannel _exportProgressChannel =
      EventChannel('executer_pro/export_progress');

  static Stream<double> get exportProgressStream {
    if (!Platform.isAndroid) return const Stream<double>.empty();
    return _exportProgressChannel
        .receiveBroadcastStream()
        .map((event) => (event as num).toDouble().clamp(0.0, 1.0).toDouble());
  }

  static Future<String> exportProject(Map<String, dynamic> exportConfig) async {
    if (!Platform.isAndroid) {
      throw UnsupportedError('MP4 export through the native engine is Android-only.');
    }
    final path = await _ch.invokeMethod<String>('exportProject', exportConfig);
    if (path == null || path.isEmpty) {
      throw PlatformException(
        code: 'EXPORT_NO_PATH',
        message: 'The Android exporter completed without returning a Gallery path.',
      );
    }
    return path;
  }

  static Future<int> getAppVersionCode() async {
    if (!Platform.isAndroid) return 0;
    return await _ch.invokeMethod<int>('getAppVersionCode') ?? 0;
  }

  static Future<String> copyMediaToCache(String path) async {
    if (!Platform.isAndroid) return path;
    final cachedPath = await _ch.invokeMethod<String>(
      'copyMediaToCache',
      {'path': path},
    );
    if (cachedPath == null || cachedPath.isEmpty) {
      throw PlatformException(
        code: 'MEDIA_COPY_NO_PATH',
        message: 'Android could not copy the selected media into app storage.',
      );
    }
    return cachedPath;
  }

  static Future<double> getMediaDurationSec(String path) async {
    if (!Platform.isAndroid) return 0.0;
    final duration = await _ch.invokeMethod<num>(
      'getMediaDurationSec',
      {'path': path},
    );
    final seconds = duration?.toDouble();
    if (seconds == null || !seconds.isFinite || seconds <= 0.0) {
      throw PlatformException(
        code: 'INVALID_MEDIA_DURATION',
        message: 'Android could not detect a valid media duration.',
      );
    }
    return seconds;
  }

  static Future<void> downloadAndInstallApk(String url) async {
    if (!Platform.isAndroid) return;
    await _ch.invokeMethod<void>('downloadAndInstallApk', {'url': url});
  }

  /// Extracts [count] JPEG thumbnail file paths for a video file using Android MediaMetadataRetriever.
  static Future<List<String>> extractThumbnails({
    required String videoPath,
    required String outDir,
    int count = 8,
  }) async {
    if (!Platform.isAndroid) return const [];
    final res = await _ch.invokeMethod<List<dynamic>>('extractThumbnails', {
      'videoPath': videoPath,
      'outDir': outDir,
      'count': count,
    });
    if (res == null) {
      throw PlatformException(
        code: 'INVALID_THUMBNAILS',
        message: 'Android returned no thumbnail results.',
      );
    }
    return res.map((e) => e.toString()).toList();
  }

  static Future<List<double>> extractAudioWaveform({
    required String path,
    int samples = 256,
  }) async {
    if (!Platform.isAndroid) return const [];
    if (path.isEmpty) {
      throw ArgumentError.value(path, 'path', 'A media file path is required.');
    }
    if (samples < 1 || samples > 8192) {
      throw RangeError.range(samples, 1, 8192, 'samples');
    }
    final result = await _ch.invokeMethod<List<dynamic>>(
      'extractAudioWaveform',
      {'path': path, 'samples': samples},
    );
    if (result == null || result.length != samples) {
      throw PlatformException(
        code: 'INVALID_WAVEFORM',
        message: 'Android returned an invalid waveform sample count.',
      );
    }
    return result.map((sample) {
      final value = (sample as num).toDouble();
      if (!value.isFinite) {
        throw PlatformException(
          code: 'INVALID_WAVEFORM',
          message: 'Android returned a non-finite waveform sample.',
        );
      }
      return value.clamp(0.0, 1.0).toDouble();
    }).toList(growable: false);
  }

  /// Plays an audible preview for any Music or SFX item (or uploaded local file).
  static Future<void> previewAudio({
    required String id,
    required bool isSfx,
    required String category,
    String? filePath,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod('previewAudio', {
        'id': id,
        'isSfx': isSfx,
        'category': category,
        'filePath': filePath ?? '',
      });
    } catch (_) {}
  }

  static Future<void> stopAudio() async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod('stopAudio');
    } catch (_) {}
  }
}
