# Install the optional NVIDIA NeMo runtime into .nemo-venv (Python 3.12).
# Whisper does not need this. NVIDIA models (Parakeet / Canary) do.
# Usage: pwsh scripts/setup-nemo.ps1 [-Cuda]
param([switch]$Cuda)
$ErrorActionPreference = "Stop"
Set-Location (Join-Path $PSScriptRoot "..")
uv python install 3.12
uv venv --python 3.12 .nemo-venv
if ($Cuda) {
  uv pip install --python .nemo-venv\Scripts\python.exe "torch<2.16" --index-url https://download.pytorch.org/whl/cu128
} else {
  uv pip install --python .nemo-venv\Scripts\python.exe "torch<2.16"
}
uv pip install --python .nemo-venv\Scripts\python.exe "nemo_toolkit[asr]"
uv pip install --python .nemo-venv\Scripts\python.exe pyyaml
# nemo_toolkit pulls a CPU torch from PyPI — put the CUDA build back on top.
if ($Cuda) {
  uv pip install --python .nemo-venv\Scripts\python.exe --reinstall "torch<2.16" --index-url https://download.pytorch.org/whl/cu128
}
& .nemo-venv\Scripts\python.exe -c "import nemo, torch; print('NeMo runtime ready:', torch.__version__, 'cuda:', torch.cuda.is_available())"
