#!/bin/zsh
# Keep Sparkle's ZIP independent of the first-install disk image.
set -euo pipefail
bundle="$1"
output="$2"
identity="${SIGN_IDENTITY:--}"
staging=$(mktemp -d "${output:h}/installer.XXXXXXXX")
ditto "$bundle" "$staging/Now Playing.app"
ln -s /Applications "$staging/Applications"
hdiutil create -quiet -fs HFS+ -format UDZO -volname "Now Playing — Drag to Applications" \
  -srcfolder "$staging" "$output"
if [[ "$identity" != - ]]; then
  codesign --sign "$identity" --timestamp "$output"
  codesign --verify --strict "$output"
fi
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  xcrun notarytool submit "$output" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$output"
  xcrun stapler validate "$output"
fi
hdiutil verify -quiet "$output"
