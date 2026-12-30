# Product

<!-- impeccable:product-schema 1 -->

## Platform

web

## Users
(Inferred from README/HANDOFF — not yet confirmed with the user.)
People who want local, offline transcription of video/audio files, with no accounts or cloud. They drop files and expect plain text/caption files back.

## Product Purpose
vid2txt extracts audio and transcribes it locally with Whisper (CPU/GPU) or NVIDIA NeMo models, writing .txt/.srt/.vtt/.json beside the source. Success: drag a file, get a transcript, never leave the machine except for model downloads and update checks.

## Positioning
Free, offline, open-source (MIT) transcription — the audio never leaves the machine, with no accounts, license keys, or cloud.

## Operating Context
Square Tauri desktop window (Windows/macOS/Linux): 516×516 by default, resizable up to 774×774 with the aspect ratio locked. Settings are a secondary view reached from a gear button; users configure engine/model/language, output formats and folders, performance, and history, then return to the main drop view. Everything runs offline except model downloads and the updater.

## Capabilities and Constraints
- Engines: Whisper (whisper.cpp sidecar, quantized models, auto-download), NVIDIA Parakeet/Canary via a self-installing NeMo Python runtime.
- Settings fields (preserved): engine, model, language, threads/processors, GPU preference, translate, initial prompt, output formats + word timestamps, output/models folders, overwrite, keep temp, auto-update, history.
- Window can be as small as 516×516 — settings must be a single narrow column that scrolls; no sidebar, no multi-column grids. Settings text is never smaller than 14px.

## Brand Commitments
Dark plum-black (#16121A) window with a teal status accent (#05867E), centered artwork on the main view. Settings inherit that world; no separate brand.

## Evidence on Hand
README.md, HANDOFF.md, src/App.tsx, src/SettingsView.tsx, src/App.css.

## Product Principles
1. The common path (preset → drop a file) needs no settings expertise.
2. Advanced controls stay available but never block the simple path.
3. Every setting states its effect in plain language, inline — no jargon-only labels.
4. State is honest: downloaded vs not, runtime ready vs missing, saved vs saving.

## Accessibility & Inclusion
Keyboard-focusable controls with visible focus rings, labelled selects, switch semantics, body text contrast ≥4.5:1 on the dark ground.
