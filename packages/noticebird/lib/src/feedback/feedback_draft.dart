import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:noticebird_protocol/feedback.dart';
import 'package:noticebird_protocol/noticebird_protocol.dart';

import '../protocol/diagnostics_sanitizer.dart';
import '../protocol/text_sanitizer.dart';

/// A value the host passed that the report refuses, at [path].
final class FeedbackInputException implements Exception {
  const FeedbackInputException(this.path, this.message);

  final String path;
  final String message;

  @override
  String toString() => 'Invalid feedback input at $path: $message';
}

/// A report built from the host's input and the client's context, its trail
/// cut to fit when it is written ([report]).
///
/// Every rule is the report's own, applied by [FeedbackReport.toJson] and
/// the report's checks of a single value: what the client fills in itself
/// and the report refuses is left out where it is optional (a locale, a
/// route template, a user field, a trail item) and fails the report where
/// it is not (the session id, the app and platform metadata), what the host
/// passed and the report refuses is a [FeedbackInputException], and the
/// trail is cut to fit.
final class FeedbackDraft {
  FeedbackDraft._(this._build, this._trail, this.attachment, this._dropped);

  /// Throws a [FeedbackInputException] for a value of the host's the report
  /// refuses: the message redacted and cut to
  /// [FeedbackReport.maxMessageLength] and left empty, [contactEmail],
  /// [userContext] ([FeedbackUserContext.check]) or [relatedEventId]. Throws
  /// a [StateError] for a value of the client's own the report refuses and
  /// cannot do without: [sessionId], [app] or [platform].
  ///
  /// What the host passes as context is sanitised instead
  /// ([sanitizeDiagnostics]): [contextDiagnostics] and then [diagnostics]
  /// lose what the report refuses, and a [screenshot] of no type a report
  /// takes ([FeedbackContentType]) or of more than
  /// [FeedbackAttachmentRef.maxByteLength] bytes is left out; the report's
  /// group [clientNoteGroup] says what went (`dropped_values`,
  /// `screenshot_dropped`), and when the moment was taken
  /// ([momentTakenAt], `moment_taken_at`). [dropped] is told, when the
  /// report is written ([report]), how many values went in all.
  ///
  /// The message loses its U+0000 characters, which no report string may
  /// hold, before it is redacted and cut.
  ///
  /// [userContext] is checked for its shape only and sent as the host gave
  /// it. [trail] is the newest breadcrumbs, oldest first and already
  /// sanitized ([sanitizeTrail]), which left out [trailDropped] values and
  /// steps; a step stamped later than the report allows
  /// ([FeedbackReport.checkTrailItem]) is left out too, and [report] keeps
  /// as many of the newest as fit. What went of the trail, the steps
  /// [report] leaves out included, counts in the note's `dropped_values`,
  /// with the diagnostics values.
  factory FeedbackDraft({
    required String reportId,
    required DateTime createdAt,
    required FeedbackKind kind,
    required String message,
    required FeedbackTrigger? trigger,
    required Uint8List? screenshot,
    required String? contactEmail,
    required Map<String, Map<String, Object?>> contextDiagnostics,
    required Map<String, Map<String, Object?>>? diagnostics,
    required DateTime? momentTakenAt,
    required Map<String, Object?>? userContext,
    required String? relatedEventId,
    required AppMetadata app,
    required PlatformMetadata platform,
    required String? locale,
    required String sessionId,
    required String? routeTemplate,
    required CrashUser? user,
    required List<TypedBreadcrumb> trail,
    int trailDropped = 0,
    void Function(int dropped)? dropped,
  }) {
    // A step stamped later than the report allows goes alone;
    // sanitizeTrail left out the rest the protocol refuses.
    final keptTrail = List<TypedBreadcrumb>.unmodifiable(
      trail.where(
        (item) => _passes(
          () => FeedbackReport.checkTrailItem(item, createdAt: createdAt),
        ),
      ),
    );
    final context = switch (userContext) {
      final values? => _checked(() => FeedbackUserContext.check(values)),
      null => null,
    };
    final (attachment, reference, screenshotDropped) = switch (screenshot) {
      final bytes? => _attachment(bytes),
      null => (null, null, null),
    };
    final userFields = <String, String>{
      'id': ?user?.id,
      'email': ?user?.email,
      'name': ?user?.name,
    };
    final keptLocale = feedbackLocale(locale);
    final keptRoute =
        routeTemplate != null &&
            _passes(() => FeedbackReport.checkRouteTemplate(routeTemplate))
        ? routeTemplate
        : null;
    final safeMessage = sanitizeCrashText(
      message.replaceAll('\u0000', ''),
      maxLength: FeedbackReport.maxMessageLength,
    );
    // Every step given and not carried counts with the rest — one stamped
    // too late, one [report] leaves out — so the note is made per trail.
    final given = trail.length;
    FeedbackReport build(
      List<TypedBreadcrumb> trail, {
      void Function(int dropped)? told,
    }) => FeedbackReport(
      reportId: reportId,
      createdAt: createdAt,
      kind: kind,
      trigger: trigger,
      message: safeMessage,
      contactEmail: contactEmail,
      app: app,
      platform: platform,
      locale: keptLocale,
      routeTemplate: keptRoute,
      sessionId: sessionId,
      relatedEventId: relatedEventId,
      user: userFields.isEmpty
          ? null
          : FeedbackUser(
              id: userFields['id'],
              email: userFields['email'],
              name: userFields['name'],
            ),
      userContext: context,
      trail: trail,
      diagnostics: sanitizeDiagnostics(
        context: contextDiagnostics,
        host: diagnostics ?? const {},
        notes: {
          'screenshot_dropped': ?screenshotDropped,
          'moment_taken_at': ?momentTakenAt?.toUtc(),
        },
        droppedBefore: trailDropped + given - trail.length,
        maxBytes: FeedbackReport.maxDiagnosticsBytes,
        dropped: told,
      ),
      attachments: [?reference],
    );

    // A user field the client holds goes when the report refuses it, or
    // fails the report when the report needs it; what the host passed is
    // the host's to fix.
    for (;;) {
      try {
        build(const []).toJson();
        break;
      } on ProtocolException catch (error) {
        final path = error.path;
        if (path.startsWith(r'$.user.') &&
            userFields.remove(path.substring(7)) != null) {
          continue;
        } else if (_isHostInput(path)) {
          throw FeedbackInputException(path, error.message);
        } else {
          throw StateError('The report refuses the client\'s own $error');
        }
      }
    }

    return FeedbackDraft._(build, keptTrail, attachment, dropped);
  }

  /// What [attempt] answers for the most of the newest of [trail] it takes,
  /// or `null` when it takes not even an empty trail: [attempt] answers
  /// `null` for a trail too large. The encoding grows with every
  /// breadcrumb, so the count is found by halving, between one that fits
  /// and one that does not.
  static T? _fitTrail<T extends Object>(
    List<TypedBreadcrumb> trail,
    T? Function(List<TypedBreadcrumb> trail) attempt,
  ) {
    T? newest(int count) => attempt(trail.sublist(trail.length - count));
    final whole = newest(trail.length);
    if (whole != null) return whole;
    var best = newest(0);
    if (best == null) return null;
    var low = 0;
    var high = trail.length;
    while (high - low > 1) {
      final middle = (low + high) ~/ 2;
      final result = newest(middle);
      if (result != null) {
        low = middle;
        best = result;
      } else {
        high = middle;
      }
    }
    return best;
  }

  final FeedbackReport Function(
    List<TypedBreadcrumb> trail, {
    void Function(int dropped)? told,
  })
  _build;
  final List<TypedBreadcrumb> _trail;
  final void Function(int dropped)? _dropped;

  /// The screenshot's bytes, copied at capture; `null` without one.
  final Uint8List? attachment;

  /// The report with as many of the newest breadcrumbs as fit
  /// [FeedbackReport.maxEncodedBytes]: the oldest go first, and are counted
  /// in the note's `dropped_values`.
  FeedbackReport report() {
    List<TypedBreadcrumb>? fitting(List<TypedBreadcrumb> trail) {
      try {
        _build(trail).toJson();
        return trail;
      } on ProtocolException {
        return null;
      }
    }

    return _build(_fitTrail(_trail, fitting) ?? const [], told: _dropped);
  }

  /// Whether [path] names a value of the host's input rather than of the
  /// client's own context; `$` is the report too large without its trail,
  /// which only the host's content can make it.
  static bool _isHostInput(String path) =>
      path == r'$' ||
      const [
        r'$.message',
        r'$.contact',
        r'$.userContext',
        r'$.relatedEventId',
      ].any(path.startsWith);

  static T _checked<T>(T Function() check) {
    try {
      return check();
    } on ProtocolException catch (error) {
      throw FeedbackInputException(error.path, error.message);
    }
  }

  /// [locale] as a report carries it: `null` for one the report refuses,
  /// which it leaves out. The client's `reportedContext` reads it too, so a
  /// host shows the locale the report sends.
  static String? feedbackLocale(String? locale) =>
      locale != null && _passes(() => FeedbackReport.checkLocale(locale))
      ? locale
      : null;

  static bool _passes(void Function() check) {
    try {
      check();
      return true;
    } on ProtocolException {
      return false;
    }
  }

  /// The screenshot's bytes, copied, and their reference, of the type the
  /// bytes' signature says; or why they are left out: of no type a report
  /// takes, or too many. Their size is checked before they are copied and
  /// hashed.
  static (Uint8List?, FeedbackAttachmentRef?, String?) _attachment(
    Uint8List screenshot,
  ) {
    if (screenshot.lengthInBytes > FeedbackAttachmentRef.maxByteLength) {
      return (null, null, 'too_large');
    }
    final type = FeedbackContentType.values
        .where((type) => type.matches(screenshot))
        .firstOrNull;
    if (type == null) return (null, null, 'unsupported_type');
    final bytes = Uint8List.fromList(screenshot);
    return (
      bytes,
      FeedbackAttachmentRef(
        index: 0,
        contentType: type,
        byteLength: bytes.length,
        sha256: sha256.convert(bytes).toString(),
      ),
      null,
    );
  }
}
