import 'dart:convert';
import 'dart:typed_data';

/// The texts directly in the dictionary of the property list [bytes], an
/// `Info.plist`: a built app holds it in the binary format, a hand-written
/// one is XML. Throws a [FormatException] for anything else.
Map<String, String> propertyListTexts(Uint8List bytes) =>
    ascii.decode(bytes.take(6).toList(), allowInvalid: true) == 'bplist'
    ? _binary(bytes)
    : _xml(utf8.decode(bytes));

Map<String, String> _binary(Uint8List bytes) {
  const damaged = FormatException('a damaged property list');
  int number(int offset, int count) {
    if (offset < 0 || offset + count > bytes.length) throw damaged;
    var value = 0;
    for (var at = offset; at < offset + count; at++) {
      value = value << 8 | bytes[at];
    }
    return value;
  }

  final trailer = bytes.length - 32;
  final offsetBytes = number(trailer + 6, 1);
  final referenceBytes = number(trailer + 7, 1);
  final offsetTable = number(trailer + 24, 8);
  int objectAt(int reference) =>
      number(offsetTable + reference * offsetBytes, offsetBytes);

  /// The count of the object at [offset], and where what it counts starts:
  /// a count over 14 is an integer object of its own.
  (int count, int start) counted(int offset) {
    final low = number(offset, 1) & 0xf;
    if (low != 0xf) return (low, offset + 1);
    final width = 1 << (number(offset + 1, 1) & 0xf);
    return (number(offset + 2, width), offset + 2 + width);
  }

  String? text(int offset) {
    final (count, start) = counted(offset);
    switch (number(offset, 1) >> 4) {
      case 0x5 when start + count <= bytes.length:
        return ascii.decode(bytes.sublist(start, start + count));
      case 0x6:
        return String.fromCharCodes([
          for (var index = 0; index < count; index++)
            number(start + 2 * index, 2),
        ]);
      default:
        return null;
    }
  }

  final top = objectAt(number(trailer + 16, 8));
  if (number(top, 1) >> 4 != 0xd) throw damaged;
  final (count, keys) = counted(top);
  final values = keys + count * referenceBytes;
  String? textOf(int references, int index) => text(
    objectAt(number(references + index * referenceBytes, referenceBytes)),
  );
  return {
    for (var index = 0; index < count; index++)
      if ((textOf(keys, index), textOf(values, index)) case (
        final key?,
        final value?,
      ))
        key: value,
  };
}

final _xmlTag = RegExp(r'<(/?)(dict|array|key|string)>([^<]*)');

Map<String, String> _xml(String text) {
  final texts = <String, String>{};
  var depth = 0;
  String? key;
  for (final tag in _xmlTag.allMatches(text)) {
    final closes = tag[1]!.isNotEmpty;
    switch (tag[2]) {
      case 'dict' || 'array':
        depth += closes ? -1 : 1;
        key = null;
      case 'key' when !closes && depth == 1:
        key = _unescaped(tag[3]!);
      case 'string' when !closes && depth == 1 && key != null:
        texts[key] = _unescaped(tag[3]!);
        key = null;
    }
  }
  if (texts.isEmpty) throw const FormatException('no property list');
  return texts;
}

String _unescaped(String text) => text
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');
