#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/textream-chinese.XXXXXX")"
trap 'rm -rf "$TEST_DIR"' EXIT
xcrun swiftc -O -swift-version 5 \
  "$ROOT/Textream/Textream/SpeechTextAlignment.swift" \
  "$ROOT/Textream/Textream/ChineseReadingTracker.swift" \
  "$ROOT/Tests/ChineseReading/main.swift" \
  -o "$TEST_DIR/chinese-reading-tests"
"$ROOT/Tests/run-isolated.sh" "$TEST_DIR/chinese-reading-tests"
