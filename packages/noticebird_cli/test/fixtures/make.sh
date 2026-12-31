#!/usr/bin/env bash
#
# Makes the binaries in this folder again: one function in a library for
# Android and one for iOS, with their symbols, and the plist and the dex of
# an app. Needs LLVM (clang, lld, dsymutil), Python and Java, and R8 as
# R8_JAR (https://storage.googleapis.com/r8-releases/raw/<version>/r8.jar).
# The tests name the debug ids, so new binaries come with new ids there.
set -euo pipefail

target="$(cd "$(dirname "$0")" && pwd)"
cd "$(mktemp -d)"
keep() { gzip -9 -n -c "$1" >"$target/$2.gz"; }

cat >add.c <<'C'
__attribute__((visibility("default"))) int add(int a, int b) {
  return a < 0 ? b : a + b;
}
C
compile=(clang -g -O1 -fPIC -fdebug-compilation-dir=/src)

for abi in arm64:aarch64-linux-android24 armv7:armv7a-linux-androideabi24; do
  name="add-${abi%%:*}.so"
  link=("${compile[@]}" -target "${abi#*:}" -nostdlib -shared -fuse-ld=lld
    -Wl,-z,max-page-size=4096 add.c)
  "${link[@]}" -Wl,--build-id=sha1 -o "$name"
  llvm-strip --strip-unneeded -o "$name.stripped" "$name"
  keep "$name" "$name"
  keep "$name.stripped" "$name.stripped"
done
llvm-strip --strip-debug -o names add-arm64.so
keep names add-arm64.so.sym
llvm-objcopy --only-keep-debug add-arm64.so lines
keep lines add-arm64.so.dbg
llvm-objcopy --strip-sections add-arm64.so.stripped packed
keep packed add-arm64.so.packed
"${link[@]}" -Wl,--build-id=none -o no-id
keep no-id add-without-id.so

for arch in arm64 x86_64; do
  "${compile[@]}" -target "$arch-apple-ios15.0" -c -o "$arch.o" add.c
  ld64.lld -arch "$arch" -platform_version ios 15.0 15.0 -dylib \
    -undefined dynamic_lookup -install_name @rpath/Add.framework/Add \
    -o "$arch" "$arch.o"
  dsymutil -o "$arch.dSYM" "$arch"
  # As an app ships it: the map to the object files goes.
  llvm-strip -S "$arch"
done
llvm-lipo -create arm64 x86_64 -output Add
llvm-lipo -create ./*.dSYM/Contents/Resources/DWARF/* -output Add.dwarf
keep Add Add
keep Add.dwarf Add.dwarf

python3 - <<'P'
import plistlib
info = {
    "CFBundleExecutable": "Runner",
    "CFBundleName": "Tëst ✓",
    "CFBundleShortVersionString": "1.4.0",
    "CFBundleVersion": "57",
    "Nested": {"CFBundleVersion": "99"},
    **{f"Key{n}": n for n in range(20)},
}
for name, kind in ("binary", plistlib.FMT_BINARY), ("xml", plistlib.FMT_XML):
    with open(name, "wb") as file:
        plistlib.dump(info, file, fmt=kind)
P
keep binary Info.plist
keep xml Info.xml.plist

cat >Main.java <<'J'
package com.example;

public class Main {
  static int triple(int x) {
    if (x < 0) throw new IllegalStateException("negative " + x);
    return x * 3;
  }

  public static void main(String[] args) {
    System.out.println(triple(args.length));
  }
}
J
echo '-keep class com.example.Main { public static void main(java.lang.String[]); }' >rules
javac --release 11 -d classes Main.java
jar cf main.jar -C classes com
java_home="$(dirname "$(dirname "$(readlink -f "$(command -v java)")")")"
r8() { java -cp "$R8_JAR" "com.android.tools.r8.$1" --release --lib "$java_home" "${@:2}"; }
mkdir minified plain
r8 R8 --min-api 24 --pg-conf rules --pg-map-output mapping.txt --output minified main.jar
# A library that went through R8 on its own, in an app that did not.
r8 R8 --classfile --pg-conf rules --output library.jar main.jar
r8 D8 --min-api 24 --output plain library.jar
keep minified/classes.dex classes-minified.dex
keep plain/classes.dex classes-plain.dex
keep mapping.txt mapping.txt
