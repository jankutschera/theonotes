#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

# Headless rehearsal of an in-app update: an older copy of a built Release app updates itself to a newer one
# through Sparkle's own installer, driven by Sparkle's command line tool, from a feed served on 127.0.0.1.
# No app is launched, no window opens, nothing touches /Applications. The copies get their own bundle id and a
# throwaway signing key made here; the release key in the keychain is not read.
#
#   scripts/tests/rehearse_update.sh "<Release build of Theo Notes.app>" <Sparkle source checkout at the pinned tag>
#
# SIGN_IDENTITY: codesign identity for the copies (default "-", ad hoc).
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
[ $# -eq 2 ] || { sed -n '5,12p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 2; }
base="$1" sparkle="$(cd "$2" && pwd)"
identity="${SIGN_IDENTITY:--}"
id="com.truebrewbirdie.theonotes.sparkletest"
port="${PORT:-8765}"
work="$(mktemp -d "${TMPDIR:-/tmp}/theonotes-update.XXXXXX")"
work="$(cd "$work" && pwd -P)"
server=""
cleanup() {
  [ -z "$server" ] || kill "$server" 2>/dev/null || true
  defaults delete "$id" >/dev/null 2>&1 || true
  rm -rf "$work" "$HOME/Library/Caches/$id"
}
trap cleanup EXIT
fail() { echo "FAIL: $*" >&2; [ -f "$work/cli.log" ] && tail -30 "$work/cli.log" >&2; exit 1; }

echo "build Sparkle's command line tool and signer"
for scheme in sparkle-cli sign_update; do
  xcodebuild -project "$sparkle/Sparkle.xcodeproj" -scheme "$scheme" -configuration Release \
    -derivedDataPath "$work/dd" CODE_SIGN_IDENTITY=- build > "$work/build-$scheme.log" 2>&1 \
    || { tail -30 "$work/build-$scheme.log"; fail "could not build $scheme"; }
done
cli="$work/dd/Build/Products/Release/sparkle.app/Contents/MacOS/sparkle"
sign="$work/dd/Build/Products/Release/sign_update"

cat > "$work/key.swift" <<'SWIFT'
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.base64EncodedString().write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
print(key.publicKey.rawRepresentation.base64EncodedString())
SWIFT
public="$(swift "$work/key.swift" "$work/throwaway.key")"

make_copy() { # <dir> <version> <build>
  mkdir -p "$1"
  ditto "$base" "$1/Theo Notes.app"
  local plist="$1/Theo Notes.app/Contents/Info.plist"
  rm -rf "$1/Theo Notes.app/Contents/PlugIns" "$1/Theo Notes.app/Contents/embedded.provisionprofile"
  plutil -replace CFBundleIdentifier -string "$id" "$plist"
  plutil -replace CFBundleShortVersionString -string "$2" "$plist"
  plutil -replace CFBundleVersion -string "$3" "$plist"
  plutil -replace SUPublicEDKey -string "$public" "$plist"
  plutil -replace SUFeedURL -string "http://127.0.0.1:$port/appcast.xml" "$plist"
  codesign --force --options runtime --timestamp=none --sign "$identity" "$1/Theo Notes.app" 2>/dev/null
}
version_at() { plutil -extract CFBundleShortVersionString raw -o - "$1/Theo Notes.app/Contents/Info.plist"; }

next="${NEXT_VERSION:-1.3.0}"
make_copy "$work/new" "$next" 9001
mkdir -p "$work/feed" "$work/image"
ditto "$work/new/Theo Notes.app" "$work/image/Theo Notes.app"
ln -s /Applications "$work/image/Applications"
dmg="$work/feed/Theo-Notes-$next.dmg"
hdiutil create -quiet -volname "Theo Notes" -srcfolder "$work/image" -fs HFS+ -format UDZO "$dmg"

publish() { # signs the DMG, writes the feed for it and signs the feed
  local signature
  signature="$("$sign" --ed-key-file "$work/throwaway.key" "$dmg")"
  python3 -I "$root/scripts/release/appcast.py" write --app "$work/new/Theo Notes.app" --dmg "$dmg" \
    --signature "$signature" --out "$work/feed/appcast.xml" >/dev/null
  sed -i '' "s|https://download.theonotes.app/|http://127.0.0.1:$port/|" "$work/feed/appcast.xml"
  "$sign" --ed-key-file "$work/throwaway.key" "$work/feed/appcast.xml"
}
update() { # <dir of the old copy>; sets $rc
  rm -rf "$HOME/Library/Caches/$id"
  defaults delete "$id" >/dev/null 2>&1 || true
  rc=0
  "$cli" "$1/Theo Notes.app" --check-immediately --grant-automatic-checks --verbose \
    --user-agent-name theonotes-rehearsal > "$work/cli.log" 2>&1 || rc=$?
}

python3 -I -m http.server "$port" --bind 127.0.0.1 --directory "$work/feed" > "$work/server.log" 2>&1 &
server=$!
curl -s --retry 20 --retry-connrefused --retry-delay 1 -o /dev/null "http://127.0.0.1:$port/" || fail "no local server"

publish
cp "$work/feed/appcast.xml" "$work/appcast.good"
cp "$dmg" "$work/dmg.good"

make_copy "$work/tampered-dmg" 1.2.9 9000
printf 'x' | dd of="$dmg" bs=1 seek=100000 conv=notrunc 2>/dev/null
update "$work/tampered-dmg"
[ "$(version_at "$work/tampered-dmg")" = 1.2.9 ] || fail "a changed DMG was installed"
[ "$rc" -ne 0 ] || fail "a changed DMG should end with an error"
grep -q "Theo-Notes-$next.dmg" "$work/server.log" || fail "the changed DMG was never downloaded: the case proves nothing"
echo "ok  a DMG changed after signing is refused (exit $rc)"
cp "$work/dmg.good" "$dmg"

make_copy "$work/tampered-feed" 1.2.9 9000
sed -i '' 's|<li>|<li>Changed. |' "$work/feed/appcast.xml"
: > "$work/server.log"
update "$work/tampered-feed"
[ "$(version_at "$work/tampered-feed")" = 1.2.9 ] || fail "an update from a changed feed was installed"
grep -q "Theo-Notes-$next.dmg" "$work/server.log" && fail "a changed feed led to a download"
echo "ok  a feed changed after signing leads to no download (exit $rc)"
cp "$work/appcast.good" "$work/feed/appcast.xml"

# Sparkle's default would accept the same feed once signing has failed for 20 days; the app sets that to never.
make_copy "$work/expired-feed" 1.2.9 9000
sed -i '' 's|<li>|<li>Changed. |' "$work/feed/appcast.xml"
: > "$work/server.log"
cli_id="$(plutil -extract CFBundleIdentifier raw -o - "$work/dd/Build/Products/Release/sparkle.app/Contents/Info.plist")"
defaults write "$cli_id" "SUInitialFailedFeedSigningValidationDate_$id" -date "2000-01-01T00:00:00Z"
update "$work/expired-feed"
defaults delete "$cli_id" "SUInitialFailedFeedSigningValidationDate_$id" >/dev/null 2>&1 || true
[ "$(version_at "$work/expired-feed")" = 1.2.9 ] || fail "a long-failing feed was accepted"
grep -q "Theo-Notes-$next.dmg" "$work/server.log" && fail "a long-failing feed led to a download"
echo "ok  a changed feed is still refused after years of failures (exit $rc)"
cp "$work/appcast.good" "$work/feed/appcast.xml"

make_copy "$work/old" 1.2.9 9000
update "$work/old"
# The installer finishes in its own process.
for _ in $(seq 60); do [ "$(version_at "$work/old" 2>/dev/null)" = "$next" ] && break; perl -e 'select(undef,undef,undef,0.5)'; done
[ "$rc" -eq 0 ] || fail "update ended with exit $rc"
[ "$(version_at "$work/old")" = "$next" ] || fail "the old copy is still $(version_at "$work/old")"
codesign --verify --deep --strict "$work/old/Theo Notes.app" || fail "the updated bundle's signature is broken"
cmp -s "$work/old/Theo Notes.app/Contents/Helpers/theonotes" "$work/new/Theo Notes.app/Contents/Helpers/theonotes" \
  || fail "the helper inside the app is not the new one"
[ -f "$work/old/Theo Notes.app/Contents/Resources/release-notes/$next.md" ] || fail "no release notes in the updated app"
"$work/old/Theo Notes.app/Contents/Helpers/theonotes" --help >/dev/null || fail "the updated helper does not run"
echo "ok  1.2.9 updated itself to $next in a temporary folder; signature, helper and release notes are intact"
