#!/bin/bash
# Builds build/TinyDictate.app. Needs Xcode, Rust, and TinyASR cloned to ~/tinyasr (or set TINYASR_DIR).
set -euo pipefail
cd "$(dirname "$0")"
SRC="${TINYASR_DIR:-$HOME/tinyasr}"
APP=build/TinyDictate.app
if [ ! -f lib/libtinyasr.a ]; then
  (cd "$SRC" && MACOSX_DEPLOYMENT_TARGET=13.0 RUSTFLAGS="--remap-path-prefix=$HOME=~" cargo build --release --features c-api --target-dir "$OLDPWD/build/rust")
  mkdir -p lib && cp build/rust/release/libtinyasr.a lib/
fi
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/models"
cp Info.plist "$APP/Contents/"
cp AppIcon.icns "$APP/Contents/Resources/"
cp "$SRC/LICENSE" "$APP/Contents/Resources/TinyASR-LICENSE"
for f in silero_vad.onnx tinylid.bin tinypar.tpar; do
  gunzip -c "$SRC/models/$f.gz" > "$APP/Contents/Resources/models/$f"
done
swiftc -O -swift-version 5 -target arm64-apple-macos13.0 -import-objc-header bridge.h -I "$SRC/include" \
  *.swift lib/libtinyasr.a -o "$APP/Contents/MacOS/TinyDictate"
codesign --force --sign - "$APP"
