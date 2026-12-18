import 'package:flutter_test/flutter_test.dart';
import 'package:executor_studio_v2/services/ai_recipe_parser.dart';

void main() {
  test('stitches a chunked blueprint with all supported recipe modules', () {
    final recipe = AiRecipeParser.decodeParts([
      '''```json
// PART 2/2
  "graphics": [{"id": "graphic_01", "start": 2.0, "end": 4.0}],
  "beatMarkers": [1.0, 2.5],
  "colorGrading": {"exposure": 0.2, "temperature": -0.1}
}
// END
```''',
      '''```json
// PART 1/2
{
  "cuts": [{"start": 0.0, "end": 2.5, "keep": true}],
  "brolls": [{"id": "broll_01", "start": 1.0, "end": 3.0}],
  "captions": [{"id": "caption_01", "start": 0.5, "end": 2.0}],
  "bgmTracks": [{"id": "music_01", "start": 0.0, "end": 8.0}],
  "sfx": [{"id": "sfx_01", "start": 1.0, "end": 1.5}],
// END
```''',
    ]);

    expect(recipe['cuts'], hasLength(1));
    expect(recipe['brolls'], hasLength(1));
    expect(recipe['captions'], hasLength(1));
    expect(recipe['bgmTracks'], hasLength(1));
    expect(recipe['sfx'], hasLength(1));
    expect(recipe['graphics'], hasLength(1));
    expect(recipe['beatMarkers'], [1.0, 2.5]);
    expect(recipe['colorGrading']['exposure'], 0.2);
  });

  test('rejects missing and duplicate chunk indexes', () {
    expect(
      () => AiRecipeParser.decodeParts([
        '// PART 1/2\n{"clips":[]}\n// END',
      ]),
      throwsFormatException,
    );
    expect(
      () => AiRecipeParser.decodeParts([
        '// PART 1/2\n{"clips":[]}\n// END',
        '// PART 1/2\n{"clips":[]}\n// END',
      ]),
      throwsFormatException,
    );
  });
}
