#!/bin/bash
# Offline preflight for an installed Apple toolchain. Does not sign or upload.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/preflight
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
parse() {
  local flag="$1"
  shift
  xcrun swiftc -frontend -parse -swift-version 6 -sdk "$sdk" \
    -target arm64-apple-ios18.0 -D "$flag" "$@"
}
parse LIFEOS_BASE_TARGET src/app/*.swift src/shared/*.swift
parse LIFEOS_FULL_TARGET src/app/*.swift src/shared/*.swift
parse LIFEOS_WIDGET_TARGET src/widget/*.swift src/shared/*.swift
xcrun --sdk iphoneos metal -mios-version-min=18.0 -c src/app/Stock.metal -o build/preflight/Stock.air
xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library \
  src/shared/Day.swift src/shared/SyncModels.swift src/app/Journal.swift src/app/ReceiptParser.swift scripts/JournalChecks.swift \
  -o build/preflight/journal-checks
build/preflight/journal-checks
