#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
mkdir -p .build/modules
export CLANG_MODULE_CACHE_PATH="$PWD/.build/modules"
swiftc -typecheck menubar/*.swift
swiftc menubar/Artwork.swift build-tools/Icon.swift -o .build/test-icon
.build/test-icon assets/Sorbet.png .build/Icon.png
swiftc menubar/{Slack,Sync,Music,Equalizer,BeatMeter}.swift tests/Checks.swift -o .build/checks
.build/checks
