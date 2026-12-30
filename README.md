# vid2txt

The easiest app for transcribing video (and audio) — free, offline, and open source (MIT).

Drag & drop a file. vid2txt extracts the audio with ffmpeg and transcribes it locally with Whisper (CPU or GPU, quantized models available). No accounts, no license keys, no cloud — your audio never leaves your machine. The only network use is downloading models and checking for updates.

## Features

- **Batch queue** — drop many files; they transcribe one after another with per-file status.
- **Settings view** — engine, model (all Whisper sizes incl. quantized + large-v3-turbo), language (auto-detect or all ~99 Whisper languages), threads/processors, GPU preference, translate-to-English, initial prompt, output formats (.txt/.vtt/.srt/.json, word timestamps), overwrite and temp-file handling.
- **History** — recent transcriptions kept locally (last 50).
- **NVIDIA models** — Parakeet (English) and Canary 1B v2 (multilingual) run through a NeMo Python sidecar (`src-tauri/engines/nemo_asr.py`). The runtime **installs itself**: on first use the app downloads `uv`, Python 3.12, PyTorch (CUDA when an NVIDIA GPU is detected, otherwise CPU) and `nemo_toolkit[asr]` into the app-data folder — no terminal, no manual setup. Whisper models likewise download automatically on first use, and the status bar shows NVIDIA model downloads and loading as they happen. NVIDIA models use the GPU when available: CUDA on NVIDIA GPUs, Metal (MPS) on Apple Silicon, otherwise CPU. (Developers can still pre-create a venv with `pwsh scripts/setup-nemo.ps1 -Cuda`.)
- **Auto-update** — checks GitHub Releases for new versions. Builds are **unsigned** (no Apple/Windows code signing).

## Tech

Tauri 2 (Rust) + React + Vite. Whisper runs as a pinned `whisper.cpp` CLI sidecar; ffmpeg is bundled as a sidecar binary. NVIDIA models run as a NeMo Python sidecar. Models download on demand into the app-data directory (Whisper) or the Hugging Face cache (NVIDIA) — they are not bundled in the installer.

## Develop

```bash
npm install
bash scripts/build-whisper.sh   # builds the whisper sidecar for this machine
npm run tauri:dev               # needs Rust + the whisper sidecar
```

macOS: install Rust with `brew install rust` (or rustup). The whisper build script also copies the Metal/ggml dylibs next to `whisper-cli`. ffmpeg is picked up from `PATH` (e.g. Homebrew) during development; run `bash scripts/fetch-ffmpeg.sh` to bundle it for release builds.

Windows: run the scripts from Git Bash (`scripts/build-whisper.sh`, `scripts/fetch-ffmpeg.sh` — the ffmpeg script needs a Python 3 on PATH to unzip the download) and build the whisper sidecar with `WHISPER_VULKAN=1` for GPU acceleration without CUDA DLLs.

Linux: install the Tauri prerequisites first (`pkg-config build-essential libglib2.0-dev libgtk-3-dev libwebkit2gtk-4.1-dev libayatana-appindicator3-dev librsvg2-dev` on Debian/Ubuntu; add `libvulkan-dev glslc patchelf` for a `WHISPER_VULKAN=1` GPU build).

## Install (prebuilt releases)

Builds are unsigned:

- **macOS** (Apple Silicon only): after opening the .dmg, run `xattr -dr com.apple.quarantine /Applications/vid2txt.app` once, or right-click → Open.
- **Windows**: click "More info" → "Run anyway" on the SmartScreen prompt.
- **Linux**: `.deb`, `.rpm`, and `.AppImage` artifacts are published.

Optional NVIDIA runtime: the app installs it automatically on first Parakeet/Canary use; `bash scripts/setup-nemo.sh --cuda` (Python 3.12 venv in `.nemo-venv/`) remains for development.

Rust unit tests: `cargo test --manifest-path src-tauri/Cargo.toml`

## Releases

Tag a `v*` release — GitHub Actions builds macOS (arm64), Windows (x64) and Linux (x64) and publishes artifacts. Windows/Linux whisper sidecars are built with the Vulkan backend (GPU-accelerated on NVIDIA/AMD/Intel); macOS uses Metal. The updater public key is already in `src-tauri/tauri.conf.json`; the encrypted private key (`updater-private.key`, gitignored) must be stored as the `TAURI_SIGNING_PRIVATE_KEY` repo secret (plus `TAURI_SIGNING_PRIVATE_KEY_PASSWORD` if set) or builds are unsigned and the updater cannot install them.

## License

MIT — see [LICENSE](LICENSE). Copyright (c) 2023 David Suriano.
