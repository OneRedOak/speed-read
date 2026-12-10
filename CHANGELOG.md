# Changelog

## Unreleased

- The offline voice now stays loaded for an hour after a read instead of five
  minutes (Settings → Offline Voices → Keep engine ready: 5 minutes, 1 hour,
  or while sr is open). With the five-minute timeout about a third of local
  reads had to wait roughly four seconds for the model to load again.

- Global Back and Forward shortcuts. **⌥⇧,** goes back 5 seconds from any
  app while something is being read, and keeps going while held; Forward is
  unassigned by default and can be set in Settings. Until now seeking only
  worked with the menu panel open.

- When a hotkey press cannot start a read, a small notice near the pointer
  says why ("No selection found", "Speaking blocked for this app", the
  offline or cloud error) alongside the alert sound; skipped fragments and a
  cloud-to-local switch are announced the same way. The notice never takes
  keyboard focus and is not shown while sr's own window is frontmost.

- Selection capture asks Accessibility once more after the ⌘C fallback finds
  nothing, for presses that land before the app can answer (the log showed
  empty captures followed by a successful one within two seconds).
  `capture.empty` is logged once, only when every attempt failed.

- Test runs no longer write events into the real usage log
  (`~/Library/Logs/sr/sr.log`).

- Fixed reads that beeped and stopped — or never started — because of one
  stray character. A triple-click often picks up an invisible object marker,
  bullet, pipe, or divider next to the paragraph; that scrap became its own
  "sentence", the offline voice produced no audio for it, and the whole read
  was cancelled with the system alert sound. Now: invisible and unspeakable
  characters are removed before chunking, a fragment with no letter or digit
  never becomes a chunk, divider lines are dropped, and if the offline voice
  still cannot read one fragment the read skips it and carries on (a status
  line says how many fragments were skipped; no beep). A read only stops when
  the engine fails on several neighbouring fragments or nothing at all could
  be spoken. The daemon reports "nothing to pronounce" as its own `no_audio`
  code, and the app log now records local generation failures
  (`kokoro.generation_failed`, `pipeline.chunk_skipped`, `speak.failed` —
  counts and categories only).

- Fixed numbers silently disappearing from ordinary text ("Claude 4 is the
  latest" was read as "Claude is the latest"; "3 of the 12", "base64",
  "covid19" lost digits). The rules that remove superscript citation numbers
  from scientific papers now run only when the text actually shows that
  citation style, and the rule that deleted a small number between two
  words ("study 4 that") no longer runs at all; bracketed `[12]` and
  author-year citations are still removed everywhere. Numbered lists keep their numbers and each list item is
  read as its own sentence. `Normalizer.Options.reference` keeps the exact
  normalize.py behaviour for the parity fixtures.

- Forensic performance, reliability, ElevenLabs, and UI audit pass:
  - **Audio & playback**: moved MP3/WAV decoding 100% in memory via `AudioToolbox` (zero `/tmp` audio files on disk); upgraded WSOLA time-stretch to SIMD `vDSP_conv` normalized cross-correlation with raised-cosine cross-fades and silence-cadence preservation (eliminates plosive/onset artifacts and speeds up stretching); added conservative edge-silence capping and 5 ms seek de-click micro-fades; replaced `playerTime × renderRate` estimation with exact per-buffer `ScheduledSpan` frame tracking (zero drift over long reads); fixed task cancellation on stop/seek, paused-state engine wakeups, and Bluetooth reconfiguration retries.
  - **Local Kokoro & pipeline**: serialized local pipeline requests so chunk 0 always reaches the GPU first (eliminates head-of-line inversion); passed the user's selected voice to daemon warmup (defaulting new installs to `af_heart`); bounded Metal cache & GC flushes instead of flushing every sentence; tightened daemon readiness polling to 100 ms and added 5 MB log rotation.
  - **ElevenLabs cost & quality**: added free `previous_text` prosody stitching across sentences (0 extra credits, never leaks future unsent chunks); surfaced `0.5×` vs `1×` credit multipliers in model menus and large-read estimates; switched to a dedicated ephemeral `URLSession` (HTTP/2 pooling, zero disk cache/cookies) with single fast transient retries; added `Standard (128 kbps)` vs `Compact (64 kbps)` audio quality and Stability/Similarity controls; cached Keychain reads in memory.
  - **Core fixes & UI**: fixed `CostLedger` thread-safe timezone-aware date stamping, `HistoryJanitor` earliest-ready scheduling, `AudioCache` immediate pending-write purge and async LRU mtime touches, `SelectionCapture` private `CGEventSource` (no hotkey modifier bleed into ⌘C) and untouched-clipboard preservation, dynamic `rules.json` reload, and ASCII fast-paths in `Normalizer`; added scrubbable progress bar, sentence steppers, live status pill, instant 5-chip speed presets (`1×`–`2.5×`), persistent actionable error banners, and expanded Settings controls.

- Redesigned the reader with clearer playback grouping, a wider panel, readable
  status text, and aligned voice/model menus. Local mode shows the installed
  Kokoro model; privacy and storage controls moved to Settings. Corrected the
  1.25× label and made slider increments match the speed presets. Added optional
  isolated SwiftUI renders for light/dark, Cloud/Auto/Local layouts.

- Updated the offline runtime to MLX Audio 0.5.7 with a regenerated hashed
  dependency lock. Heart and Bella lead the local voice list. Updated the
  local audio cache version so old runtime output is regenerated.

- Added Eleven v4 and v4 Turbo, with v4 Turbo as the default for new settings.
  v4 requests omit unsupported legacy voice settings; existing saved model
  choices and local playback-speed controls are preserved.

- Fixed jarring pauses between sentences on the local voice at faster playback
  rates: Kokoro bakes ~0.4 s leading / ~0.6 s trailing silence into every
  generated segment, so each boundary carried ~1 s of dead air on top of the
  configured sentence pause. The daemon now trims edge silence per segment
  (keeping a 60 ms natural pad), and the local cache key was bumped so
  previously cached untrimmed audio is re-synthesized.

- Audit hardening: unified GUI/CLI backend routing so Local never reaches the
  cloud and Cloud never silently falls back; added AX protected-content and
  delayed-copy clipboard safeguards; enforced per-chunk cloud budgets and a
  bounded input size; made shutdown await history, installer, and daemon work;
  surfaced Keychain, install, decode, engine, and invalid-audio failures.
- Playback now accounts for pending decode/render/buffer work, pauses its
  content clock during underruns, and stores encoded timeline audio instead of
  unbounded PCM. Decode, resample, normalization, and chunking work runs off the
  main actor.
- Hardened the Kokoro daemon and installer with a fully hashed dependency lock,
  exact Python/model pins, verified-manifest-only startup, bounded connections,
  disconnect checks, safe Unix-socket writes, watchdogs, cancellation cleanup,
  and content-free errors.
- Added synthesis single-flight, debounced cache maintenance, CLI parser and
  daemon tests, warning-free strict-concurrency verification, and macOS CI.

- Phase 2: history auto-delete janitor (P-6, on by default); content-addressed
  audio cache with LRU/TTL/purge/no-cache toggle (P-10/F-9); per-app routing
  rules with password managers blocked by default + Local-Only backend mode
  (P-8); Kokoro local TTS — hardened daemon (Unix socket, per-launch token,
  content-free logs), supervised with backoff, uv-managed installer with
  pinned mlx-audio 0.4.4 and SHA-256-verified model (P-9/P-12); Auto mode
  cloud→local fallback (T-7 wiring); cost controls: exact billed-character
  ledger, 30k/day budget with warning/hard-stop/override, large-read
  confirmation (C-1..C-4).

- Phase 0: cloned Speak11 reference, completed §6.3 privacy audit, recorded
  decisions (name: sr; KeyboardShortcuts dep; history-ID mechanism
  header-first pending live verification). See PROGRESS.md.
- Phase 1 (in progress): SwiftPM scaffold; ElevenLabs streaming provider with
  API speed pinned at 1.0 (F-8); Keychain-only key storage (P-1); AX-first
  selection capture with pasteboard save/restore and concealed-content
  refusal (P-2/P-3/P-4); content-free logging (P-5); sentence chunking with
  bounded-concurrency synthesis (F-5); AVAudioEngine playback with live
  0.5–3.0× pitch-preserving speed (F-8); MenuBarExtra UI with transport,
  speed slider, voice/model pickers, credits display.
