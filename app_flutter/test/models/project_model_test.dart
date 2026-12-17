import 'package:flutter_test/flutter_test.dart';
import 'package:executor_studio_v2/models/project_model.dart';

void main() {
  Map<String, dynamic> legacyClip({
    String trackType = 'broll',
    String? layout,
    double posX = 0.0,
    double posY = 0.0,
  }) =>
      {
        'id': 'clip-1',
        'trackType': trackType,
        'mediaUri': '/tmp/clip.mp4',
        'label': 'Clip',
        'start': 0.0,
        'end': 2.0,
        if (layout != null) 'layout': layout,
        'posX': posX,
        'posY': posY,
      };

  test('legacy clips receive backward-compatible visual defaults', () {
    final clip = TimelineClip.fromJson(legacyClip());

    expect(clip.layout, 'fullscreen');
    expect(clip.warmth, 0.0);
    expect(clip.vignette, 0.0);
    expect(clip.fontSizeRatio, 0.055);
    expect(clip.duckingLevel, 0.25);
    expect(clip.speedCurve, isEmpty);
    expect(clip.beatMarkers, isEmpty);
  });

  test('ducking level is constrained to its documented range', () {
    final clip = TimelineClip.fromJson(
      legacyClip()..addAll({'duckingLevel': 1.5}),
    );

    expect(clip.duckingLevel, 1.0);
  });

  test('legacy text offsets migrate to normalized position coordinates', () {
    final clip = TimelineClip.fromJson(
      legacyClip(trackType: 'text', posX: 0.1, posY: -0.08),
    );

    expect(clip.textX, 0.6);
    expect(clip.textY, 0.7);
  });

  test('layout aliases and new visual values survive JSON round trips', () {
    final clip = TimelineClip.fromJson(
      legacyClip(layout: 'pip_circle')
        ..addAll({
          'warmth': 0.3,
          'vignette': 0.6,
          'textX': 0.25,
          'textY': 0.4,
          'fontSizeRatio': 0.08,
        }),
    );
    final restored = TimelineClip.fromJson(clip.toJson());

    expect(restored.layout, 'pip-circle');
    expect(restored.warmth, 0.3);
    expect(restored.vignette, 0.6);
    expect(restored.textX, 0.25);
    expect(restored.textY, 0.4);
    expect(restored.fontSizeRatio, 0.08);
  });

  test('AI bridge and cinematic/audio controls survive JSON round trips', () {
    final clip = TimelineClip.fromJson(
      legacyClip().cast<String, dynamic>()
        ..addAll({
          'slotId': 'slot_01',
          'brollPrompt': 'Sunrise over the city',
          'htmlCode': '<div>callout</div>',
          'sfxJsCode': 'playHit()',
          'sfxQuery': 'soft riser',
          'lumaMatteHtml': '<canvas></canvas>',
          'xfadeName': 'smoothleft',
          'paramsSchema': {'speed': {'type': 'number'}},
          'paramsValues': {'speed': 1.4},
          'musicMood': 'calm piano',
          'fadeIn': 1.2,
          'fadeOut': 2.4,
          'duckingEnabled': true,
          'duckingLevel': 0.35,
          'crossfadeSec': 0.8,
          'loop': true,
          'speedCurve': [
            {'time': 0.0, 'value': 1.0},
            {'time': 1.0, 'value': 1.5},
          ],
          'kenBurns': {
            'startScale': 1.0,
            'endScale': 1.2,
            'startX': 0.2,
            'endX': 0.8,
            'startY': 0.3,
            'endY': 0.7,
          },
          'letterboxRatio': 2.39,
          'filmGrain': 0.2,
          'glowStrength': 0.3,
          'beatMarkers': [1.0, 2.5],
        }),
    );
    final restored = TimelineClip.fromJson(clip.toJson());

    expect(restored.slotId, 'slot_01');
    expect(restored.paramsValues['speed'], 1.4);
    expect(restored.musicMood, 'calm piano');
    expect(restored.duckingLevel, 0.35);
    expect(restored.speedCurve, hasLength(2));
    expect(restored.kenBurns?.endScale, 1.2);
    expect(restored.letterboxRatio, 2.39);
    expect(restored.beatMarkers, [1.0, 2.5]);
  });

  test('legacy project items without IDs receive unique persisted IDs', () {
    final project = VideoProject.fromJson({
      'id': 'project',
      'title': 'Legacy',
      'clips': [
        {'trackType': 'bgm', 'start': 0, 'end': 5},
        {'trackType': 'text', 'start': 0, 'end': 2},
      ],
    });

    expect(project.clips.map((clip) => clip.id).toList(), ['bgm_01', 'txt_02']);
    expect(
      VideoProject.fromJson(project.toJson()).clips.map((clip) => clip.id).toList(),
      ['bgm_01', 'txt_02'],
    );
  });
}
