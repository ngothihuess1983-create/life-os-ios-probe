#!/usr/bin/env bash
set -euo pipefail

# Packages a built iOS .app into an unsigned or ad-hoc signed .ipa with explicit entitlements
# so AltStore Classic v2.3+ (AltSign) preserves App Groups and HealthKit during free re-signing.
#
# Usage:
#   ./scripts/package.sh <app_path> <output_ipa> <mode: unsigned|adhoc> [app_entitlements] [widget_entitlements]

APP_PATH="${1:?missing app_path}"
OUT_IPA="${2:?missing output_ipa}"
MODE="${3:?missing mode (unsigned|adhoc)}"
APP_ENTITLEMENTS="${4:-}"
WIDGET_ENTITLEMENTS="${5:-}"

if [ ! -d "$APP_PATH" ]; then
  echo "ERROR: .app bundle not found at $APP_PATH" >&2
  exit 1
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

mkdir -p "$WORK_DIR/Payload"
APP_NAME="$(basename "$APP_PATH")"
cp -R "$APP_PATH" "$WORK_DIR/Payload/$APP_NAME"
TARGET_APP="$WORK_DIR/Payload/$APP_NAME"

if [ "$MODE" = "adhoc" ]; then
  # 1. Sign embedded frameworks (if any) first.
  if [ -d "$TARGET_APP/Frameworks" ]; then
    find "$TARGET_APP/Frameworks" -maxdepth 1 \( -name "*.framework" -o -name "*.dylib" \) | while read -r fw; do
      echo "[codesign] framework: $fw"
      codesign --force --sign - "$fw"
    done
  fi

  # 2. Sign embedded PlugIns (.appex) BEFORE signing the main app bundle.
  if [ -d "$TARGET_APP/PlugIns" ]; then
    find "$TARGET_APP/PlugIns" -maxdepth 1 -name "*.appex" | while read -r ext; do
      echo "[codesign] appex: $ext"
      if [ -n "$WIDGET_ENTITLEMENTS" ] && [ -f "$WIDGET_ENTITLEMENTS" ]; then
        codesign --force --sign - --entitlements "$WIDGET_ENTITLEMENTS" "$ext"
      else
        codesign --force --sign - "$ext"
      fi
      echo "[verify] appex entitlements:"
      codesign -d --entitlements :- "$ext" || true
    done
  fi

  # 3. Sign main app bundle with its explicit entitlements.
  echo "[codesign] main app: $TARGET_APP"
  if [ -n "$APP_ENTITLEMENTS" ] && [ -f "$APP_ENTITLEMENTS" ]; then
    codesign --force --sign - --entitlements "$APP_ENTITLEMENTS" "$TARGET_APP"
  else
    codesign --force --sign - "$TARGET_APP"
  fi

  echo "[verify] main app entitlements:"
  codesign -d --entitlements :- "$TARGET_APP" || true
elif [ "$MODE" = "unsigned" ]; then
  echo "[package] raw unsigned mode (no codesign)"
else
  echo "ERROR: unknown mode '$MODE' (expected unsigned or adhoc)" >&2
  exit 1
fi

mkdir -p "$(dirname "$OUT_IPA")"
OUT_ABS="$(cd "$(dirname "$OUT_IPA")" && pwd)/$(basename "$OUT_IPA")"
(cd "$WORK_DIR" && zip -qr "$OUT_ABS" Payload)
echo "[done] wrote $OUT_ABS ($(wc -c < "$OUT_ABS" | tr -d ' ') bytes)"
