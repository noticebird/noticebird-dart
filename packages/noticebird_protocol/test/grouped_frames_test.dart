// The frames an error is known by. The client deduplicates by them and the
// platform groups by them: another answer here opens a new issue for an error
// that has one.

import 'package:noticebird_protocol/noticebird_protocol.dart';
import 'package:test/test.dart';

void main() {
  test('a frame loses its number, line and column', () {
    expect(
      groupedFrames(
        '#0 Cart.add (package:app/cart.dart:12:5)\n'
        '  #12      AuthBloc.token= (package:app/auth.dart:7)',
      ),
      [
        'Cart.add (package:app/cart.dart)',
        'AuthBloc.token= (package:app/auth.dart)',
      ],
    );
  });

  test('the frames no event before 0.11.0 carried do not count', () {
    for (final frame in [
      '#0 Cart.add.<anonymous closure> (package:app/cart.dart:12:5)',
      '#0 new Session (package:app/session.dart:3:1)',
      '#0 Session.open (package:app/session.dart)',
      '#0 List.first (dart:core-patch/growable_array.dart:1:1)',
      '<no-app-frames>',
      '',
    ]) {
      expect(isGroupedFrame(frame), isFalse, reason: frame);
      expect(
        groupedFrames('$frame\n#1 Cart.add (package:app/cart.dart:12:5)'),
        ['Cart.add (package:app/cart.dart)'],
        reason: frame,
      );
    }
  });

  test('the first eight that count are taken, past those that do not', () {
    final trace = [
      for (var i = 0; i < 10; i++) ...[
        '#$i f$i.<anonymous closure> (package:app/a.dart:$i:1)',
        '#$i f$i (package:app/a.dart:$i:1)',
      ],
    ].join('\n');

    expect(groupedFrames(trace), [
      for (var i = 0; i < maxGroupedFrames; i++) 'f$i (package:app/a.dart)',
    ]);
  });
}
