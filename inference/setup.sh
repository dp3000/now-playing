#!/bin/zsh
# Download the optional local helper. Nothing runs in the background.
set -euo pipefail
umask 077
cd "${0:A:h:h}"
autoload -Uz is-at-least
if [[ $(uname -m) != arm64 ]] || ! is-at-least 13.3 "$(sw_vers -productVersion)"; then
  echo "This experimental package requires Apple silicon and macOS 13.3 or newer." >&2
  exit 1
fi
case "${1:-}" in
  --trial) parent="$PWD/.build/inference" ;;
  "") parent="$HOME/Library/Application Support/io.github.dp3000.nowplaying/Captions" ;;
  *) echo "Usage: $0 [--trial]" >&2; exit 1 ;;
esac
dest="$parent/smol-135m-v1"
if [[ -e "$dest" || -L "$dest" ]]; then
  echo "Package already present at $dest. To reinstall, move that folder to Trash first."
  exit 0
fi
mkdir -p "$parent"
work=$(mktemp -d "$parent/.setup.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT

fetch() {
  local filename="$work/$1" checksum="$2" url="$3"
  curl --fail --location --proto '=https' --proto-redir '=https' --retry 2 --max-time 300 \
    "$url" -o "$filename"
  echo "$checksum  $filename" | shasum -a 256 --check
}

fetch runtime.tar.gz f76c0576b519a2fc2ef137dd6309e76414d721c3a1e690c4a483b05cc9dc9420 \
  https://github.com/ggml-org/llama.cpp/releases/download/b13871/llama-b13871-bin-macos-arm64.tar.gz
fetch q3.gguf 7add77b8d3736d6b2fd21dc96e69be026f19bde843e9988b43cef1315fc5eebe \
  https://huggingface.co/bartowski/SmolLM2-135M-Instruct-GGUF/resolve/09816acd5d99df7be770d85ea30822623dab342c/SmolLM2-135M-Instruct-Q3_K_S.gguf
fetch Apache-2.0.txt cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30 \
  https://www.apache.org/licenses/LICENSE-2.0.txt

tar -xzf "$work/runtime.tar.gz" -C "$work"
mkdir "$work/package"
cp -L "$work/llama-b13871"/{llama-completion,libllama-completion-impl.dylib,libllama*.1.dylib,libggml*.1.dylib,LICENSE} "$work/package/"
cp "$work/q3.gguf" "$work/package/model.gguf"
cp "$work/Apache-2.0.txt" "$work/package/"
mv "$work/package" "$dest"
echo "Installed optional caption package at $dest"
