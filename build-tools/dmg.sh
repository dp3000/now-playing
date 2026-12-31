#!/bin/zsh
# Keep Sparkle's ZIP independent of the first-install disk image.
set -euo pipefail
bundle="$1"
output="$2"
identity="${SIGN_IDENTITY:--}"
staging=$(mktemp -d "${output:h}/installer.XXXXXXXX")
tools="${0:A:h}"
mkdir -p "$tools/../.build/modules"
swiftc -module-cache-path "$tools/../.build/modules" "$tools/Installer.swift" -o "$staging/render"
"$staging/render" "$staging"
# Run only the pinned packaging tools, outside of the app and the update ZIP.
python3 -m venv "$staging/venv"
"$staging/venv/bin/python" -m pip install --disable-pip-version-check --only-binary=:all: \
  --require-hashes -r "$tools/installer-requirements.txt"
"$staging/venv/bin/dmgbuild" -s "$tools/installer.py" -D "app=${bundle:a}" \
  -D "background=${staging:a}/background.png" "Now Playing Installer" "${output:a}"
if [[ "$identity" != - ]]; then
  codesign --sign "$identity" --timestamp "$output"
  codesign --verify --strict "$output"
fi
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  xcrun notarytool submit "$output" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$output"
  xcrun stapler validate "$output"
fi
hdiutil verify "$output"
