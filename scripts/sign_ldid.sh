#!/usr/bin/env bash
# Fake-sign an IPA with ldid so it carries the App Group entitlement.
#
# Why ldid: the shipped IPA is unsigned, so it has no entitlements to inherit.
# ldid writes a signature from the XML we pass with -S, and the sandbox hands
# out App Group access based on that string. No certificate, no profile, no App
# ID registration, and the bundle identifier stays exactly as built.
#
# Usage:
#   scripts/sign_ldid.sh <path/to.ipa | path/to/Payload> [APP_GROUP]
#
# The App Group defaults to group.mumu.wqmanager. Any string works for a
# fake-signed install; keep the real one so the recycle bin and the share inbox
# keep using the same container as the shipping build.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INPUT="${1:-}"
GROUP="${2:-group.mumu.wqmanager}"

if [[ -z "$INPUT" ]]; then
  echo "usage: scripts/sign_ldid.sh <ipa|Payload dir> [app group]" >&2
  exit 2
fi

command -v ldid >/dev/null || { echo "ldid not found (brew install ldid)" >&2; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/wqm-ldid.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

if [[ -d "$INPUT" ]]; then
  cp -R "$INPUT" "$WORK/Payload"
else
  INPUT="$(cd "$(dirname "$INPUT")" && pwd)/$(basename "$INPUT")"
  ( cd "$WORK" && unzip -q "$INPUT" )
fi

APP="$(/usr/bin/find "$WORK/Payload" -maxdepth 1 -name '*.app' -print -quit)"
[[ -n "$APP" ]] || { echo "no .app inside $INPUT" >&2; exit 1; }

NAME="$(basename "$APP" .app)"
EXEC="$APP/$NAME"

write_entitlements() {
  local source="$1" destination="$2" executable="$3"
  if [[ ! -f "$source" ]]; then
    echo "declared entitlements file not found: $source" >&2
    exit 1
  fi
  if [[ -f "$source" ]]; then
    sed "s|group\\.mumu\\.wqmanager|$GROUP|g" "$source" > "$destination"
  else
    cat > "$destination" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.security.application-groups</key>
	<array>
		<string>$GROUP</string>
	</array>
</dict>
</plist>
PLIST
  fi

  ldid -S"$destination" "$executable"
  # Verify every entitlement key we meant to sign actually landed in the
  # signature, including the exact App Group value. Grepping for the key
  # name alone would pass with the wrong group or a dropped extra key.
  local signed="$WORK/signed-entitlements.plist"
  ldid -e "$executable" > "$signed"
  python3 - "$destination" "$signed" "$GROUP" "$executable" <<'PYEOF'
import plistlib, sys
with open(sys.argv[1], 'rb') as f: want = plistlib.load(f)
with open(sys.argv[2], 'rb') as f: got = plistlib.load(f)
missing = [k for k in want if k not in got]
groups = got.get('com.apple.security.application-groups') or []
if missing or sys.argv[3] not in groups:
    print(f"entitlement verification failed for {sys.argv[4]}: "
          f"missing keys={missing} groups={groups}", file=sys.stderr)
    sys.exit(1)
print(f"    verified entitlements {sorted(got)} groups={groups}")
PYEOF
}

echo "==> app group: $GROUP"

# Extensions first: the app's signature seals them.
while IFS= read -r -d '' EXT; do
  EXT_EXEC="$EXT/$(basename "$EXT" .appex)"
  [[ -f "$EXT_EXEC" ]] || continue
  EXT_NAME="$(basename "$EXT" | sed 's/\.appex$//')"
  EXT_SOURCE="$ROOT/WQManager/$EXT_NAME/$EXT_NAME.entitlements"
  write_entitlements "$EXT_SOURCE" "$WORK/extension-entitlements.plist" "$EXT_EXEC"
  echo "    signed $(basename "$EXT")"
done < <(/usr/bin/find "$APP/PlugIns" -maxdepth 1 -name '*.appex' -print0 2>/dev/null)

write_entitlements "$ROOT/WQManager/WQManager/WQManager.entitlements" "$WORK/app-entitlements.plist" "$EXEC"
echo "    signed $NAME"

MARKETING="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Info.plist")"
OUTPUT="$ROOT/dist/WQManager-${MARKETING}.ipa"

rm -f "$OUTPUT"
( cd "$WORK" && zip -qry "$OUTPUT" Payload )

shasum -a 256 "$OUTPUT" | awk '{print $1}' > "$OUTPUT.sha256"
echo "==> wrote ${OUTPUT#$ROOT/} ($(stat -f%z "$OUTPUT") bytes)"
cat "$OUTPUT.sha256"
