#!/bin/bash
# Plays recorded audio through the app's own recognizer and tracker.
# usage: Tests/run-replay.sh <model.gguf> <script.txt> <audio.wav> [locale] [snapshot folder]
#        Tests/run-replay.sh --build-only <output binary>
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="${TEXTREAM_TEST_BUILD_DIR:-$ROOT/Textream/build/replay}"
mkdir -p "$BUILD/src"
# Compile the production files with a test entry point. The copies differ only
# in what the command line tools cannot compile: the @main marker, Xcode
# previews, and type-level `nonisolated` (a no-op without default isolation).
rm -f "$BUILD"/src/*.swift
for file in "$ROOT"/Textream/Textream/*.swift; do
  sed -E -e 's/^@main$//' -e '/^#Preview/,/^}/d' \
    -e 's/^nonisolated (.*(class|struct|enum) )/\1/' "$file" > "$BUILD/src/$(basename "$file")"
done
xcrun swift build -c release --package-path "$ROOT/Textream/Vendor/TranscribeCpp" --scratch-path "$BUILD/transcribe" >&2
MODULES="$BUILD/transcribe/release"
xcrun swiftc -O -swift-version 5 -D TEXTREAM_REPLAY -target "$(uname -m)-apple-macos15.0" \
  -module-cache-path "$BUILD/modules" -I "$MODULES/Modules" -F "$MODULES" \
  "$BUILD"/src/*.swift "$ROOT/Tests/Replay/main.swift" \
  "$MODULES"/TranscribeCpp.build/*.o -framework CTranscribe -lc++ -lz \
  -framework Accelerate -framework Metal -framework MetalKit \
  -Xlinker -rpath -Xlinker "$MODULES" \
  -o "$BUILD/replay"
if [ "${1:-}" = --build-only ]; then cp "$BUILD/replay" "$2"; exit 0; fi
"$BUILD/replay" "$1" "$2" "$3" "${4:-zh-CN}" ${5:+"$5"}
