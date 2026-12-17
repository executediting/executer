import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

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

class _AudioInput {
  final Map<String, dynamic> clip;
  final String path;
  final String type;
  final double start;
  final double duration;
  final double speed;
  final double inPoint;

  const _AudioInput({
    required this.clip,
    required this.path,
    required this.type,
    required this.start,
    required this.duration,
    required this.speed,
    required this.inPoint,
  });
}

class FFmpegService {
  const FFmpegService._();

  static Future<bool> mixTimelineAudio({
    required List<Map<String, dynamic>> clips,
    required String outputPath,
    required double durationSec,
    void Function(double progress)? onProgress,
    void Function(String message)? onLog,
  }) async {
    if (outputPath.trim().isEmpty || !durationSec.isFinite || durationSec <= 0) {
      throw ArgumentError('An output path and positive duration are required.');
    }
    final inputs = <_AudioInput>[];
    for (final clip in clips) {
      final type = clip['trackType'];
      if (type != 'aroll' && type != 'broll' && type != 'bgm' && type != 'sfx') {
        continue;
      }
      if (clip['muted'] == true ||
          ((clip['volume'] as num?)?.toDouble() ?? 1.0) <= 0.0) {
        continue;
      }
      final uri = clip['mediaUri'] as String? ?? '';
      if (uri.startsWith('content://')) return false;
      final path = uri.startsWith('file://') ? Uri.parse(uri).toFilePath() : uri;
      if (path.isEmpty || !await File(path).exists()) continue;
      if ((clip['speedCurve'] as List?)?.isNotEmpty == true) return false;

      final start = (clip['start'] as num?)?.toDouble() ?? 0.0;
      final end = (clip['end'] as num?)?.toDouble() ?? 0.0;
      final speed = (clip['speed'] as num?)?.toDouble() ?? 1.0;
      final inPoint = (clip['inPoint'] as num?)?.toDouble() ?? 0.0;
      if (!start.isFinite ||
          !end.isFinite ||
          !speed.isFinite ||
          !inPoint.isFinite ||
          start < 0 ||
          end <= start ||
          speed <= 0 ||
          speed > 16 ||
          inPoint < 0) {
        throw FormatException('Invalid audio clip range for ${clip['label'] ?? path}.');
      }
      inputs.add(_AudioInput(
        clip: clip,
        path: path,
        type: type as String,
        start: start,
        duration: end - start,
        speed: speed,
        inPoint: inPoint,
      ));
    }
    if (inputs.isEmpty) return false;

    final graph = <String>[];
    final command = <String>[];
    for (var index = 0; index < inputs.length; index++) {
      final input = inputs[index];
      if (input.clip['loop'] == true) command.add('-stream_loop -1');
      command.add('-i ${_quote(input.path)}');
      final sourceDuration = input.duration * input.speed;
      final crossfade = (input.clip['crossfadeSec'] as num?)?.toDouble() ?? 0.0;
      final fadeIn = math.max(
        (input.clip['fadeIn'] as num?)?.toDouble() ?? 0.0,
        crossfade,
      ).clamp(0.0, input.duration).toDouble();
      final fadeOut = math.max(
        (input.clip['fadeOut'] as num?)?.toDouble() ?? 0.0,
        crossfade,
      ).clamp(0.0, input.duration).toDouble();
      final delayMs = (input.start * 1000).round();
      final steps = <String>[
        'atrim=start=${_number(input.inPoint)}:duration=${_number(sourceDuration)}',
        'asetpts=PTS-STARTPTS',
        ..._atempoFilters(input.speed),
        'aresample=44100',
        'aformat=sample_fmts=fltp:channel_layouts=stereo',
        _volumeFilter(input.clip),
        if (fadeIn > 0) 'afade=t=in:st=0:d=${_number(fadeIn)}',
        if (fadeOut > 0)
          'afade=t=out:st=${_number(input.duration - fadeOut)}:d=${_number(fadeOut)}',
        'adelay=$delayMs|$delayMs:all=1',
      ];
      graph.add('[$index:a:0]${steps.join(',')}[a$index]');
    }

    final speechTracks = <int>[
      for (var index = 0; index < inputs.length; index++)
        if (inputs[index].type == 'aroll') index,
    ];
    final sidechainTracks = <int>[
      for (var index = 0; index < inputs.length; index++)
        if ((inputs[index].type == 'bgm' || inputs[index].type == 'sfx') &&
            (inputs[index].clip['duckingEnabled'] as bool? ?? true))
          index,
    ];
    final finalLabels = <String>[];
    if (speechTracks.isNotEmpty && sidechainTracks.isNotEmpty) {
      graph.add(
        '${speechTracks.map((index) => '[a$index]').join()}'
        'amix=inputs=${speechTracks.length}:duration=longest:normalize=0[voice]',
      );
      final voiceLabels = [
        for (var index = 0; index < sidechainTracks.length; index++) '[voice$index]',
      ];
      graph.add('[voice]asplit=${voiceLabels.length}${voiceLabels.join()}');
      var sidechainIndex = 0;
      for (var index = 0; index < inputs.length; index++) {
        final label = 'a$index';
        if (sidechainTracks.contains(index)) {
          final duckLabel = 'duck$index';
          final level = ((inputs[index].clip['duckingLevel'] as num?)?.toDouble() ?? 0.25)
              .clamp(0.0, 1.0)
              .toDouble();
          graph.add(
            '[$label][voice$sidechainIndex]'
            'sidechaincompress=threshold=${_number(level.clamp(0.01, 1.0).toDouble())}'
            ':ratio=8:attack=20:release=250[$duckLabel]',
          );
          finalLabels.add('[$duckLabel]');
          sidechainIndex++;
        } else {
          finalLabels.add('[$label]');
        }
      }
    } else {
      for (var index = 0; index < inputs.length; index++) {
        finalLabels.add('[a$index]');
      }
    }
    graph.add(
      '${finalLabels.join()}amix=inputs=${finalLabels.length}:duration=longest:normalize=0,'
      'alimiter=limit=0.98,atrim=duration=${_number(durationSec)}[out]',
    );
    command.addAll([
      '-filter_complex ${_quote(graph.join(';'))}',
      '-map "[out]"',
      '-vn',
      '-c:a aac',
      '-b:a 192k',
      '-ar 44100',
      '-ac 2',
      '-t ${_number(durationSec)}',
      '-movflags +faststart',
      '-y ${_quote(outputPath)}',
    ]);
    await execute(
      command.join(' '),
      onProgress: onProgress,
      onLog: onLog,
      expectedDuration: Duration(milliseconds: (durationSec * 1000).round()),
    );
    if (!await File(outputPath).exists()) {
      throw FileSystemException('FFmpeg completed without producing the mixed audio file.', outputPath);
    }
    return true;
  }

  static String _volumeFilter(Map<String, dynamic> clip) {
    final baseVolume =
        ((clip['volume'] as num?)?.toDouble() ?? 1.0).clamp(0.0, 2.0).toDouble();
    final rawPoints = clip['volumeKeyframes'];
    if (rawPoints is! List || rawPoints.isEmpty) {
      return 'volume=${_number(baseVolume)}';
    }
    final points = rawPoints.whereType<Map>().map((point) {
      final time = (point['time'] as num?)?.toDouble();
      final value = (point['value'] as num?)?.toDouble();
      if (time == null ||
          value == null ||
          !time.isFinite ||
          !value.isFinite ||
          value < 0) {
        return null;
      }
      return (time: time, value: value);
    }).whereType<({double time, double value})>().toList()
      ..sort((left, right) => left.time.compareTo(right.time));
    if (points.isEmpty) return 'volume=${_number(baseVolume)}';
    var expression = _number(points.last.value);
    for (var index = points.length - 1; index > 0; index--) {
      final start = points[index - 1];
      final end = points[index];
      if (end.time <= start.time) continue;
      final delta = _number(end.value - start.value);
      expression =
          'if(lt(t,${_number(end.time)}),${_number(start.value)}+$delta*'
          '(t-${_number(start.time)})/${_number(end.time - start.time)},$expression)';
    }
    expression = 'if(lt(t,${_number(points.first.time)}),'
        '${_number(points.first.value)},$expression)';
    expression = '($expression)*${_number(baseVolume)}';
    return "volume='${_escapeFilterExpression(expression)}':eval=frame";
  }

  static List<String> _atempoFilters(double speed) {
    final filters = <String>[];
    var remaining = speed;
    while (remaining > 2.0) {
      filters.add('atempo=2.0');
      remaining /= 2.0;
    }
    while (remaining < 0.5) {
      filters.add('atempo=0.5');
      remaining /= 0.5;
    }
    if ((remaining - 1.0).abs() > 0.000001) {
      filters.add('atempo=${_number(remaining)}');
    }
    return filters;
  }

  static String _number(double value) =>
      value.toStringAsFixed(6).replaceFirst(RegExp(r'\.?0+$'), '');

  static String _escapeFilterExpression(String value) =>
      value.replaceAll("'", r"\'");

  static String _quote(String value) =>
      '"${value.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';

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
