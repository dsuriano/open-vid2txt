#!/usr/bin/env bash
# Install the optional NVIDIA NeMo runtime into .nemo-venv (Python 3.12).
# Whisper does not need this. NVIDIA models (Parakeet / Canary) do.
# Usage: bash scripts/setup-nemo.sh [--cuda]
set -euo pipefail
cd "$(dirname "$0")/.."
uv python install 3.12
uv venv --python 3.12 .nemo-venv
if [ "${1:-}" = "--cuda" ]; then
  uv pip install --python .nemo-venv/bin/python "torch<2.16" --index-url https://download.pytorch.org/whl/cu128
else
  uv pip install --python .nemo-venv/bin/python "torch<2.16"
fi
uv pip install --python .nemo-venv/bin/python "nemo_toolkit[asr]"
uv pip install --python .nemo-venv/bin/python pyyaml
# nemo_toolkit pulls a CPU torch from PyPI — put the CUDA build back on top.
if [ "${1:-}" = "--cuda" ]; then
  uv pip install --python .nemo-venv/bin/python --reinstall "torch<2.16" --index-url https://download.pytorch.org/whl/cu128
fi
.nemo-venv/bin/python -c "import nemo, torch; print('NeMo runtime ready:', torch.__version__, 'cuda:', torch.cuda.is_available())"
