#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p .build/modules .build/inference
export CLANG_MODULE_CACHE_PATH="$PWD/.build/modules"
swiftc menubar/{Slack,LocalStore,Sync,Music,Spotify,Podcasts,PlaybackSources,ListeningHistory,Sharing,Recap,LocalCaption}.swift \
  inference/Trial.swift -o .build/inference/trial
.build/inference/trial "$@"
