# Local caption experiment

**Keep the built-in summary as the default.** On a Mac with 8 GB of memory, the smallest model tested could add a short, editable question in under a second in the measured run. Both models regularly invented facts when asked to write the entire post. A small set of hand-written questions would also be worth testing against this optional download.

## Try it

The preview requires Apple silicon and macOS 13.3 or later. From the project root, run the following command once.

```sh
./inference/setup.sh
```

Open a recap and click **Draft locally**. Review the result before sharing. A new draft replaces the caption in the editor. **Reset** restores the standard summary. Cancel, timeout or a failed check leaves the current text intact. There is no automatic post or cloud fallback.

The installer downloads about **106.2 MB** from GitHub, Hugging Face and the Apache Software Foundation, checks pinned SHA-256 digests, then places the helper and weights under `~/Library/Application Support/io.github.dp3000.nowplaying/Captions/smol-135m-v1/`. It uses temporary space for extraction. Move that folder to Trash to remove the add-on or before reinstalling. The installer needs internet access. Drafting works offline.

This is a developer preview. The standard app ships the Swift adapter alone. There is no model download during install, launch, tracking, updates or normal recap generation. The experiment has only been run from a source checkout on the Mac described below.

### Compare a bundled build

Run `./build.sh`, `./inference/setup.sh --trial` and `./inference/bundle-trial.sh` to create a separate `Now-Playing-Caption-Trial.zip` under `.build/caption-trial.*/`. The experiment embeds the runtime and model in a separate, ad hoc signed copy. It uses the regular Mac profile, so any existing sync or tracking choices still apply. Only run one copy of Now Playing. Keep the trial out of release assets and Sparkle feeds. The model runs only when you click **Draft locally**.

| Mac 2.5 local build | ZIP size | Installed disk usage |
| --- | ---: | ---: |
| Standard | 5.55 MB | 9.8 MiB |
| Bundled 135M trial | 96.67 MB | 115.4 MiB |

The bundled ZIP grew by **91.12 MB**, about 17.4 times the original size. Installed sizes use `du -sk` on this Mac. The packaged model was also extracted from the trial ZIP and run inside a SwiftUI test host using synthetic data and stubbed Slack. The full editor rendered before the test. The host’s peak RSS stayed at 126.5 MiB, and the child peaked at 208.8 MiB during a 0.739-second draft. This is one integration check. A process high-water mark cannot establish idle memory or exact additional physical memory. No inference worker remains running.

## What the model actually does

[LocalCaption.swift](../menubar/LocalCaption.swift) chooses a topic and the beginning of a question based on whether the recap includes podcasts, repeats, a range of artists or just a few tracks. The helper completes the sentence. It receives a fixed prompt for the chosen pattern by standard input and gets no names, titles, counts, account information or raw history. The app validates the result and [formats the post](../menubar/Recap.swift) with the actual statistics, eligible names and website link.

Here is part of a draft from an invented history with six plays of the same song.

> My Jun 10 listening recap 🎧<br>
> 35m · 11 plays · 6 artists<br>
> Top artists — Moth Arcade, Jade River, Solar Tape
>
> What song do you put on repeat when you're feeling stressed?

For an invented podcast listen, the result was “What podcast do you listen to when you're feeling stuck?” Another seed produced “What podcast do you listen to when you're not blogging?” The format checks cannot catch odd assumptions like this. The user remains the editor.

## Measurements

Apple M1, 8 GB unified memory, macOS 27.2.1, four CPU threads, 512-token context, CPU-only llama.cpp b13871, temperature 0.8. Each request started a fresh helper. The OS file cache was left alone. Other work on this machine varied during testing, so these are observations from small runs and do not predict latency on every device.

| Experiment | Weights on disk | Requests | Median time | Peak helper RSS |
| --- | ---: | ---: | ---: | ---: |
| Guided draft, SmolLM2 135M Q3_K_S | 88.2 MB | 12 | 0.674 s | 216.1 MiB |
| Full post, same 135M model | 88.2 MB | 4 | 1.655 s | 211.6 MiB |
| Full post, SmolLM2 360M Q4_K_M | 270.6 MB | 4 | 4.969 s | 410.7 MiB |

- **Disk.** The guided package totals **110.7 MB** including 22.5 MB of runtime and notices. Bundling it would add about that much installed space for every Apple silicon user. The standard app has no runtime or weights. The transfer figure above is for the separate installer.
- **Memory.** Peak resident set size comes from `getrusage` on macOS. The guided Swift test harness peaked at 11.8 MiB, measured separately from the helper. This is a command-line harness, so the number excludes the full GUI. RSS can include shared and memory-mapped pages. The helper exits after each draft, leaving no resident inference server.
- **Speed.** The guided run ranged from **0.456 to 0.989 s**, including package verification, launch, generation and validation. Four synthetic histories ran with seeds 42, 500 and 7, with a 24-token output cap. Twelve out of twelve met the format checks and eleven questions were distinct. The app uses a random seed.
- **Full posts.** Four inputs per model, seed 42, up to 64 output tokens. Times cover helper launch and completion after download verification. The 135M model turned a 17-minute mix into “a trio of 60 minutes” and invented a guest for the podcast. The 360M model claimed a track played every week, made up a genre and described an imaginary staircase. No free-form output in either set was ready to publish unchanged. These tests used the same prompt and different quantizations. They do not isolate the effect of parameter count.

## Reproduce

Use a Mac with Xcode command line tools. The first command runs checks without a model. The trial install writes only to ignored `.build/inference/` and never opens a real account or history. The last command explicitly downloads a separate 270.6 MB model on first use.

```sh
./inference/test.sh
./inference/setup.sh --trial
./inference/test.sh --benchmark
python3 inference/freeform.py
python3 inference/freeform.py --model 360m
```

[Trial.swift](Trial.swift) exercises the same adapter and output validation used by the app. [freeform.py](freeform.py) prints the unguarded comparison outputs for review. Both use invented inputs. The benchmarks exclude download and compilation time.

## Architecture for a release

1. Keep playback, aggregation and privacy settings independent of generation. Let the app own counts, ranking, links, character limits, export and posting. Always offer an editable deterministic draft.
2. Keep inference behind one cancellable request. The prototype verifies the files on each request, uses an offline helper with pipes, limits output, and terminates the helper on cancellation or after 12 seconds of execution. A short-lived process makes sense for occasional shares. Only consider a warm worker if repeated drafts are common and measurements justify keeping memory allocated.
3. For a public release, build a small, signed, sandboxed inference helper per OS with network access disabled. The current helper uses offline flags and the local model path. It has no separate OS network sandbox. Keep the model in an independently versioned data package with a signed manifest, explicit download size, progress, removal and rollback. Reuse the same prompt and validation fixtures across Swift and Rust. Supply a native OS model provider where available only after validating its privacy and offline behavior.
4. Test with more languages, mixed sources, difficult titles and lower-memory devices. Compare human preference, factual errors, battery use and latency against curated prompts before making the add-on a standard feature.

## Provenance

The [135M model](https://huggingface.co/HuggingFaceTB/SmolLM2-135M-Instruct) and [360M model](https://huggingface.co/HuggingFaceTB/SmolLM2-360M-Instruct) are from Hugging Face. The [135M GGUF](https://huggingface.co/bartowski/SmolLM2-135M-Instruct-GGUF) and [360M GGUF](https://huggingface.co/bartowski/SmolLM2-360M-Instruct-GGUF) quantizations from bartowski list Apache 2.0. The setup script fetches the [Apache 2.0 license](https://www.apache.org/licenses/LICENSE-2.0.txt) and preserves the MIT license from the [llama.cpp b13871 release](https://github.com/ggml-org/llama.cpp/releases/tag/b13871). The source tree contains no model weights or third-party executable files.
