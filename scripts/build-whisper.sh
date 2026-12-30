#!/usr/bin/env bash
# Build the whisper.cpp sidecar for the current platform into src-tauri/binaries/.
# GPU: Metal on macOS (default), CUDA on Linux/Windows when WHISPER_CUDA=1,
# Vulkan on Linux/Windows when WHISPER_VULKAN=1 (needs a Vulkan SDK + glslc;
# accelerates NVIDIA/AMD/Intel without CUDA DLLs).
set -euo pipefail
cd "$(dirname "$0")/.."
VER="${WHISPER_CPP_VERSION:-v1.9.6}"
rm -rf whisper.cpp
git clone --depth 1 --branch "$VER" https://github.com/ggerganov/whisper.cpp.git
extra=()
[ "$(uname -s)" = "Darwin" ] && extra+=(-DWHISPER_METAL=ON)
# x86_64: never probe the build machine. GGML_NATIVE=ON (the default)
# runs FindSIMD on the CI runner's CPU and bakes in /arch:AVX512, which
# crashes with 0xc000001d (illegal instruction) at backend init on any
# CPU without AVX-512 — e.g. Intel Arrow Lake — before GPU code runs,
# so the coopmat2 env vars and the CPU fallback never get a chance.
# Pin the AVX2 baseline instead (Haswell and later).
[ "$(uname -m)" = "x86_64" ] && extra+=(-DGGML_NATIVE=OFF -DGGML_AVX2=ON)
if [ "${WHISPER_CUDA:-0}" = "1" ]; then
  extra+=(-DGGML_CUDA=ON)
  # CUDA 13 CCCL requires MSVC's standard preprocessor.
  [ "$(uname -s)" != "Darwin" ] && extra+=("-DCMAKE_CUDA_FLAGS=-Xcompiler /Zc:preprocessor")
fi
if [ "${WHISPER_VULKAN:-0}" = "1" ]; then
  extra+=(-DGGML_VULKAN=ON)
fi
cmake -S whisper.cpp -B whisper.cpp/build -DCMAKE_BUILD_TYPE=Release "${extra[@]}"
cmake --build whisper.cpp/build --config Release --target whisper-cli -j"$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)"
mkdir -p src-tauri/binaries
# Windows MSVC puts the binary in build/bin/Release/ (plus .dlls); other
# generators put it in build/bin/. Copy the binary and every DLL alongside it.
shopt -s nullglob
for d in whisper.cpp/build/bin/Release whisper.cpp/build/bin; do
  [ -d "$d" ] || continue
  for f in "$d"/whisper-cli "$d"/whisper-cli.exe "$d"/*.dll "$d"/*.so "$d"/*.so.*; do
    [ -f "$f" ] && cp "$f" src-tauri/binaries/ && echo "copied $f"
  done
done
if [ "$(uname -s)" = "Linux" ] && ls src-tauri/binaries/*.so* >/dev/null 2>&1; then
  # Bundle-local lookup: whisper-cli must find the copied libggml*.so.
  command -v patchelf >/dev/null 2>&1 && patchelf --set-rpath '$ORIGIN' src-tauri/binaries/whisper-cli
fi
if [ "$(uname -s)" = "Darwin" ]; then
  build_bin="$(cd whisper.cpp/build/bin && pwd)"
  rm -f src-tauri/binaries/*.dylib
  cp -R whisper.cpp/build/bin/*.dylib src-tauri/binaries/
  for f in src-tauri/binaries/whisper-cli src-tauri/binaries/*.dylib; do
    [ -L "$f" ] && continue
    if ! install_name_tool -rpath "$build_bin" "@loader_path" "$f" 2>/dev/null; then
      install_name_tool -add_rpath "@loader_path" "$f"
    fi
  done
fi
ls -lh src-tauri/binaries/ | head -20
echo "whisper sidecar ready: src-tauri/binaries/"
