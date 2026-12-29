#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
mkdir -p .build/modules .build/App.iconset dist
export CLANG_MODULE_CACHE_PATH="$PWD/.build/modules"
app="$PWD/dist/Now Playing.app"
archive="$PWD/dist/Now-Playing.zip"
identity="${SIGN_IDENTITY:--}"
if [[ -n "${NOTARY_PROFILE:-}" && $identity == - ]]; then
  echo 'Set SIGN_IDENTITY to a Developer ID Application identity before notarizing.' >&2
  exit 1
fi
swiftc menubar/Artwork.swift build-tools/Icon.swift -o .build/icon
.build/icon assets/Sorbet.png .build/Icon.png
for side in 16 32 128 256 512; do
  for factor in 1 2; do
    suffix=""
    if [[ $factor == 2 ]]; then suffix="@2x"; fi
    sips -Z $((side * factor)) .build/Icon.png --out ".build/App.iconset/icon_${side}x${side}${suffix}.png" >/dev/null
  done
done
iconutil -c icns .build/App.iconset -o .build/AppIcon.icns
for arch in arm64 x86_64; do
  swiftc -O -target "$arch-apple-macosx13.0" menubar/*.swift -o ".build/NowPlaying-$arch"
done
stage=$(mktemp -d "$PWD/.build/bundle.XXXXXXXX")
bundle="$stage/Now Playing.app"
mkdir -p "$bundle/Contents/"{MacOS,Resources}
lipo -create .build/NowPlaying-{arm64,x86_64} -output "$bundle/Contents/MacOS/NowPlaying"
cp build-tools/Info.plist "$bundle/Contents/Info.plist"
resources="$bundle/Contents/Resources"
cp .build/AppIcon.icns LICENSE "$resources/"
sips -Z 512 assets/Sorbet.png --out "$resources/Sorbet.png" >/dev/null
sips -Z 20 assets/Sorbet.png --out "$resources/SorbetMenu.png" >/dev/null
sips -Z 40 assets/Sorbet.png --out "$resources/SorbetMenu@2x.png" >/dev/null
flags=()
if [[ $identity != - ]]; then flags+=(--timestamp); fi
codesign --force --options runtime --sign "$identity" --entitlements build-tools/Entitlements.plist "${flags[@]}" "$bundle"
codesign --verify --strict --verbose=2 "$bundle"
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  ditto -c -k --keepParent "$bundle" "$stage/submit.zip"
  xcrun notarytool submit "$stage/submit.zip" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$bundle"
  xcrun stapler validate "$bundle"
fi
ditto -c -k --keepParent "$bundle" "$stage/Now-Playing.zip"
if [[ -d "$app" ]]; then mv "$app" "$stage/previous.app"; fi
mv "$bundle" "$app"
mv "$stage/Now-Playing.zip" "$archive"
echo "Built $app and $archive"
if [[ $identity == - ]]; then echo 'Local ad hoc signature only. Not notarized.'; fi
