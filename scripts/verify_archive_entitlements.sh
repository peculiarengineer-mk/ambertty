#!/bin/bash
# Usage: scripts/verify_archive_entitlements.sh <path-to-.xcarchive-or-.app>
# Verifies that a signed TermApp .xcarchive or .app bundle (and embedded TermAppWidgets.appex)
# embeds all required CloudKit, App Group, and Keychain entitlements before distribution.
set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: $0 <path-to-TermApp.xcarchive-or-TermApp.app>" >&2
  exit 2
fi

INPUT_PATH="$1"
if [ ! -e "$INPUT_PATH" ]; then
  echo "FAIL: Path does not exist: $INPUT_PATH" >&2
  exit 1
fi

APP_PATH=""
case "$INPUT_PATH" in
  *.xcarchive|*.xcarchive/)
    ARCHIVE_ROOT="${INPUT_PATH%/}"
    if [ -d "$ARCHIVE_ROOT/Products/Applications/TermApp.app" ]; then
      APP_PATH="$ARCHIVE_ROOT/Products/Applications/TermApp.app"
    else
      FIRST_APP="$(find "$ARCHIVE_ROOT/Products/Applications" -maxdepth 1 -name "*.app" -print -quit 2>/dev/null || true)"
      if [ -n "$FIRST_APP" ]; then
        APP_PATH="$FIRST_APP"
      else
        echo "FAIL: No .app bundle found inside $ARCHIVE_ROOT/Products/Applications" >&2
        exit 1
      fi
    fi
    ;;
  *.app|*.app/)
    APP_PATH="${INPUT_PATH%/}"
    ;;
  *)
    APP_PATH="$INPUT_PATH"
    ;;
esac

extract_entitlements_xml() {
  local target="$1"
  local xml_out
  if ! xml_out="$(codesign -d --entitlements - --xml "$target" 2>/dev/null)"; then
    echo "FAIL: '$target' is not code-signed or entitlements could not be read." >&2
    return 1
  fi
  if [ -z "$xml_out" ]; then
    echo "FAIL: '$target' has an empty entitlements blob (likely built with CODE_SIGNING_ALLOWED=NO or stripped entitlements)." >&2
    return 1
  fi
  printf '%s' "$xml_out"
}

verify_bundle_entitlements() {
  local target="$1"
  local mode="$2"
  local xml_data
  xml_data="$(extract_entitlements_xml "$target")" || return 1

  ENTITLEMENTS_XML="$xml_data" /usr/bin/python3 - "$target" "$mode" <<'PY'
import os
import plistlib
import sys

target = sys.argv[1]
mode = sys.argv[2]
raw_xml = os.environ.get("ENTITLEMENTS_XML", "").encode("utf-8")

try:
    plist = plistlib.loads(raw_xml)
except Exception as exc:
    print(f"FAIL: Could not parse XML entitlements for {target}: {exc}", file=sys.stderr)
    sys.exit(1)

if not isinstance(plist, dict):
    print(f"FAIL: Entitlements root for {target} is not a dictionary.", file=sys.stderr)
    sys.exit(1)

errors = []

def require_non_empty_string_list(key, expected_value=None, case_insensitive=False):
    val = plist.get(key)
    if not isinstance(val, list) or not val or not all(isinstance(x, str) and x.strip() for x in val):
        errors.append(f"missing or empty array key '{key}'")
        return
    if expected_value is not None:
        if case_insensitive:
            matched = any(x.lower() == expected_value.lower() for x in val)
        else:
            matched = expected_value in val
        if not matched:
            errors.append(f"key '{key}' does not contain '{expected_value}' (found {val!r})")

if mode == "app":
    require_non_empty_string_list(
        "com.apple.developer.icloud-container-identifiers",
        expected_value="iCloud.com.peculiarengineer.termapp",
    )
    require_non_empty_string_list(
        "com.apple.developer.icloud-services",
        expected_value="CloudKit",
        case_insensitive=True,
    )
    require_non_empty_string_list(
        "com.apple.security.application-groups",
        expected_value="group.com.peculiarengineer.termapp",
    )
    require_non_empty_string_list("keychain-access-groups")
elif mode == "widget":
    require_non_empty_string_list(
        "com.apple.security.application-groups",
        expected_value="group.com.peculiarengineer.termapp",
    )
else:
    print(f"FAIL: Unknown verification mode '{mode}'", file=sys.stderr)
    sys.exit(2)

if errors:
    print(f"FAIL: Entitlement check failed for {target}:", file=sys.stderr)
    for err in errors:
        print(f"  - {err}", file=sys.stderr)
    sys.exit(1)

print(f"PASS: Verified required {mode} entitlements on {target}")
PY
}

STATUS=0
if ! verify_bundle_entitlements "$APP_PATH" "app"; then
  STATUS=1
fi

WIDGET_PATH=""
if [ -d "$APP_PATH/PlugIns/TermAppWidgets.appex" ]; then
  WIDGET_PATH="$APP_PATH/PlugIns/TermAppWidgets.appex"
elif [ -d "$APP_PATH/Contents/PlugIns/TermAppWidgets.appex" ]; then
  WIDGET_PATH="$APP_PATH/Contents/PlugIns/TermAppWidgets.appex"
fi

if [ -n "$WIDGET_PATH" ]; then
  if ! verify_bundle_entitlements "$WIDGET_PATH" "widget"; then
    STATUS=1
  fi
elif [[ "$INPUT_PATH" == *.xcarchive* ]]; then
  echo "FAIL: Embedded widget extension TermAppWidgets.appex not found in $APP_PATH" >&2
  STATUS=1
fi

exit "$STATUS"
