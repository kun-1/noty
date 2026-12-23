#!/bin/bash
# Focused range, Markdown, task, selection, and IME-defer checks for the native editor.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SDK="$(xcrun --show-sdk-path --sdk macosx)"
OUT="$(mktemp -d "${TMPDIR:-/tmp}/noty-editor-tests.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT

APP_SOURCES=()
for SOURCE_FILE in "$ROOT"/Sources/*.swift; do
    [ "$(basename "$SOURCE_FILE")" = "Main.swift" ] || APP_SOURCES+=("$SOURCE_FILE")
done
while IFS= read -r -d '' SOURCE_FILE; do
    APP_SOURCES+=("$SOURCE_FILE")
done < <(find "$ROOT/Vendor/SwiftMarkdownEngine/Sources/MarkdownEngine" -name '*.swift' -print0 | sort -z)

# Tests only ever run on the machine that built them, so one native slice is
# enough — a universal test binary doubles the compile for a slice nobody runs.
swiftc -parse-as-library -swift-version 5 \
    -target "$(uname -m)-apple-macosx15.0" \
    -sdk "$SDK" \
    "${APP_SOURCES[@]}" \
    "$ROOT/Tests/LocalizationTests.swift" \
    "$ROOT/Tests/NoteImageTests.swift" \
    "$ROOT/Tests/NotePreviewTests.swift" \
    "$ROOT/Tests/StickyLayoutTests.swift" \
    "$ROOT/Tests/ClipperTests.swift" \
    "$ROOT/Tests/StorageTests.swift" \
    "$ROOT/Tests/SearchTests.swift" \
    "$ROOT/Tests/CodeAndListTests.swift" \
    "$ROOT/Tests/EditorStyleEngineTests.swift" \
    -o "$OUT/EditorStyleEngineTests"

"$OUT/EditorStyleEngineTests"
