#!/bin/zsh
# Make an isolated, locally signed copy for comparing the actual download sizes.
set -euo pipefail
cd "${0:A:h:h}"
base="$PWD/dist/Now Playing.app"
package="$PWD/.build/inference/smol-135m-v1"
if [[ ! -d "$base" || ! -x "$package/llama-completion" ]]; then
  echo 'Run ./build.sh and ./inference/setup.sh --trial first.' >&2
  exit 1
fi
trial=$(mktemp -d "$PWD/.build/caption-trial.XXXXXXXX")
app="$trial/Now Playing.app"
ditto "$base" "$app"
resources="$app/Contents/Resources/Captions"
mkdir -p "$resources"
ditto "$package" "$resources/smol-135m-v1"
codesign --force --sign - --entitlements build-tools/Entitlements.plist "$app"
codesign --verify --deep --strict --all-architectures "$app"
ditto -c -k --keepParent "$app" "$trial/Now-Playing-Caption-Trial.zip"
echo "Local Apple silicon experiment only. Do not publish. The app still uses your regular profile."
echo "Trial app: $app"
du -sk "$base" "$app"
wc -c dist/Now-Playing.zip "$trial/Now-Playing-Caption-Trial.zip"
