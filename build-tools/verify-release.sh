#!/bin/zsh
# Supply a trusted previous release bundle. Tests never launch or replace a user's app.
set -euo pipefail
cd "${0:A:h:h}"
previous="${1:?Pass the full path to the previous signed Now Playing.app}"
tmp=$(mktemp -d "$PWD/.build/release-check.XXXXXXXX")
mountpoint="$tmp/volume"
mkdir "$mountpoint" "$tmp/Applications" "$tmp/upgrade"
out="$PWD/dist"
app="$out/Now Playing.app"
dmg="$out/Now-Playing.dmg"
zip="$out/Now-Playing.zip"
team() {
  codesign -dvv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p'
}
codesign --verify --deep --strict --all-architectures "$previous"
expected=$(team "$previous")
[[ -n "$expected" && "$expected" != "not set" ]]
check_bundle() {
  local bundle="$1" exe="$1/Contents/MacOS/NowPlaying"
  codesign --verify --deep --strict --all-architectures "$bundle"
  [[ "$(team "$bundle")" == "$expected" ]]
  codesign -dvvv "$bundle" 2>&1 | grep 'flags=.*runtime'
  xcrun stapler validate "$bundle"
  spctl --assess -vv --type execute "$bundle"
  for cpu in arm64 x86_64; do lipo "$exe" -verify_arch "$cpu"; done
  cmp "$exe" "$app/Contents/MacOS/NowPlaying"
  cmp "$bundle/Contents/Info.plist" build-tools/Info.plist
  [[ -z "$(find "$bundle" \( -name Captions -o -iname '*.gguf' -o -name 'llama-*' \) -print)" ]]
  grep -aqF 'https://getnowplaying.vercel.app/' "$exe"
}
check_bundle "$app"
[[ ! -f "$out/Now-Playing-Caption-Trial.zip" ]]
hdiutil verify -quiet "$dmg"
codesign --verify --strict "$dmg"
[[ "$(team "$dmg")" == "$expected" ]]
xcrun stapler validate "$dmg"
spctl --assess -vv --type open --context context:primary-signature "$dmg"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mountpoint" "$dmg"
trap 'hdiutil detach "$mountpoint"' EXIT
[[ "$(readlink "$mountpoint/Applications")" == /Applications ]]
ditto "$mountpoint/Now Playing.app" "$tmp/Applications/Now Playing.app"
check_bundle "$tmp/Applications/Now Playing.app"
swiftc -module-cache-path .build/modules build-tools/VerifyUpdate.swift -o "$tmp/verify-update"
"$tmp/verify-update" "$previous"
unzip -tq "$zip"
ditto -xk "$zip" "$tmp/upgrade"
ditto "$previous" "$tmp/upgrade-from.app"
mv "$tmp/upgrade-from.app" "$tmp/previous.app"
mv "$tmp/upgrade/Now Playing.app" "$tmp/upgrade-from.app"
check_bundle "$tmp/upgrade-from.app"
echo "Validated fresh DMG copy and staged ZIP replacement with the prior release's identity and key."
