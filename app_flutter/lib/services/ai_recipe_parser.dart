import 'dart:convert';

class AiRecipeParser {
  static final RegExp _partHeader = RegExp(
    r'^\s*//\s*PART\s+(\d+)\s*/\s*(\d+)\s*$',
    multiLine: true,
    caseSensitive: false,
  );
  static final RegExp _partEnd = RegExp(
    r'^\s*//\s*END\s*$',
    multiLine: true,
    caseSensitive: false,
  );
  static final RegExp _codeFence = RegExp(r'```(?:json)?', caseSensitive: false);

  static String clean(String raw) => raw
      .replaceAll(_codeFence, '')
      .replaceAll(_partHeader, '')
      .replaceAll(_partEnd, '')
      .trim();

  static Map<String, dynamic> decodeParts(Iterable<String> rawParts) {
    final combined = rawParts.map((part) => part.replaceAll(_codeFence, '')).join('\n');
    final headers = _partHeader.allMatches(combined).toList();
    String jsonText;
    if (headers.isEmpty) {
      jsonText = clean(combined);
    } else {
      final parts = <int, String>{};
      int? expectedCount;
      for (var index = 0; index < headers.length; index++) {
        final header = headers[index];
        final number = int.parse(header.group(1)!);
        final count = int.parse(header.group(2)!);
        if (number < 1 || count < 1 || number > count) {
          throw const FormatException('Part numbers must be between 1 and the total count.');
        }
        if (expectedCount != null && expectedCount != count) {
          throw const FormatException('The part count does not match across queued parts.');
        }
        if (parts.containsKey(number)) {
          throw FormatException('Part $number was supplied more than once.');
        }
        expectedCount = count;
        final end = index + 1 < headers.length ? headers[index + 1].start : combined.length;
        final payload = combined.substring(header.end, end).replaceAll(_partEnd, '').trim();
        parts[number] = payload;
      }
      if (parts.length != expectedCount) {
        throw FormatException('Expected $expectedCount parts, but received ${parts.length}.');
      }
      for (var number = 1; number <= expectedCount!; number++) {
        if (!parts.containsKey(number)) {
          throw FormatException('Part $number is missing.');
        }
      }
      jsonText = List.generate(expectedCount!, (index) => parts[index + 1]!)
          .join('\n');
      jsonText = clean(jsonText);
    }

    final decoded = jsonDecode(jsonText);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('The AI recipe must be a JSON object.');
    }
    return decoded;
  }
}
