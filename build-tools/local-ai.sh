#!/bin/bash
# Opt-in prototype: native Apple silicon helper and a checksummed model.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD/.build/local-ai"
mkdir -p "$root"
if [[ "$(uname -m)" != arm64 || "$(uname -s)" != Darwin ]]; then
  echo "The local AI prototype currently builds on Apple silicon Macs only." >&2
  exit 1
fi
command -v cmake >/dev/null || { echo "Install CMake first (brew install cmake)." >&2; exit 1; }
revision=bc091a4dc585af25c438c8473285a8cfec5c7695
source="$root/llama.cpp"
if [[ ! -d "$source/.git" ]]; then
  git clone --no-checkout --filter=blob:none https://github.com/ggml-org/llama.cpp.git "$source" >&2
fi
git -C "$source" fetch --depth 1 origin "$revision" >&2
git -C "$source" checkout --detach "$revision" >&2
[[ "$(git -C "$source" rev-parse HEAD)" == "$revision" ]]
[[ -z "$(git -C "$source" status --porcelain)" ]] || { echo "llama.cpp checkout is dirty." >&2; exit 1; }

model=SmolLM2-135M-Instruct-Q4_0.gguf
digest=bcc3af2849ad6095af57e9b5cd43775256efdc66e306acb529172f92d0c04b03
verify() { printf '%s  %s\n' "$digest" "$1" | shasum -a 256 -c - >&2; }
if [[ ! -f "$root/$model" ]]; then
  tmp=$(mktemp "$root/model.XXXXXXXX")
  trap 'rm -f "$tmp"' EXIT
  curl --fail --location --proto '=https' --proto-redir '=https' --retry 2 \
    "https://huggingface.co/bartowski/SmolLM2-135M-Instruct-GGUF/resolve/c6f2d396a5faa22c9722908d47e8da81a5d8cebc/$model" -o "$tmp"
  verify "$tmp"
  mv "$tmp" "$root/$model"
fi
verify "$root/$model"

cmake -S build-tools/local-ai -B "$root/build" \
  -DLLAMA_SOURCE="$source" -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 \
  -DBUILD_SHARED_LIBS=OFF -DLLAMA_BUILD_COMMON=OFF -DLLAMA_BUILD_TESTS=OFF \
  -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_SERVER=OFF -DLLAMA_CURL=OFF \
  -DGGML_NATIVE=OFF -DGGML_METAL=OFF -DGGML_OPENMP=OFF -DGGML_BACKEND_DL=OFF >&2
cmake --build "$root/build" --config Release --target now-playing-infer --parallel 4 >&2
# Model redistribution notices are copied with the prototype resources.
curl --fail --location --proto '=https' --proto-redir '=https' \
  https://www.apache.org/licenses/LICENSE-2.0.txt -o "$root/SmolLM2-LICENSE" >&2
cp "$source/LICENSE" "$root/llama.cpp-LICENSE"
printf '%s\n' "$root"
