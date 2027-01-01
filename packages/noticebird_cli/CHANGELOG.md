## 0.11.1

Moves with `noticebird_native` 0.11.1. No change in this package.

## 0.11.0

New package: `dart run noticebird_cli upload-symbols` uploads every symbol
file of a Flutter release build for iOS and Android to Noticebird: the dSYMs,
the native libraries with their symbols, R8's mapping, and the symbols of
Flutter's engine, which it downloads when the build does not hold them. It
judges the app as it is shipped, by the debug id of each binary in it, waits
until each file has been checked, and fails when one is missing or rejected, or
when a file in the app starts as a native binary and cannot be read as one, or
does not open.
