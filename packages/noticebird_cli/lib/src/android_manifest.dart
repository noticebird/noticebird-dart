import 'dart:convert';
import 'dart:typed_data';

/// The version name and code a compiled `AndroidManifest.xml` gives its app,
/// as Android and `package_info_plus` read them; each null when the manifest
/// does not hold it as a value of its own.
typedef ManifestVersion = ({String? name, String? code});

/// Reads the manifest of an APK, in Android's binary XML. Throws a
/// [FormatException] for anything else.
ManifestVersion versionInApk(Uint8List bytes) {
  try {
    return _binaryXml(ByteData.sublistView(bytes));
  } on RangeError {
    throw const FormatException('a damaged manifest');
  }
}

/// Reads the manifest of an app bundle, a protocol buffer (aapt2's
/// `XmlNode`). Throws a [FormatException] for anything else.
ManifestVersion versionInBundle(Uint8List bytes) {
  try {
    return _protocolBuffer(bytes);
  } on RangeError {
    throw const FormatException('a damaged manifest');
  }
}

/// Android's resource ids of the attributes, the same in every release: an
/// attribute's name may have been taken out of the manifest.
const _versionCode = 0x0101021b;
const _versionName = 0x0101021c;
const _versionCodeMajor = 0x01010576;

/// Android puts the major code in front of the 32 bits of the code.
String? _longCode(int? code, int? major) =>
    code == null ? null : '${(major ?? 0) << 32 | code}';

// Binary XML -----------------------------------------------------------------

ManifestVersion _binaryXml(ByteData xml) {
  int half(int at) => xml.getUint16(at, Endian.little);
  int word(int at) => xml.getUint32(at, Endian.little);
  if (half(0) != 0x3) throw const FormatException('no binary manifest');
  var strings = const <String>[];
  var resourceIds = const <int>[];
  for (var at = half(2); at < xml.lengthInBytes;) {
    final size = word(at + 4);
    if (size < 8) throw const FormatException('a damaged manifest');
    switch (half(at)) {
      case 0x1:
        strings = _stringPool(ByteData.sublistView(xml, at, at + size));
      case 0x180:
        resourceIds = [for (var id = at + 8; id < at + size; id += 4) word(id)];
      case 0x102:
        // The first element is the manifest itself.
        final element = at + half(at + 2);
        final attributes = element + half(element + 8);
        final attributeBytes = half(element + 10);
        String? name;
        int? code;
        int? major;
        for (var index = 0; index < half(element + 12); index++) {
          final attribute = attributes + index * attributeBytes;
          final nameIndex = word(attribute + 4);
          if (nameIndex >= resourceIds.length) continue;
          final type = xml.getUint8(attribute + 15);
          final data = word(attribute + 16);
          final isNumber = type == 0x10 || type == 0x11;
          switch (resourceIds[nameIndex]) {
            case _versionName when type == 0x3:
              name = strings[data];
            case _versionCode when isNumber:
              code = data;
            case _versionCodeMajor when isNumber:
              major = data;
          }
        }
        return (name: name, code: _longCode(code, major));
    }
    at += size;
  }
  throw const FormatException('an empty manifest');
}

List<String> _stringPool(ByteData pool) {
  int word(int at) => pool.getUint32(at, Endian.little);
  final count = word(8);
  final isUtf8 = word(16) & 0x100 != 0;
  final start = word(20);
  final offsets = pool.getUint16(2, Endian.little);

  String text(int at) {
    if (isUtf8) {
      // The length in characters, then in bytes, each in one or two bytes.
      at += pool.getUint8(at) & 0x80 == 0 ? 1 : 2;
      var bytes = pool.getUint8(at++);
      if (bytes & 0x80 != 0) bytes = (bytes & 0x7f) << 8 | pool.getUint8(at++);
      return utf8.decode(
        Uint8List.sublistView(pool, at, at + bytes),
        allowMalformed: true,
      );
    }
    var units = pool.getUint16(at, Endian.little);
    at += 2;
    if (units & 0x8000 != 0) {
      units = (units & 0x7fff) << 16 | pool.getUint16(at, Endian.little);
      at += 2;
    }
    return String.fromCharCodes([
      for (var unit = 0; unit < units; unit++)
        pool.getUint16(at + 2 * unit, Endian.little),
    ]);
  }

  return [
    for (var index = 0; index < count; index++)
      text(start + word(offsets + 4 * index)),
  ];
}

// Protocol buffer ------------------------------------------------------------

/// The fields of aapt2's messages this reads.
const _nodeElement = 1;
const _elementAttribute = 4;
const _attributeValue = 3;
const _attributeResourceId = 5;

ManifestVersion _protocolBuffer(Uint8List bytes) {
  final element = _fields(bytes)[_nodeElement]?.firstOrNull;
  if (element is! Uint8List) throw const FormatException('no bundle manifest');
  final values = <int, String>{
    for (final attribute in _fields(element)[_elementAttribute] ?? const [])
      if (attribute is Uint8List)
        if (_fields(attribute) case {
          _attributeResourceId: [final int id, ...],
          _attributeValue: [final Uint8List value, ...],
        })
          id: utf8.decode(value, allowMalformed: true),
  };
  int? number(int id) => int.tryParse(values[id] ?? '');
  final name = values[_versionName];
  return (
    // A reference (`@string/version`) is no value of its own.
    name: name == null || name.startsWith('@') ? null : name,
    code: _longCode(number(_versionCode), number(_versionCodeMajor)),
  );
}

/// The fields of the message [bytes], by number: a number as an [int], a
/// text or message as its bytes.
Map<int, List<Object>> _fields(Uint8List bytes) {
  final fields = <int, List<Object>>{};
  var at = 0;
  int varint() {
    var value = 0;
    for (var shift = 0; ; shift += 7) {
      final byte = bytes[at++];
      value |= (byte & 0x7f) << shift;
      if (byte & 0x80 == 0) return value;
      if (shift > 56) throw const FormatException('a damaged manifest');
    }
  }

  while (at < bytes.length) {
    final tag = varint();
    final Object value;
    switch (tag & 7) {
      case 0:
        value = varint();
      case 1:
        value = Uint8List.sublistView(bytes, at, at += 8);
      case 2:
        final length = varint();
        value = Uint8List.sublistView(bytes, at, at += length);
      case 5:
        value = Uint8List.sublistView(bytes, at, at += 4);
      default:
        throw const FormatException('no bundle manifest');
    }
    (fields[tag >> 3] ??= []).add(value);
  }
  return fields;
}
