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
    src/app/Domain/*|src/app/Ledger/*|src/app/Import/*|src/app/AI/*|src/app/ReceiptParser.swift|src/app/SleepProbe.swift) core+=("$file") ;;
  esac
done < <(find src/app -type f -name '*.swift' -print0)
shared=()
while IFS= read -r -d '' file; do
  shared+=("$file")
done < <(find src/shared -type f -name '*.swift' -print0)
widget=()
while IFS= read -r -d '' file; do
  widget+=("$file")
done < <(find src/widget -type f -name '*.swift' -print0)
if (( ${#app[@]} == 0 || ${#core[@]} == 0 || ${#shared[@]} == 0 || ${#widget[@]} == 0 )); then
  echo "apple-check: missing Swift sources under src/" >&2
  exit 1
fi
parse LIFEOS_BASE_TARGET "${app[@]}" "${shared[@]}"
parse LIFEOS_FULL_TARGET "${app[@]}" "${shared[@]}"
parse LIFEOS_WIDGET_TARGET "${widget[@]}" "${shared[@]}"
xcrun --sdk iphoneos metal -mios-version-min=18.0 -c src/app/Stock.metal -o build/preflight/Stock.air
xcrun --sdk iphoneos metallib build/preflight/Stock.air -o build/preflight/Stock.metallib
xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library \
  -target "$(uname -m)-apple-macos15.0" \
  src/shared/Day.swift src/shared/SyncModels.swift src/app/Journal.swift "${core[@]}" scripts/JournalChecks.swift \
  -o build/preflight/journal-checks
build/preflight/journal-checks
