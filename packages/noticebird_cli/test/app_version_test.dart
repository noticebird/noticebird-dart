import 'dart:convert';
import 'dart:typed_data';

import 'package:noticebird_cli/src/android_manifest.dart';
import 'package:noticebird_cli/src/property_list.dart';
import 'package:test/test.dart';

import 'support/fixtures.dart';

void main() {
  for (final name in ['Info.plist', 'Info.xml.plist']) {
    test('$name gives the texts of the app itself', () {
      final texts = propertyListTexts(fixture(name));
      expect(texts['CFBundleShortVersionString'], '1.4.0');
      // Not the one of a dictionary within it.
      expect(texts['CFBundleVersion'], '57');
      expect(texts['CFBundleName'], 'Tëst ✓');
      expect(texts['Key1'], isNull);
    });
  }

  for (final utf8Strings in [false, true]) {
    test('an APK manifest with ${utf8Strings ? 'UTF-8' : 'UTF-16'} texts', () {
      expect(
        versionInApk(
          apkManifest(
            versionName: '1.4.0-beta',
            versionCode: 2057,
            utf8Strings: utf8Strings,
          ),
        ),
        (name: '1.4.0-beta', code: '2057'),
      );
    });
  }

  test('a major version code stands in front of the code, as Android has '
      'it', () {
    expect(
      versionInApk(
        apkManifest(versionName: '1', versionCode: 7, versionCodeMajor: 1),
      ).code,
      '4294967303',
    );
  });

  test('an app bundle manifest gives the version of the app itself', () {
    expect(
      versionInBundle(bundleManifest(versionName: '1.4.0', versionCode: '57')),
      (name: '1.4.0', code: '57'),
    );
  });

  test('a version the manifest only refers to is none', () {
    expect(
      versionInBundle(
        bundleManifest(versionName: '@string/v', versionCode: '57'),
      ).name,
      isNull,
    );
  });

  test('a damaged file is a FormatException, whatever is wrong with it', () {
    final apk = apkManifest(versionName: '1.4.0', versionCode: 57);
    final bundle = bundleManifest(versionName: '1.4.0', versionCode: '57');
    final plist = fixture('Info.plist');
    void survives(Object? Function(Uint8List) read, Uint8List bytes) {
      try {
        read(bytes);
      } on FormatException {
        // What the caller turns into a message.
      }
    }

    for (final (read, whole) in [
      (versionInApk, apk),
      (versionInBundle, bundle),
      (propertyListTexts, plist),
    ]) {
      for (var at = 0; at < whole.length; at++) {
        survives(read, whole.sublist(0, at));
        survives(read, Uint8List.fromList(whole)..[at] = 0xff);
      }
    }
    expect(
      () => versionInApk(utf8.encode('<manifest/>  ')),
      throwsFormatException,
    );
  });
}
