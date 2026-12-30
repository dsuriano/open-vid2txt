#!/usr/bin/env bash
# Download a static ffmpeg (+ffprobe) into src-tauri/binaries/ for the
# current platform. Windows/Linux: BtbN builds. macOS: built from source
# (BtbN dropped macOS builds; no maintained static download exists).
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p src-tauri/binaries

if [ "$(uname -s)" = "Darwin" ]; then
  # Static build from source. nasm is optional (configure works without it).
  command -v nasm >/dev/null 2>&1 || brew install nasm || true
  rm -rf ffmpeg-src
  git clone --depth 1 https://github.com/FFmpeg/FFmpeg.git ffmpeg-src
  cd ffmpeg-src
  # --disable-autodetect: the CI runner has Homebrew installed, and
  # configure would otherwise auto-enable libxcb/libX11, producing a
  # binary that aborts on launch (dyld can't find /opt/homebrew libs).
  ./configure --prefix=/tmp/ffmpeg-install --enable-static --disable-shared \
    --disable-doc --disable-debug --disable-ffplay --disable-network \
    --disable-autodetect
  make -j"$(sysctl -n hw.ncpu)"
  make install
  cp /tmp/ffmpeg-install/bin/ffmpeg /tmp/ffmpeg-install/bin/ffprobe ../src-tauri/binaries/
  cd ..
  rm -rf ffmpeg-src
  ls -lh src-tauri/binaries/
  exit 0
fi

case "$(uname -s)-$(uname -m)" in
  MINGW*|MSYS*|CYGWIN*) ASSET="ffmpeg-master-latest-win64-gpl.zip" ;;
  Linux-aarch64)        ASSET="ffmpeg-master-latest-linuxarm64-gpl.tar.xz" ;;
  *)                    ASSET="ffmpeg-master-latest-linux64-gpl.tar.xz" ;;
esac
URL="https://github.com/BtbN/FFmpeg-Builds/releases/download/latest/$ASSET"
echo "fetching $ASSET"
# Repo-relative download: /tmp resolves differently between Git Bash
# and Python on Windows.
curl -fL -o ffmpeg-dist "$URL"
case "$ASSET" in
  *.zip)
    # Any Python 3 works for the unzip: python, python3, or the py launcher.
    PYBIN="$(command -v python || command -v python3 || command -v py || true)"
    [ -n "$PYBIN" ] || { echo "error: python is required to unzip the ffmpeg download"; exit 1; }
    "$PYBIN" - <<PY
import zipfile
z = zipfile.ZipFile("ffmpeg-dist")
for n in z.namelist():
    if n.endswith(("ffmpeg.exe", "ffprobe.exe", "/ffmpeg", "/ffprobe")):
        dest = "src-tauri/binaries/" + n.split("/")[-1]
        open(dest, "wb").write(z.read(n))
        print("extracted", dest)
PY
    ;;
  *.tar.xz)
    tar -xJf ffmpeg-dist -C /tmp --strip-components=2 --wildcards '*/ffmpeg' '*/ffprobe'
    cp /tmp/ffmpeg /tmp/ffprobe src-tauri/binaries/
    ;;
esac
rm -f ffmpeg-dist
ls -lh src-tauri/binaries/
