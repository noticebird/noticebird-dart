// BreadcrumbNames.typeName: the name a breadcrumb gives a type, for an
// observer an app writes.

import 'package:noticebird/noticebird.dart';
import 'package:noticebird/testing.dart';
import 'package:test/test.dart';

void main() {
  for (final (type, name) in [
    ('ProfileState', 'ProfileState'),
    ('_ProfileBloc', 'ProfileBloc'),
    ('Foo<Bar>', 'Foo'),
    ('_Box<Map<String, int>>', 'Box'),
    (r'_$ReauthenticateImpl', 'Reauthenticate'),
    ('minified:aB', 'minified_aB'),
    (r'$ProfileState', 'ProfileState'),
    ('RefreshToken', 'RefreshToken_'),
    ('ForgotPasswordCubit', 'ForgotPasswordCubit'),
    ('Build20261231235959', 'Build202612312'),
    ('_', ''),
    ('?', ''),
  ]) {
    test('the type $type is named $name', () {
      expect(BreadcrumbNames.typeName(type), name);
    });
  }

  test('a name it gives reaches an event in every field of a step', () async {
    final recorder = NoticebirdRecorder();
    addTearDown(recorder.close);
    final names = [
      for (final type in [
        'minified:aB',
        r'_$ReauthenticateImpl',
        'Foo<Bar>',
        r'$ProfileState',
        'RefreshToken',
        'Build20261231235959',
      ])
        BreadcrumbNames.typeName(type),
    ];
    for (final name in names) {
      recorder.client.addBreadcrumb(
        '$name changed',
        action: 'state.$name',
        details: {'state': name},
      );
    }
    await recorder.client.captureException(StateError('end'), StackTrace.empty);

    final event = recorder.events.single;
    expect(event['breadcrumbDrops'], isNull);
    expect(
      [
        for (final step in event['breadcrumbs']! as List<Object?>)
          {...step! as Map<String, Object?>}..remove('at'),
      ],
      [
        for (final name in names)
          {
            'message': '$name changed',
            'action': 'state.$name',
            'details': {'state': name},
          },
      ],
    );
  });
}
