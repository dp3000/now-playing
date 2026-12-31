#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
app="$PWD/dist/Now Playing.app/Contents"
helper="$app/MacOS/now-playing-infer"
model="$app/Resources/SmolLM2-135M-Instruct-Q4_0.gguf"
[[ -x "$helper" && -f "$model" ]] || { echo "Run LOCAL_AI=1 ./build.sh first." >&2; exit 1; }
du -h "$helper" "$model"
for task in \
    'Write a short two-sentence listening recap using the track names and play counts.' \
    'Write one playful first-person post about my listening day, under 200 characters. No hashtags, mentions or links.'
do
  printf '\n--- %s ---\n' "$task"
  # Synthetic metadata; not a real listening history or a factual song analysis.
  cat <<EOF | /usr/bin/time -l "$helper" "$model"
<|im_start|>system
You write about music listening history. Use only the supplied facts. Do not invent lyrics, genre, song meaning, trivia, or personal feelings. Return only the requested text.<|im_end|>
<|im_start|>user
$task
Plays: 4. Artists: 2. Listening time: 12m.
Most played tracks (up to 4):
Blue Window by North Circuit (3 plays)
Morning Glass by Soft Hours (1 plays)<|im_end|>
<|im_start|>assistant
EOF
  printf '\n'
done
