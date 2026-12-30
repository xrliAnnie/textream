#!/bin/bash
# Plays recorded audio through the app's own recognizer and tracker. The test
# program contains no way to open the microphone, is checked for that before it
# runs, and runs without microphone or network access.
# usage: Tests/run-replay.sh <model.gguf> <script.txt> <audio.wav> [locale] [snapshot folder]
#        Tests/run-replay.sh --check        (starting and restarting; no model needed)
#        Tests/run-replay.sh --build-only   (compile and inspect, run nothing)
# TEXTREAM_REPLAY_SKIP_BUILD=1 reuses the program from the previous call.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="${TEXTREAM_TEST_BUILD_DIR:-$ROOT/Textream/build/replay}"
mkdir -p "$BUILD/src"
MODULES="$BUILD/transcribe/release"
if [ -z "${TEXTREAM_REPLAY_SKIP_BUILD:-}" ]; then
# Compile the production files with a test entry point. The copies differ only
# in what the command line tools cannot compile: the @main marker, Xcode
# previews, and type-level `nonisolated` (a no-op without default isolation).
rm -f "$BUILD"/src/*.swift
for file in "$ROOT"/Textream/Textream/*.swift; do
  sed -E -e 's/^@main$//' -e '/^#Preview/,/^}/d' \
    -e 's/^nonisolated (.*(class|struct|enum) )/\1/' "$file" > "$BUILD/src/$(basename "$file")"
done
xcrun swift build -c release --package-path "$ROOT/Textream/Vendor/TranscribeCpp" --scratch-path "$BUILD/transcribe" >&2
# Xcode and the command line tools lay out the built library differently.
if [ -f "$MODULES/TranscribeCpp.o" ]; then LIBRARY=("$MODULES/TranscribeCpp.o"); else LIBRARY=("$MODULES"/TranscribeCpp.build/*.o); fi
xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos15.0" \
  -module-cache-path "$BUILD/modules" -I "$MODULES" -I "$MODULES/Modules" -F "$MODULES" \
  "$BUILD"/src/*.swift "$ROOT"/Tests/Replay/*.swift \
  "${LIBRARY[@]}" -framework CTranscribe -lc++ -lz \
  -framework Accelerate -framework Metal -framework MetalKit \
  -Xlinker -rpath -Xlinker "$MODULES" \
  -o "$BUILD/replay"
fi
"$ROOT/Tests/check-no-microphone.sh" "$MODULES/CTranscribe.framework/CTranscribe"
if [ "${1:-}" = --build-only ]; then "$ROOT/Tests/check-no-microphone.sh" "$BUILD/replay"; echo "$BUILD/replay"; exit 0; fi

# A home folder of its own, so the reader's settings and models stay untouched.
export CFFIXED_USER_HOME="$BUILD/home"
if [ "${1:-}" = --check ]; then exec "$ROOT/Tests/run-isolated.sh" "$BUILD/replay" --check; fi
MODELS="$CFFIXED_USER_HOME/Library/Application Support/Textream/Models"
mkdir -p "$MODELS"
ln -sf "$(cd "$(dirname "$1")" && pwd)/$(basename "$1")" "$MODELS/"
"$ROOT/Tests/run-isolated.sh" "$BUILD/replay" "$(basename "$1")" "$2" "$3" "${4:-zh-CN}" ${5:+"$5"}
