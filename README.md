# sr

**Select text in any Mac app, press a hotkey, hear it read aloud in a state-of-the-art AI voice.**

sr is a privacy-first text-to-speech utility for macOS. It lives in your menu bar, reads whatever you select — articles, PDFs, emails, docs — using ElevenLabs cloud voices or a fully offline local model, at any speed from 0.5× to 3× with pitch preserved. Every byte that leaves your machine is explicit, minimal, and controllable: no telemetry, no content in logs, cloud history auto-deleted after every read, and a Local-Only mode where text never leaves the Mac at all.

## Features

- **Read anything, anywhere** — global hotkey (default ⌥⇧/) speaks the current selection in Safari, Chrome, Preview PDFs, VS Code, Slack, Mail, Terminal. Accessibility-API capture first; clipboard fallback restores your clipboard byte-for-byte.
- **Top-tier voices** — ElevenLabs (v4 Turbo by default / v4 / Flash v2.5 / Turbo v2.5 / Multilingual v2 / v3) with your account's full voice list, or the local Kokoro model (free, offline, Apple Silicon).
- **Instant, pitch-perfect speed** — 0.5×–3.0× applied client-side with time-domain (WSOLA) stretching. Changing speed never re-generates audio and never costs credits.
- **Full transport** — play/pause, ±5 s seek, restart, stop, live progress, from the menu bar panel.
- **Smart text cleanup** — PDF line-break repair, LaTeX math to spoken English, Markdown stripping, citations, units, URLs — ported from [Speak11](https://github.com/smcantab/speak11) and parity-tested.
- **Cache-first** — repeated reads are instant and free (content-addressed local cache, size-capped, purgeable, disableable, with burst writes coalesced into one maintenance sweep).
- **Bounded read-ahead** — prepares only the current sentence plus five ahead; pausing prevents new requests and stopping cancels pending work. Requests already sent may still be billed.
- **Cost controls** — live credit display, exact per-read billing, daily budget with warning/hard-stop, large-read confirmation, and a 250,000-character per-read ceiling.
- **Privacy by construction** — see [Privacy](#privacy).

## Requirements

- macOS 14+ on Apple Silicon
- Swift 6 toolchain (Xcode Command Line Tools are enough: `xcode-select --install`)
- An [ElevenLabs](https://elevenlabs.io) API key for cloud voices (free tier works), and/or ~330 MB of disk for the offline voice
- [`uv`](https://docs.astral.sh/uv/) only if you install the offline voice

## Install

```sh
git clone https://github.com/OneRedOak/speed-read.git
cd speed-read
make install        # builds sr.app and installs it to /Applications
```

Then, one-time setup:

1. **Grant Accessibility** when prompted (System Settings → Privacy & Security → Accessibility → enable **sr**). This is what lets sr read your selection; the hotkey itself works without it.
2. **Add your ElevenLabs key**: menu bar → waveform icon → Settings… → paste key → Save. It is stored only in the macOS Keychain. Recommended: create a dedicated key scoped to *Text-to-Speech + User Read*, and opt out of training under ElevenLabs → Terms & Privacy → Data Use.
3. *(Optional, for offline use)* click **Install offline voices…** in the menu or **Settings → Offline Voices**. The Python version and full dependency closure are pinned and hash-verified; the model revision and behavior-defining files are checksum-verified too.
4. *(Optional)* System Settings → General → Login Items → **+** → `/Applications/sr.app` to start at login.

## Usage

| Action | How |
|---|---|
| Speak selection | Select text anywhere, press **⌥⇧/** (re-press replaces the current read) |
| Pause / resume | **⌥⇧.** or the menu panel |
| Back 5 seconds | **⌥⇧,** from any app while reading; hold to keep going back. Forward has no default key — set one in Settings |
| Seek, restart, stop, speed | Menu bar panel — transport buttons, slider, one-click speed presets |
| Speak clipboard | Menu → Speak Clipboard |
| Change hotkeys | Menu → Settings… |
| Backend | **Auto** (cloud, falls back to local), **Cloud**, **Local 🔒** |

CLI (same binary):

```sh
/Applications/sr.app/Contents/MacOS/sr --speak article.md      # or "-" for stdin
/Applications/sr.app/Contents/MacOS/sr --speak-clipboard --local
# Explicitly bypass cloud budget/large-read gates for one invocation:
/Applications/sr.app/Contents/MacOS/sr --speak article.md --override-cost-controls
```

## Privacy

- **Keychain-only credentials** — the API key never touches a config file or environment variable; the UI shows at most its last 4 characters.
- **Clipboard integrity** — the ⌘C fallback snapshots and restores your full clipboard (images, RTF, files), verifies ownership via change count, and restores again if a delayed copy arrives after timeout.
- **Concealed-content refusal** — content marked protected through Accessibility or concealed through `org.nspasteboard.ConcealedType` is never spoken, cached, logged, or transmitted.
- **Content-free logging** — logs record counts, latencies, and status codes. Never your text.
- **Cloud history auto-delete** — every ElevenLabs generation is deleted from your account history seconds after synthesis (on by default; best-effort — see ElevenLabs' retention docs for backup windows).
- **Per-app routing** — block sr in specific apps or force the local voice for sensitive ones (`~/Library/Application Support/sr/rules.json`); password managers are blocked out of the box.
- **Private audio cache** — the cache directory is owner-only (0700), new audio files are owner-only (0600), and caching stays disabled if the private directory cannot be established. Existing cache directory permissions are repaired at startup, including removal of extended ACL grants.
- **Zero telemetry.** The complete list of hosts sr will ever contact:

| Host | When |
|---|---|
| `api.elevenlabs.io` | Cloud synthesis, voice list, credits, history deletion |
| `huggingface.co` | Only during the explicit local-voice install |
| `github.com` / PyPI | Only during the explicit local-voice install (pinned Python packages) |

Local synthesis runs in a supervised daemon bound to a Unix socket (0600) with per-launch auth, bounded pre-auth connections, request-size limits, verified-model-only startup, and parent/idle watchdogs — no network listener, ever.

## Uninstall

```sh
osascript -e 'quit app "sr"'
rm -rf /Applications/sr.app ~/Library/Application\ Support/sr ~/Library/Logs/sr
security delete-generic-password -a elevenlabs -s "sr — ElevenLabs API Key"
defaults delete com.patrickellis.sr
```

Then remove **sr** from System Settings → Privacy & Security → Accessibility.

## Development

```sh
make build     # debug build
make test      # core + app CLI + daemon unit tests and normalization parity
make app       # release build → dist/sr.app (locally signed)
make run       # build + launch from dist/
```

Two toolchain notes:

- **Signing / Accessibility across rebuilds**: without a codesigning identity, builds are ad-hoc signed and macOS forgets the Accessibility grant after every rebuild. Create a self-signed code-signing certificate named `sr-dev` (Keychain Access → Certificate Assistant → Create a Certificate… → type *Code Signing*) and `build-app.sh` picks it up automatically, making the grant stick.
- **`make test` targets a Command-Line-Tools-only toolchain** (it wires the Swift Testing framework paths manually). With full Xcode installed, plain `swift test` should also work.

Layout: `Sources/SRCore` (engine: normalizer, providers, cache, cost, privacy), `Sources/sr` (menu bar app, playback, capture, CLI), `daemon/` (local TTS daemon plus its hashed dependency lock), `Tests/` (core, app CLI, daemon, and parity tests). `PROGRESS.md` tracks the build log and roadmap (Shortcuts, MCP server, URL scheme, notarized releases).

## Credits

- [Speak11](https://github.com/smcantab/speak11) (Unlicense) — the reference implementation whose text-normalization rules, capture strategy, and fallback design sr ports and builds on. Read it; it's good.
- [Kokoro](https://huggingface.co/mlx-community/Kokoro-82M-bf16) via [mlx-audio](https://github.com/Blaizzy/mlx-audio) — the local voice.
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) (MIT) — hotkey registration.

## License

[MIT](LICENSE)

### Cloud model selection

v4 Turbo is the default for new settings. Existing saved model choices are preserved; choose **v4 Turbo — recommended** in the Model picker to switch. Both v4 models send only their supported Stability and Similarity settings. Playback speed remains local, so changing speed reuses cached audio. Older models remain available.

### Offline voices and reader controls

The local engine is Kokoro v1.0 (82M), running on the pinned MLX Audio 0.5.7 runtime.
Heart and Bella are included in the verified model download; no separate voice
subscription is needed. Select **Local → Voice** to choose either, or use the
**Offline voice** menu in Auto mode. Local mode also shows the installed model.
Existing voice selections are preserved.

The reader groups playback and speed controls above the voice menus. Privacy,
cloud-history deletion, and cache controls live in **Settings → Privacy & Storage**.
The displayed playback time is elapsed content time; it does not pretend that
partially generated audio is the full duration of the selection.

To render isolated light/dark UI fixtures without reading personal text, run
`SR_RENDER_UI=1 make test`. Images are written to `/tmp/sr-ui-review` (override with
`SR_UI_OUTPUT`). These renders complement, but do not replace, live interaction QA.
