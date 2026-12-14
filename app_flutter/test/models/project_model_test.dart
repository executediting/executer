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
}
