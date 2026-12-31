# Where Rust fits in Now Playing

**Keep the Mac app in Swift. Use the Windows and Linux preview to prove a small Rust core before adopting it on Mac.** The working previews can already share their listening rules, PNG renderer, storage and desktop UI. A complete Mac rewrite would replace a working menu bar app and still need Apple-specific code.

## What runs today

| Concern | Mac | Windows and Linux |
| --- | --- | --- |
| Current playback | Swift adapter registry, Automation and Accessibility | Rust adapters for Windows media sessions or Linux MPRIS |
| History | Swift, local start dates, 20-second fallback and player notifications | Rust, rolling hours, five-second polling |
| Review and export | SwiftUI, AppKit graphics and native share sheet | egui, square PNG, clipboard and browser |
| Account and updates | Keychain, encrypted Slack backup, OAuth callback and Sparkle | Outside the preview scope |
| Caption experiment | Optional Apple silicon helper, one process per request | Standard caption only |

The two language implementations are independent. The [portable fixture](../tests/listens.json) feeds both the [Swift checks](../tests/PortableChecks.swift) and [Rust checks](../desktop/src/conformance.rs). It locks down source switches, pauses, half-length qualification, tie-breaking, total time and the last-share boundary. The Mac app credits some time between track changes. The previews count only two consecutive observations of a playing track, so totals can differ on short tracks. Retention also differs by design. A change to either set of rules needs a corresponding test.

## Options

| Direction | Cost | What it solves | Main risk |
| --- | --- | --- | --- |
| Keep all logic separate | Low today | No foreign interface or new Mac build dependency | Divergent qualification, captions and storage behavior |
| Share a Rust library, keep platform UI | Moderate | One implementation of ranking, period selection and eventually playback timing | Maintaining a versioned boundary, Intel builds and migration tests |
| Replace the entire Mac app | High | Shared UI and product code across all three systems | Rebuilding accessibility, permission prompts, update signing and Slack recovery before achieving parity |

## Suggested migration

1. **Publish and test the previews independently.** Check real playback on both targets. Add repeat, sleep, seek, timezone and multiple-player fixtures before unifying counting. Preserve platform-specific scheduling, access and user choices.
2. **Start with a pure function.** Extract the code in [history.rs](../desktop/src/history.rs) that computes rankings and summaries into a crate. Give it normalized, already-qualified plays, a requested time interval and a stable snapshot boundary. Return facts and safe text. Keep it independent of clocks, file paths, UI, credentials and networking.
3. **Compare results on Mac before switching.** Build a universal static library and wrap a small C interface in Swift. Use explicit versioned inputs and a matching deallocator. Run both implementations on synthetic and migration fixtures, including older JSON histories and non-Latin names. Keep Mac persistence and the signed updater in Swift. Move more logic only where equivalence and maintenance savings are demonstrated.
4. **Keep inference replaceable.** Derive non-identifying patterns from the same facts. Ask a separately installed helper to finish a question, validate its output and combine it with measured counts. A timeout, failure, missing package or unsupported CPU must leave an editable standard draft. See the [model comparison](../inference/README.md).

## Release checks

- Mac upgrades should start with Music selected, preserve old history, and restore Slack status and photos after source changes. Verify Automation denied, Podcasts closed and simultaneous players. Exercise a signed upgrade from 2.4 and a clean DMG install on both CPU families.
- On Windows and Linux, run the [packaging workflow](../.github/workflows/desktop.yml), then test the wizard or software installer, launch, playback, pause, suspend, capture, exports, clipboard and uninstall on a fresh desktop. Keep preview limitations visible. Review signing and notices before a public release.
- Publish only verified assets with the names in the [release notes](release-notes-2.5.md). Keep Sparkle’s ZIP and signed appcast on the same stable release. Confirm each download and its checksum from outside the checkout before announcing availability.
