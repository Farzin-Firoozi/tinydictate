#!/usr/bin/env bash
# Builds dist/TinyDictate-<version>.zip and its .sha256, and updates the Homebrew cask in packaging/.
# Ad-hoc signed, not notarized. Publishes nothing.
set -euo pipefail
die() { echo "error: $*" >&2; exit 1; }

cd "$(dirname "${BASH_SOURCE[0]}")/.."
CASK=packaging/homebrew/tinydictate.rb
VERSION="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "no x.y.z version in Info.plist"

# A published zip must match its tag, and rebuilding one would change its checksum.
[[ -z "$(git tag --list "v$VERSION")" ]] || die "v$VERSION is already tagged, raise the version in Info.plist first"
[[ -z "$(git status --porcelain -- . ":!$CASK")" ]] || die "commit your changes first"

./build.sh
ZIP="TinyDictate-$VERSION.zip"
CHECK="$(mktemp -d)"
trap 'rm -rf "$CHECK"' EXIT
ditto -c -k --keepParent --norsrc --noextattr --noqtn build/TinyDictate.app "$CHECK/$ZIP"

# Check what users will get, not what was built.
ditto -x -k "$CHECK/$ZIP" "$CHECK"
OUT="$CHECK/TinyDictate.app"
codesign --verify --deep --strict "$OUT" || die "signature is broken"
ln -s "$OUT/Contents/MacOS/TinyDictate" "$CHECK/tinydictate"
[[ "$("$CHECK/tinydictate" --version)" == "$VERSION" ]] || die "the command does not work through a link"
for file in AppIcon.icns TinyASR-LICENSE models/silero_vad.onnx models/tinylid.bin models/tinypar.tpar; do
  [[ -s "$OUT/Contents/Resources/$file" ]] || die "missing $file"
done
[[ "$(strings "$OUT/Contents/MacOS/TinyDictate" | grep -cF "$HOME" || true)" == 0 ]] || die "your home folder path is in the app"

mkdir -p dist
mv "$CHECK/$ZIP" dist/
(cd dist && shasum -a 256 "$ZIP" > "$ZIP.sha256")
SHA="$(cut -d' ' -f1 "dist/$ZIP.sha256")"
sed -i '' -E "s/^  version \".*\"/  version \"$VERSION\"/; s/^  sha256 \".*\"/  sha256 \"$SHA\"/" "$CASK"
echo "Built dist/$ZIP from $(git rev-parse --short HEAD)"
echo "sha256 $SHA"
