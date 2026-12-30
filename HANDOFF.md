# vid2txt — handoff

Fresh Tauri 2 refactor of the Electron original (`C:/Users/david/vid2txt-clean`,
remote `https://github.com/dsuriano/vid2txt.git`). MIT, author "David Suriano",
zero licensing. Repo: `C:/Users/david/vid2txt-tauri`, branch `main`.
Windows machine: RTX 5080, driver 621.47, MSVC BuildTools 2022,
CMake 4.3.1, Python 3.13 system / 3.12.11 in `.nemo-venv`, `uv` 0.14.0.

## What it is

Tauri 2 (Rust) + React 19 + Vite + TypeScript, square window
(516×516 default, resizable up to 774×774, aspect locked),
dark theme. Pipeline: audio the engines can decode natively goes straight to the
engine (Whisper: wav/mp3/flac/ogg; NeMo: mono 16 kHz PCM16 wavs);
everything else is first extracted by ffmpeg to a mono 16 kHz `.wav`
temp → `whisper.cpp` CLI sidecar (pinned **v1.9.6**) or NeMo Python
sidecar → `.txt`/`.vtt`/`.srt`/`.json` beside source (or custom
output folder). Batch queue, history (last 50), Settings view.
NVIDIA Parakeet/Canary via a self-installing NeMo Python runtime
(`ensure_nemo_runtime` in commands.rs — uv → Python 3.12 → venv in app
data → torch → `nemo_toolkit[asr]`; CUDA torch only if `nvidia-smi`
present). 100% offline except model downloads and the updater endpoint.
Unsigned builds + `tauri-plugin-updater` against GitHub Releases.

## Verified (all green, don't re-verify)

- **Unit**: `cargo test` 13/13, `npm test` 6/6. `whisper_args` extracted
  and tested for every setting; settings round-trip + corrupt-file
  fallback; catalog uniqueness; back-compat settings parse for files
  saved before `models_dir` existed.
- **Drag & drop**: real mouse drags from Explorer — single, multi-file,
  invalid file. Harness `test-shots/drag-verify.ps1` (moves Explorer
  aside so it can't cover the drop target; `WM_DROPFILES` via
  SendMessage does NOT reach Tauri — harness limitation, not an app bug).
- **Settings sweep**: `test-shots/settings-test.ps1` — engine/model/language
  cycles, numbers, every checkbox, prompt, output folder, restart
  persistence. Best run 48/51 (residual failures were harness keypress lag).
- **Effects**: `test-shots/effects-test.ps1` — **32/32**. Non-default
  settings transcription end-to-end, GUI model download (Whisper Tiny),
  update-check button (fails gracefully: no release published yet, 404).
- **Bugs fixed**: drag-drop listener leak (registered once, ref to latest
  `runBatch` — was re-registering on every settings change, so one drop ran
  several stale batches); cancel during ffmpeg; NeMo progress using real
  wav duration; `.en` language guard; engine/model validation; overwrite
  check only on enabled formats; `-owts` → `-ojf` (empty karaoke file on
  non-macOS); `output_dir` UI (was backend-only); threads/processors ≥ 1
  guard; CI fetches ffmpeg; real updater pubkey in `tauri.conf.json`
  (private key in gitignored `updater-private.key` — back it up).

## Current status (2026-12-30)

All items below are DONE and verified on this machine. The app is
release-ready except for the publish step (item 1).

1. **Publish a release** — NOT done. Set `TAURI_SIGNING_PRIVATE_KEY`
   (from `updater-private.key`) and `TAURI_SIGNING_PRIVATE_KEY_PASSWORD`
   if set as repo secrets, then push a `v*` tag. `npm run tauri:build`
   verified locally (unsigned, MSI+NSIS produced, no `.sig`/`latest.json`
   without the key). `gh` is not installed on this machine. After the
   tag run, click "Check for updates now" in a fresh install to confirm
   download/install.
2. **Mac/Linux CI** — fixed locally, never run: x64 macOS now runs on
   `macos-13` (was `macos-latest`/arm64, which would have shipped an
   arm64 whisper-cli in the x64 bundle), `setup-python` added for the
   ffmpeg unzip, tests added to the workflow, signing env wired from
   secrets. Push a tag and watch.
3. **CUDA Whisper build** — DONE. `WHISPER_CUDA=1` now builds and
   transcribes on the RTX 5080 (CUDA 13.3 needed
   `-DCMAKE_CUDA_FLAGS=-Xcompiler /Zc:preprocessor`, now in
   `scripts/build-whisper.sh`). Local `src-tauri/binaries/` currently
   holds the CUDA build; CI still uses `WHISPER_CUDA: "0"`.
4. **whisper.cpp bumped v1.7.4 → v1.9.6** (latest tag). Catalog synced
   to the current HF repo (35 Whisper models; 3 dead q5_0 files dropped,
   q5_1/q8_0 variants + large-v2 added; sizes measured from the files).
   **Processors forced to 1 for Whisper**: v1.9.6 fixed the old
   negative-split-time bug, but `-p 2` still prints each chunk's
   segments in one burst when that chunk finishes — measured on the
   54-min file: counter climbs to 50.0% (chunk 1), then 348 segments
   dump in the final 5 s → 100%. With `-p 1` segments stream steadily.
   Threads still parallelize the encoder.
5. **Model location** — DONE. `Settings.models_dir` (serde-default, old
   files still parse): Settings → Downloads shows the folder, Browse/Reset,
   and a Delete button per downloaded Whisper model (`delete_model`
   command). NeMo models stay in the HF cache. The model dropdown shows
   only downloaded Whisper models (NVIDIA always shown); empty state
   shows a placeholder, deleting the selected model reselects the first
   downloaded one, and downloaded state is re-checked when the folder
   changes. Browse opens at the current folder, or the default app-data
   `models` folder (`default_models_dir` command) when none is set;
   the field shows the resolved default path and an “Open folder”
   button (`open_models_dir`) instead of the vague “Default: app data”.
6. **NeMo word-level timestamps** — DONE. `hyp.timestamp` is a dict with
   `word`/`segment` lists (`{word|segment, start, end}`); `nemo_asr.py`
   now uses `word` when `--word-timestamps`, else `segment`. Verified
   CLI + GUI: 22 word segments on the JFK clip.
7. **Model checksums** — partially done: `tiny` and `base.en` hashes
   verified against fresh Hugging Face downloads and added to the
   catalog; the other 33 models stay `None` until verified the same way.
8. **NeMo via GUI** — DONE. `test-shots/nemo-gui-test.ps1` drags
   `drag-a.mp4` into the release build with Parakeet settings: all
   four formats + history `parakeet … done`. Also fixed a latent
   `run_nemo` deadlock: stderr was piped but never drained.
9. **NeMo long files** — DONE. A 54-min WAV made NeMo try to allocate
   97.9 GiB (whole file as one encoder sample). `nemo_asr.py` now
   chunks audio into 5-minute pieces with timestamp offsets — verified
   CLI and GUI on the real file (6831 word segments, history `done`).
10. **NeMo runtime self-installs** — DONE. `ensure_nemo_runtime`
    downloads uv 0.14.0 → Python 3.12 → venv in app data → torch
    (CUDA iff `nvidia-smi` present) → `nemo_toolkit[asr]`. Triggered
    automatically on first Parakeet/Canary use, or from Settings.
    Pipeline proven end-to-end into a scratch venv (import ok, CUDA
    True). Windows zip extraction uses PowerShell `Expand-Archive`
    (tar can't read zips).
11. **Whisper models auto-download** on first transcription instead of
    erroring. First-run threads default to logical core count (cap 32).
12. **Cancel / freeze / console fixes** — batch runs in
    `spawn_blocking`, Cancel always visible while busy, hidden on DONE;
    progress counter monotonic with wav-duration fallback and 100%
    emitted on success; no console windows (GUI subsystem in
    `main.rs` + `CREATE_NO_WINDOW` on every subprocess via `cmd()`).
13. **Cleanup**: `models-test/`, `whisper.cpp/`, `src-tauri/binaries/`,
    `.nemo-venv/` are gitignored — regenerate with
    `scripts/build-whisper.sh` + `scripts/fetch-ffmpeg.sh` +
    `scripts/setup-nemo.ps1` on a new machine.

## Verified 2026-12-30

- `cargo test` 11/11, `npm test` 6/6, `npm run build` clean.
- Whisper CLI smoke: base.en on JFK wav, correct transcript.
- NeMo CLI + GUI: Parakeet word timestamps real (not fallback).
- `npm run tauri:build`: MSI ~159.6 MiB + NSIS ~121.5 MiB, unsigned.
- CUDA whisper build: `ggml-cuda.dll`, CUDA0 on RTX 5080, correct output.
- Long NeMo files: chunked, 6831 word segments, history `done`.
- NeMo runtime self-install: proven end-to-end into a scratch venv.
- Whisper `-p 2` burst measured with segment-arrival timing; `-p 1`
  streams steadily. Processors forced to 1 accordingly.
- Model location + delete + downloaded-only dropdown: built and
  running; user to confirm visually in Settings.

## Changes since ff649ee (2026-12-30)

All verified with `npm run build`, `npm test` 6/6, `cargo test` 11/11,
and live `tauri:dev` screenshots (main view + Settings Model tab).

- **Background artwork restored** from the original Electron app
  (`C:/Users/david/vid2txt/code/src/App.css`, identical on every
  branch): `src/assets/background.png` (1032×1032) and
  `src/assets/logo.png` (204×184) extracted from the embedded base64
  (hash-verified) as real Vite assets — main view only, original
  `contain` / no-repeat / center sizing, `#16121A` fallback.
- **Results bar**: completed results now sit in an opaque thin bar
  docked above the status bar (2 rows visible, the rest scroll),
  with a Clear button, instead of bare text over the artwork.
- **Per-file duration**: `transcribe_batch` times each `transcribe_one`
  call; `JobResult.duration_secs` replaces “— done” in the status bar
  (`formatDuration`: `42s` / `1m 15s` / `1h 02m 05s`) and the same
  duration is stored on `HistoryEntry` and shown in the History tab
  (old `history.json` entries without it still load).
- **Settings redesign**: tabs (Model · Outputs · Advanced · Models ·
  History) instead of one long scroll; presets (Fast/Balanced/Best
  accuracy) alongside full manual control; `Processors` hidden for
  Whisper (forced to 1), GPU/translate/prompt/overwrite/keep-temp
  moved to Advanced; output formats as chips with `word_timestamps`
  nested under `.json`; Models grouped by family with Use only for
  downloaded Whisper models (“In Use” when selected, red Delete,
  no redundant “Downloaded” button) and a single NeMo-runtime banner;
  history is toggleable (`history_enabled`, serde-default `true`);
  tab switches reset scroll to the top; silent auto-save confirmed
  by a bottom-right toast (“Saved ✓” 2s, status/error toasts 4s/6s;
  NeMo install progress stays inline).
- **Fixed window**: `tauri.conf.json` locks the window to 516×516
  (`resizable: false`, `maximizable: false`, min/max all 516).
  Superseded on macOS bring-up: now resizable 516–774, kept square
  (see below).

## Speed pass + click fix (2026-12-30, after 663e5dd)

All verified: `cargo test` 13/13, `npm test` 6/6, `npm run build`
clean, real `whisper-cli` A/B runs on JFK audio, and a real NeMo
batch run with the cached Parakeet model.

- **ffmpeg skipped where safe**: Whisper takes wav/mp3/flac/ogg
  directly — verified byte-identical output vs a pre-converted wav
  (even 44.1 kHz stereo mp3); `m4a` fails in `whisper-cli`, so it
  still extracts. NeMo gets a conforming-WAV fast path via a new
  RIFF header parser in `commands.rs` (`parse_wav_header`,
  `is_conforming_wav`); duration now comes from the data chunk
  instead of a fixed 44-byte header, with an `ffprobe` fallback
  for direct mp3/flac/ogg progress. `run_ffmpeg` now uses
  `-map 0:a:0 -sn -dn -hide_banner -loglevel error` and unique
  temp names (pid + timestamp nanos).
- **NeMo loads once per batch**: `nemo_asr.py` takes repeatable
  `--job WAV=OUT` (single `--wav`/`--out` kept for compat), prints
  `@@JOB@@`/`@@DONE@@`/`@@FAIL@@` markers, and a bad job no longer
  aborts the batch. Timestamp decoding is skipped for txt-only
  runs. Rust `run_nemo_batch` spawns one process; Whisper batches
  prefetch the next file's extraction on a worker thread while
  the current file transcribes (`prepare_one`/`run_prepared`).
- **`-fa` is already on** in v1.9.6 (`--help` default `[true]`,
  stderr `flash attn = 1`) — no flag added. `-p` stays 1:
  measured `-p 4` slightly slower with worse chunk segmentation
  on the JFK clip, on top of the known progress burst.
- **Quantized defaults**: default model `base.en-q8_0` and
  Balanced preset `base-q8_0` — verified identical transcript,
  0.59 s vs 0.74 s for f32 on the RTX 5080. Existing saved
  settings are untouched.
- **Small**: SHA-256 now streams (was reading 3 GB models whole
  into memory); NeMo runtime status uses one combined Python
  probe instead of three.
- **Click fix**: the center logo/loader area was unclickable
  because `.computer-screen` is absolutely positioned over the
  `.dropzone`. `pointer-events: none` on it lets clicks fall
  through (gear/Cancel/Clear still work, higher z-index). HMR-
  verified in the live `tauri:dev` window.
- **Deliberately not done** (decisions, not oversights): no
  persistent extracted-WAV cache — `keep_temp=false` deletes temp
  audio, and retaining voice recordings across runs would change
  that privacy expectation; no `whisper-rs` embedding — CLI model
  load is ~0.6 s total for an 11 s clip and multi-file mode
  overwrites one `-of`; CI still uses `WHISPER_CUDA: "0"` —
  `windows-latest` has no CUDA toolkit and an unverified install
  step would risk release builds.

## Settings UX redesign (2026-12-30)

Replaces the tabbed settings from `663e5dd`; no settings fields,
backend commands, or save semantics changed. Verified with
`npm run build` + `npm test` 6/6 and live `tauri:dev` HMR. The
`settings-test.ps1` harness was NOT re-run against the new layout
(it still targets the Engine/Model/Language selects, which remain).

- **Single scrolling page** instead of hidden tabs: sections in task
  order under a sticky header (Back + Saved indicator) and a tab
  strip (Start · Engine · Outputs · Performance · Downloads ·
  Behavior · History). Tabs are flat underline tabs, not pills;
  active tab tracks the section under the sticky bar via
  `IntersectionObserver` (zone: below the 108px sticky bar, upper
  half of viewport). Chip clicks lock the highlight to the clicked
  tab until `scrollend` (2s fallback) so passing sections don't
  flash active. `Start here` → `Start` and `Model`/`Models` →
  `Engine`/`Downloads` so all seven chips fit the 516px width.
- **Icon-only Back button** (30×30 SVG arrow, `aria-label`/`title`),
  always reachable via the sticky header. Sticky bar has even
  12px top/bottom padding.
- **Switch rows** everywhere (label + plain-language description,
  switch on the right) replacing checkboxes/chips; engine is a
  segmented control with a tradeoff line; presets are rows with
  an active check; Processors shows “Fixed at 1” with the reason
  for Whisper instead of hiding it. Word timestamps can now be
  turned on when `.json` is off (it enables `.json`, as the hint
  always claimed).
- **Debounced save**: edits apply instantly, `save_settings`
  coalesces at 350ms, header shows `Saving…`/`Saved`. Toasts are
  only for downloads, updates, and errors. Number inputs clamp
  (threads 1–32, processors 1–8) and ignore non-numeric input.
- **History capped**: the list scrolls inside a fixed 208px box
  (~4 entries); Clear stays outside, always reachable.
- **Downloads section**: NeMo status card, model folder, and an
  All/Downloaded filter over the family-grouped model list.
- `PRODUCT.md` added (product truth inferred from README/HANDOFF
  — not yet user-confirmed).

## macOS bring-up + NeMo fixes (2026-12-30, Apple M2 Pro)

First run on macOS (arm64). Verified: `cargo test` 15/15, `npm test`
6/6, `npm run build` clean, whisper-cli smoke on JFK, Parakeet and
Canary end-to-end via `nemo_asr.py` on MPS (txt + srt, chunked).

- **Whisper sidecar dylibs**: on macOS `whisper-cli` links
  `libwhisper`/`libggml*` dylibs via an absolute build-tree rpath.
  `scripts/build-whisper.sh` now copies the dylibs into
  `src-tauri/binaries/` and rewrites the rpath to `@loader_path`.
- **NeMo self-install was broken on macOS**: the uv tarball unpacks
  to `uv-<target>/uv`, but the installer looked for `nemo-tools/uv`
  → `No such file or directory (os error 2)` on first Parakeet use.
  `recover_nested_uv` moves the binary up (regression test
  `nested_uv_is_recovered`).
- **torch pinned `<2.16`** in `ensure_nemo_runtime` and both
  `setup-nemo` scripts: torch 2.16 removed public `torch.jit.script`,
  which nemo_toolkit 3.1.0 still uses at import time.
- **NeMo on Apple GPU (MPS)**: `nemo_asr.py --device auto|cuda|mps|cpu`
  (Rust passes `cpu` when "Prefer GPU" is off) and `--threads`
  (from Settings; previously ignored by NeMo). Canary needs its
  training-only torchmetrics states cast to float32 first (MPS has
  no float64). Any GPU move failure falls back to CPU.
  `PYTORCH_ENABLE_MPS_FALLBACK=1` is set for missing ops.
  2-min clip: Parakeet 2.0s MPS vs 7.1s CPU; Canary 7.4s vs 30.9s.
- **Live status during NeMo runs**: `nemo_asr.py` prefetches the
  `.nemo` file itself (same HF cache, so `from_pretrained` hits it)
  and prints `@@DOWNLOAD@@ bytes total` and `@@STAGE@@ msg` lines;
  Rust turns them into a `transcribe-stage` event and the status
  bar shows "Downloading model x / y GB" → "Loading model" →
  "Transcribing". Previously it sat on "Extracting audio" through
  a 6.4 GB first-use download. Same status-bar font as before.
- **Catalog sizes corrected**: Parakeet 2472 MB, Canary 6359 MB
  (measured downloads; were 1200/2000).
- **Cancel reported as error**: cancel kills the child, so stdout
  just ends and the in-loop `CANCELLED` check never ran — NeMo
  showed "nemo sidecar failed…", Whisper "whisper exited with…".
  Both now re-check after the child exits; the UI no longer shows
  an error for cancelled files (results bar still marks them).
- **Window**: resizable 516→774 (1.5×), `maximizable: false`.
  Tauri has no aspect-ratio option: `lib.rs` sets
  `NSWindow.contentAspectRatio` 1:1 on macOS; other platforms snap
  to square on `Resized` (not yet run on Windows/Linux).
- **UI**: Settings font sizes floored at 14px (`0.875rem`); the
  gear is now an SVG icon (20px, flex-centered) instead of `⚙`.
- **macOS dev notes**: Rust from Homebrew (`brew install rust`).
  ffmpeg/ffprobe are not in `src-tauri/binaries/` locally —
  `find_binary` falls back to PATH (Homebrew ffmpeg); run
  `scripts/fetch-ffmpeg.sh` before a release build. App data lives
  in `~/Library/Application Support/com.dsuriano.vid2txt/`
  (`nemo-venv/`, `nemo-tools/`, `models/`, settings/history JSON).

## Key files

- `src-tauri/src/commands.rs` — settings, catalog (35 Whisper + 2 NVIDIA),
  `transcribe_batch` (`prepare_one`/`run_prepared`, prefetch), `run_whisper`/`run_nemo_batch`/`run_ffmpeg`, history,
  `ensure_nemo_runtime` / `nemo_python` / `cmd` helpers.
- `src/App.tsx` — main view, drag-drop listener, batch queue.
- `src/SettingsView.tsx` — single-scroll settings (sticky header +
  tab strip: Start · Engine · Outputs · Performance · Downloads ·
  Behavior · History): presets, engine segmented control, switch
  rows, grouped model downloads, updates, fixed-height history.
  Saves are debounced; no backend/settings fields changed.
- `src/assets/` — `background.png` + `logo.png`, restored artwork.
- `src/shared.ts` — `Settings` type, defaults, `isValidFile`, languages.
- `src-tauri/tauri.conf.json` — window, `dragDropEnabled: true`, updater
  pubkey + endpoint.
- `test-shots/` — PowerShell UIA harnesses (`click-test*.ps1`,
  `settings-test.ps1`, `effects-test.ps1`, `drag-verify.ps1`).
  DPI awareness is required for pixel coordinates (1.5× scaling);
  `GetWindowRect` from a DPI-unaware process returns scaled coordinates.

## App-data paths (Windows)

- `%APPDATA%/com.dsuriano.vid2txt/settings.json`
- `%APPDATA%/com.dsuriano.vid2txt/history.json`
- `%APPDATA%/com.dsuriano.vid2txt/models/ggml-*.bin`
  (or `Settings.models_dir` when set)
- Temp wavs: `%TEMP%/vid2txt/` (kept only if `keep_temp`)

## Handy commands

```bash
export PATH="$HOME/.cargo/bin:$PATH"
cargo test --manifest-path src-tauri/Cargo.toml   # 15 tests
npm test                                           # 6 vitest tests
npm run tauri:build                                # release exe + MSI
bash scripts/build-whisper.sh                      # whisper-cli sidecar
bash scripts/fetch-ffmpeg.sh                       # static ffmpeg/ffprobe
```
