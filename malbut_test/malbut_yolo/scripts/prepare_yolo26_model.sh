#!/usr/bin/env bash
set -euo pipefail

# Export the official YOLO26n detection weights to a portable FP32 ONNX model.

cache_root="${XDG_CACHE_HOME:-$HOME/.cache}/malbut_perception"
export_env="$cache_root/yolo26-export-env"
runtime_root="$cache_root/yolo26-runtime"
runtime_site="$runtime_root/site-packages"
model_path="$cache_root/yolo26n.onnx"
weights_url="https://github.com/ultralytics/assets/releases/download/v8.4.0/yolo26n.pt"
weights_sha256="9b09cc8bf347f0fc8a5f7657480587f25db09b34bf33b0652110fb03a8ad4fef"

mkdir -p "$cache_root"
temporary_root="$(mktemp -d /tmp/malbut-yolo26.XXXXXX)"
trap 'rm -rf "$temporary_root"' EXIT

weights="$temporary_root/yolo26n.pt"
curl --fail --location --retry 3 --output "$weights" "$weights_url"
echo "$weights_sha256  $weights" | sha256sum --check

if [[ ! -x "$export_env/bin/python" || ! -x "$export_env/bin/pip" ]]; then
  # `python -m venv` can leave an executable Python symlink behind when the
  # distro's ensurepip package is missing. Treat that partial directory as
  # invalid so the next run repairs it after python3-venv is installed.
  rm -rf -- "$export_env"
  if ! python3 -m venv "$export_env"; then
    echo "Install python3-venv, then run this script again." >&2
    exit 1
  fi
  "$export_env/bin/pip" install --upgrade pip
fi

if ! "$export_env/bin/python" - <<'PY'
import numpy
import onnxruntime
import onnxslim
import torch
import torchvision
import ultralytics
PY
then
  "$export_env/bin/pip" install \
    --index-url https://download.pytorch.org/whl/cpu \
    'torch==2.5.1' 'torchvision==0.20.1'
  "$export_env/bin/pip" install \
    'numpy==1.26.4' \
    'ultralytics==8.4.55' \
    'onnx==1.20.1' \
    'onnxslim==0.1.82' \
    'onnxruntime==1.23.2'
fi

# Keep inference dependencies separate from the Ultralytics export
# environment.  The exporter installs opencv-python, whose bundled Qt plugin
# path can break RViz when the whole environment is added to PYTHONPATH.
if ! PYTHONPATH="$runtime_site" python3 - <<'PY'
import numpy
import onnxruntime
PY
then
  runtime_stage="$temporary_root/runtime-site"
  "$export_env/bin/pip" install \
    --target "$runtime_stage" \
    'numpy==1.26.4' \
    'onnxruntime==1.23.2'
  rm -rf -- "$runtime_root"
  mkdir -p -- "$runtime_root"
  mv -- "$runtime_stage" "$runtime_site"
fi

"$export_env/bin/python" - "$weights" <<'PY'
from pathlib import Path
import sys

from ultralytics import YOLO


weights = Path(sys.argv[1])
exported = YOLO(str(weights)).export(
    format='onnx',
    imgsz=640,
    opset=12,
    simplify=True,
    dynamic=False,
    end2end=True,
    device='cpu',
)
print(f'Exported model: {exported}')
PY

exported="$temporary_root/yolo26n.onnx"
"$export_env/bin/python" - "$exported" <<'PY'
from pathlib import Path
import sys

import numpy as np
import onnxruntime as ort


path = Path(sys.argv[1])
session = ort.InferenceSession(
    str(path), providers=['CPUExecutionProvider']
)
input_name = session.get_inputs()[0].name
output = session.run(
    None,
    {input_name: np.zeros((1, 3, 640, 640), dtype=np.float32)},
)[0]
if output.shape != (1, 300, 6):
    raise RuntimeError(
        f'unexpected {path.name} output shape: {output.shape}'
    )
if not np.all(np.isfinite(output)):
    raise RuntimeError(f'{path.name} output contains non-finite values')
print(
    f'Validated {path.name} with ONNX Runtime {ort.__version__}: '
    f'output={output.shape}'
)
PY

install -m 0644 "$exported" "$model_path"
sha256sum "$model_path"
echo "Prepared detection model: $model_path"
