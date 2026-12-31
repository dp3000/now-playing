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
localAI=""
if [[ "${LOCAL_AI:-0}" == 1 ]]; then
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    echo 'Experimental local AI builds are not enabled for release/notarization.' >&2
    exit 1
  fi
  localAI=$(./build-tools/local-ai.sh)
fi
sparkle=$(./build-tools/sparkle.sh)
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  account=$(plutil -extract CFBundleIdentifier raw build-tools/Info.plist)
  version=$(plutil -extract CFBundleShortVersionString raw build-tools/Info.plist)
  publicKey=$("$sparkle/bin/generate_keys" --account "$account" -p)
  if [[ "$publicKey" != "$(plutil -extract SUPublicEDKey raw build-tools/Info.plist)" ]]; then
    echo "The Sparkle key for $account does not match Info.plist." >&2
    exit 1
  fi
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
  swiftc -O -target "$arch-apple-macosx13.0" -F "$sparkle" -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    menubar/*.swift -o ".build/NowPlaying-$arch"
done
stage=$(mktemp -d "$PWD/.build/bundle.XXXXXXXX")
bundle="$stage/Now Playing.app"
mkdir -p "$bundle/Contents/"{MacOS,Resources,Frameworks}
lipo -create .build/NowPlaying-{arm64,x86_64} -output "$bundle/Contents/MacOS/NowPlaying"
cp build-tools/Info.plist "$bundle/Contents/Info.plist"
resources="$bundle/Contents/Resources"
cp .build/AppIcon.icns assets/SorbetRecord.png LICENSE "$resources/"
cp "$sparkle/LICENSE" "$resources/Sparkle-LICENSE"
if [[ -n "$localAI" ]]; then
  cp "$localAI/build/now-playing-infer" "$bundle/Contents/MacOS/"
  cp "$localAI/SmolLM2-135M-Instruct-Q4_0.gguf" "$localAI/"{SmolLM2-LICENSE,llama.cpp-LICENSE} "$resources/"
  cp build-tools/local-ai/NOTICE.txt "$resources/LocalAI-NOTICE.txt"
fi
sips -Z 512 assets/Sorbet.png --out "$resources/Sorbet.png" >/dev/null
sips -Z 20 assets/Sorbet.png --out "$resources/SorbetMenu.png" >/dev/null
sips -Z 40 assets/Sorbet.png --out "$resources/SorbetMenu@2x.png" >/dev/null
# Preserve the framework's symlinks. The app is not sandboxed and needs neither XPC service.
framework="$bundle/Contents/Frameworks/Sparkle.framework"
tar -C "$sparkle" --exclude=XPCServices --exclude=Headers --exclude=PrivateHeaders --exclude=Modules \
  -cf - Sparkle.framework | tar -C "$bundle/Contents/Frameworks" -xf -
flags=(--force --sign "$identity")
if [[ $identity != - ]]; then flags+=(--options runtime --timestamp); fi
for component in "$framework"/Versions/B/{Autoupdate,Updater.app} "$framework"; do
  codesign "${flags[@]}" "$component"
done
if [[ -n "$localAI" ]]; then
  codesign "${flags[@]}" "$bundle/Contents/MacOS/now-playing-infer"
fi
codesign "${flags[@]}" --entitlements build-tools/Entitlements.plist "$bundle"
codesign --verify --deep --strict --all-architectures --verbose=2 "$bundle"
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  ditto -c -k --keepParent "$bundle" "$stage/submit.zip"
  xcrun notarytool submit "$stage/submit.zip" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$bundle"
  xcrun stapler validate "$bundle"
fi
mkdir "$stage/feed"
ditto -c -k --keepParent "$bundle" "$stage/feed/Now-Playing.zip"
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  releases=https://github.com/dp3000/now-playing/releases
  "$sparkle/bin/generate_appcast" --account "$account" --maximum-deltas 0 \
    --download-url-prefix "$releases/download/v$version/" --full-release-notes-url "$releases/tag/v$version" \
    "$stage/feed"
  feed="$stage/feed/appcast.xml"
  "$sparkle/bin/sign_update" --account "$account" --verify "$feed"
  signature=$(xmllint --xpath 'string(/rss/channel/item/enclosure/@*[local-name()="edSignature"])' "$feed")
  "$sparkle/bin/sign_update" --account "$account" --verify "$stage/feed/Now-Playing.zip" "$signature"
  [[ "$(xmllint --xpath 'string(/rss/channel/item/enclosure/@url)' "$feed")" == "$releases/download/v$version/Now-Playing.zip" ]]
fi
if [[ -d "$app" ]]; then mv "$app" "$stage/previous.app"; fi
if [[ -f dist/appcast.xml ]]; then mv dist/appcast.xml "$stage/previous.xml"; fi
mv "$bundle" "$app"
mv "$stage/feed/Now-Playing.zip" "$archive"
if [[ -n "${NOTARY_PROFILE:-}" ]]; then mv "$feed" dist/; fi
echo "Built $app and $archive"
if [[ $identity == - ]]; then echo 'Local ad hoc signature only. Not notarized.'; fi
