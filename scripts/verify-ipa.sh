#!/bin/bash
# Check a sideload IPA the way a sideloader will read it: the signature verifies, and the app and
# each extension carry the app-group entitlement (the sideloader remaps it; without it the widget
# and share extension can't see the app's data). Prints the signature and entitlements for the log.
#   scripts/verify-ipa.sh build/BitChord-<version>-<build>.ipa
set -euo pipefail
IPA=${1:?usage: verify-ipa.sh <ipa>}
[ -f "$IPA" ] || { echo "no IPA at $IPA" >&2; exit 1; }

DIR=$(mktemp -d)
trap 'rm -rf "$DIR"' EXIT
ditto -x -k "$IPA" "$DIR"
APP="$DIR/Payload/BitChord.app"
[ -d "$APP" ] || { echo "$IPA has no Payload/BitChord.app" >&2; exit 1; }
if ! plutil -extract UILaunchScreen xml1 -expect dictionary -o /dev/null "$APP/Info.plist"; then
  echo "$APP lacks a UILaunchScreen dictionary" >&2
  exit 1
fi

# --deep covers the extensions and frameworks; --strict rejects a bundle changed after signing.
codesign --verify --deep --strict --verbose=2 "$APP"
APP_GROUPS_KEY='com\.apple\.security\.application-groups'
NATIVE_GROUP='group.com.music.bitchord'

has_group() {
  grep -Fxq $'\t<string>'"$2"'</string>' <<<"$1"
}

# Match SharedConstants: check signer metadata first, then fall back to the native group.
remapped_group() {
  local info=$1 signed_groups=$2 group index=0
  while group=$(plutil -extract "ALTAppGroups.$index" raw -expect string -o - "$info" 2>/dev/null); do
    if [[ "$group" == "$NATIVE_GROUP."* ]] && has_group "$signed_groups" "$group"; then
      printf '%s\n' "$group"
      return 0
    fi
    index=$((index + 1))
  done
  return 1
}

VERSION=$(plutil -extract CFBundleShortVersionString raw -o - "$APP/Info.plist")
BUILD=$(plutil -extract CFBundleVersion raw -o - "$APP/Info.plist")
echo "Checking BitChord $VERSION ($BUILD)"
APP_GROUP=""
for b in "$APP" "$APP/PlugIns/BitChordWidgetExtension.appex" "$APP/PlugIns/BitChordShareExtension.appex"; do
  [ -d "$b" ] || { echo "Missing bundle: $b" >&2; exit 1; }
  if [[ $(plutil -extract CFBundleShortVersionString raw -o - "$b/Info.plist") != "$VERSION" ||
        $(plutil -extract CFBundleVersion raw -o - "$b/Info.plist") != "$BUILD" ]]; then
    echo "Version mismatch in $(basename "$b")" >&2
    exit 1
  fi
  echo "== $(basename "$b")"
  codesign -dv "$b" 2>&1 | grep -E '^(Identifier|Signature|Format)=' || true
  ENT=$(codesign -d --entitlements :- "$b" 2>/dev/null)
  echo "$ENT"
  GROUPS_XML=$(plutil -extract "$APP_GROUPS_KEY" xml1 -expect array -o - - <<<"$ENT")
  SELECTED_GROUP=$(remapped_group "$b/Info.plist" "$GROUPS_XML" || remapped_group "$APP/Info.plist" "$GROUPS_XML" || true)
  if [ -z "$SELECTED_GROUP" ] && has_group "$GROUPS_XML" "$NATIVE_GROUP"; then
    SELECTED_GROUP=$NATIVE_GROUP
  fi
  [ -n "$SELECTED_GROUP" ] || { echo "$(basename "$b") lacks a usable BitChord App Group" >&2; exit 1; }
  if [ "$b" = "$APP" ]; then
    APP_GROUP=$SELECTED_GROUP
  elif [ "$SELECTED_GROUP" != "$APP_GROUP" ]; then
    echo "$(basename "$b") and the app select different App Groups" >&2
    exit 1
  fi
done
