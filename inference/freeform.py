"""Full-post control using invented histories, separate from the app's guided task."""

import argparse
import hashlib
from pathlib import Path
import resource
import statistics
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1] / ".build/inference"
TRIAL = ROOT / "smol-135m-v1"
MODELS = {
    "135m": (TRIAL / "model.gguf",
             "7add77b8d3736d6b2fd21dc96e69be026f19bde843e9988b43cef1315fc5eebe", None),
    "360m": (ROOT / "360m-q4.gguf",
             "2fa3f013dcdd7b99f9b237717fa0b12d75bbb89984cc1274be1471a465bac9c2",
             "https://huggingface.co/bartowski/SmolLM2-360M-Instruct-GGUF/resolve/"
             "7be6f65f1db715fe5dc5a4634c0d459b4eed42ec/SmolLM2-360M-Instruct-Q4_K_M.gguf"),
}
SAMPLES = [
    "11 plays, 35 minutes, 6 artists. I played Night Lights by Moth Arcade 6 times.",
    "5 plays, 17 minutes, 5 artists. My first three artists were Jade River, Solar Tape and Fern.",
    "1 podcast episode, Exploring Architecture, 35 minutes.",
    "1 play, Night Lights by Moth Arcade, 3 minutes.",
]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", choices=MODELS, default="135m",
                        help="360m downloads another 271 MB on first use.")
    model, expected, url = MODELS[parser.parse_args().model]
    if not (TRIAL / "llama-completion").exists():
        parser.error("Run ./inference/setup.sh --trial first.")
    if not model.exists() and url:
        subprocess.run(["curl", "--fail", "--location", "--proto", "=https", "--proto-redir", "=https",
                        "--retry", "2", "--max-time", "300", url, "-o", model], check=True)
    checksum = hashlib.sha256()
    with model.open("rb") as weights:
        for chunk in iter(lambda: weights.read(1024 * 1024), b""):
            checksum.update(chunk)
    if checksum.hexdigest() != expected:
        parser.error(f"Checksum mismatch. Remove {model} and repeat setup.")

    elapsed = []
    for sample in SAMPLES:
        prompt = f"""<|im_start|>system
Write a playful first-person listening recap for social media. Use one short sentence and only the supplied facts.<|im_end|>
<|im_start|>user
{sample}<|im_end|>
<|im_start|>assistant

"""
        start = time.monotonic()
        run = subprocess.run(
            [TRIAL / "llama-completion", "--offline", "-m", model, "--device", "none", "-ngl", "0",
             "--no-op-offload", "--no-kv-offload", "--no-display-prompt", "--no-warmup", "-c", "512",
             "-b", "128", "-t", "4", "--seed", "42", "--temp", "0.8", "-n", "64", "-no-cnv", "-f", "/dev/stdin"],
            input=prompt, text=True, capture_output=True, env={"LC_ALL": "C"}, timeout=30, check=True)
        elapsed.append(time.monotonic() - start)
        print(sample, run.stdout.strip(), sep="\n", end="\n\n")
    rss = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss / 1048576
    print(f"Median {statistics.median(elapsed):.3f} s, peak child RSS {rss:.1f} MiB")


if __name__ == "__main__":
    main()
