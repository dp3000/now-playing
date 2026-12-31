#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
mkdir -p .build/modules
export CLANG_MODULE_CACHE_PATH="$PWD/.build/modules"
sparkle=$(./build-tools/sparkle.sh)
swiftc -target "$(uname -m)-apple-macosx13.0" -F "$sparkle" -typecheck menubar/*.swift
swiftc menubar/Artwork.swift build-tools/Icon.swift -o .build/test-icon
.build/test-icon assets/Sorbet.png .build/Icon.png
cp assets/Sorbet.png assets/SorbetRecord.png .build/
swiftc -F "$sparkle" -Xlinker -rpath -Xlinker "$sparkle" \
  menubar/{Slack,Sync,LocalStore,Model,Music,Spotify,Podcasts,PlaybackSources,Updates,ListeningHistory,Sharing,Recap,RecapArchive,RecapArt,RecapController}.swift tests/*.swift -o .build/checks
.build/checks
./inference/test.sh
