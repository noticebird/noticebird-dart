import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:noticebird_protocol/noticebird_protocol.dart';

/// What [event] is deduplicated by within the client's window: the
/// exception type plus the frames it is known by ([groupedFrames]), or the
/// grouping key.
String deduplicationKey(CrashEvent event) {
  final source = switch (event.groupingKey) {
    final groupingKey? => {'groupingKey': groupingKey},
    null => {
      'exceptionType': event.exception.type,
      'frames': groupedFrames(event.exception.stackTrace),
    },
  };
  return sha256.convert(utf8.encode(canonicalJsonEncode(source))).toString();
}
