#!/bin/zsh
# Share the same verified framework and tools across local builds, tests and CI.
set -euo pipefail
cd "${0:A:h:h}"
version=2.11.2
sha256=5bf1bedbee125ed4de7fa2499969976ba5bd8e2a5bd0c2e3a6ad8757178ac528
mkdir -p .build
archive=".build/Sparkle-$version.tar.xz"
if [[ ! -f "$archive" ]]; then
  download=$(mktemp .build/Sparkle-download.XXXXXXXX)
  curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --retry 3 \
    "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o "$download"
  echo "$sha256  $download" | shasum -a 256 --check --status
  mv "$download" "$archive"
fi
echo "$sha256  $archive" | shasum -a 256 --check --status
sdk="$PWD/.build/Sparkle-$version"
mkdir -p "$sdk"
tar -xJf "$archive" -C "$sdk" ./Sparkle.framework ./bin ./LICENSE
echo "$sdk"
