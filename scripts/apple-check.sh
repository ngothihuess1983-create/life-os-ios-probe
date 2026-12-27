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
app=()
core=()
while IFS= read -r -d '' file; do
  app+=("$file")
  case "$file" in
    src/app/Domain/*|src/app/Ledger/*) core+=("$file") ;;
  esac
done < <(find src/app -type f -name '*.swift' -print0)
parse LIFEOS_BASE_TARGET "${app[@]}" src/shared/*.swift
parse LIFEOS_FULL_TARGET "${app[@]}" src/shared/*.swift
parse LIFEOS_WIDGET_TARGET src/widget/*.swift src/shared/*.swift
xcrun --sdk iphoneos metal -mios-version-min=18.0 -c src/app/Stock.metal -o build/preflight/Stock.air
xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library \
  src/shared/Day.swift src/shared/SyncModels.swift src/app/Journal.swift src/app/ReceiptParser.swift "${core[@]}" scripts/JournalChecks.swift \
  -o build/preflight/journal-checks
build/preflight/journal-checks
