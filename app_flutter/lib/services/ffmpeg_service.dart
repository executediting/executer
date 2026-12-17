import 'dart:async';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new/log.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:ffmpeg_kit_flutter_new/session.dart';
import 'package:ffmpeg_kit_flutter_new/statistics.dart';

class MediaProbe {
  final double durationSec;
  final int width;
  final int height;
  final Map<String, dynamic> properties;

  const MediaProbe({
    required this.durationSec,
    required this.width,
    required this.height,
    required this.properties,
  });

  bool get hasVideo => width > 0 && height > 0;

  String? get aspectRatio {
    if (width <= 0 || height <= 0) return null;
    final ratio = width / height;
    const presets = <(String, double)>[
      ('16:9', 16 / 9),
      ('9:16', 9 / 16),
      ('1:1', 1),
      ('4:5', 4 / 5),
      ('21:9', 21 / 9),
    ];
    var closest = presets.first;
    for (final preset in presets.skip(1)) {
      if ((ratio - preset.$2).abs() < (ratio - closest.$2).abs()) {
        closest = preset;
      }
    }
    return closest.$1;
  }
}

class FFmpegService {
  const FFmpegService._();

  static Future<void> execute(
    String cmd, {
    void Function(double progress)? onProgress,
    void Function(String message)? onLog,
    Duration? expectedDuration,
  }) async {
    if (cmd.trim().isEmpty) {
      throw ArgumentError.value(cmd, 'cmd', 'An FFmpeg command is required.');
    }
    final completion = Completer<Session>();
    await FFmpegKit.executeAsync(
      cmd,
      (session) {
        if (!completion.isCompleted) completion.complete(session);
      },
      (Log log) => onLog?.call(log.getMessage()),
      (Statistics statistics) {
        final totalMs = expectedDuration?.inMilliseconds ?? 0;
        if (totalMs > 0) {
          final progress = (statistics.getTime() / totalMs).clamp(0.0, 1.0).toDouble();
          onProgress?.call(progress);
        }
      },
    );
    final session = await completion.future;
    final returnCode = await session.getReturnCode();
    if (ReturnCode.isSuccess(returnCode)) {
      onProgress?.call(1.0);
      return;
    }
    final output = await session.getOutput();
    final failure = await session.getFailStackTrace();
    throw StateError(
      'FFmpeg command failed ($returnCode). ${failure ?? output ?? 'No FFmpeg details were reported.'}',
    );
  }

  static Future<MediaProbe> probeMedia(
    String path, {
    void Function(double progress)? onProgress,
    void Function(String message)? onLog,
  }) async {
    if (path.trim().isEmpty) {
      throw ArgumentError.value(path, 'path', 'A media file path is required.');
    }
    onProgress?.call(0.0);
    final session = await FFprobeKit.getMediaInformation(path);
    final returnCode = await session.getReturnCode();
    final information = await session.getMediaInformation();
    for (final log in await session.getLogs()) {
      onLog?.call(log.getMessage());
    }
    if (!ReturnCode.isSuccess(returnCode) || information == null) {
      final output = await session.getOutput();
      throw StateError(output ?? 'FFprobe could not read media information ($returnCode).');
    }

    final properties = Map<String, dynamic>.from(
      information.getAllProperties() ?? const <dynamic, dynamic>{},
    );
    final streams = properties['streams'];
    var width = 0;
    var height = 0;
    var streamDurationSec = 0.0;
    if (streams is List) {
      for (final stream in streams.whereType<Map>()) {
        streamDurationSec = double.tryParse('${stream['duration'] ?? ''}') ??
            streamDurationSec;
        if (stream['codec_type'] == 'video') {
          width = int.tryParse('${stream['width'] ?? ''}') ?? 0;
          height = int.tryParse('${stream['height'] ?? ''}') ?? 0;
          final tags = stream['tags'];
          var rotation = tags is Map
              ? double.tryParse('${tags['rotate'] ?? ''}') ?? 0.0
              : 0.0;
          final sideData = stream['side_data_list'];
          if (sideData is List) {
            for (final item in sideData.whereType<Map>()) {
              rotation = double.tryParse('${item['rotation'] ?? ''}') ?? rotation;
            }
          }
          if (rotation.round().abs() % 180 == 90) {
            final rotatedWidth = width;
            width = height;
            height = rotatedWidth;
          }
          break;
        }
      }
    }
    final format = properties['format'];
    final duration = format is Map ? format['duration'] : properties['duration'];
    final formatDuration = double.tryParse('$duration');
    onProgress?.call(1.0);
    return MediaProbe(
      durationSec: formatDuration ?? streamDurationSec,
      width: width,
      height: height,
      properties: properties,
    );
  }
}
