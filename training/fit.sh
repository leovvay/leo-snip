#!/bin/bash
# Recreate the local model profile. Use a fresh output directory for each run.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT="${1:-$ROOT/build/ocr-model}"
BASE="${LEO_SNIP_BASE:-$HOME/Library/Application Support/leo-snip/venv/lib/python3.12/site-packages/rapidocr/models/lite}"
UV="${UV:-$HOME/.local/bin/uv}"
[[ "$OUTPUT" = /* ]] || OUTPUT="$PWD/$OUTPUT"
[[ "$BASE" = /* ]] || BASE="$PWD/$BASE"
if [ ! -f "$BASE/rec.onnx" ]; then
    echo "Missing base weights. Run scripts/setup-venv.sh or set LEO_SNIP_BASE." >&2
    exit 1
fi
if [ -e "$OUTPUT" ]; then
    echo "Keeping $OUTPUT. Pass a new output directory to training/fit.sh." >&2
    exit 1
fi

mkdir -p "$ROOT/build"
RUN="$(mktemp -d "$ROOT/build/finetune.XXXXXXXX")"
echo "Checkpoints and training history: $RUN"
"$UV" venv --no-project --python 3.12 "$RUN/venv"
PY="$RUN/venv/bin/python"
"$UV" pip install --python "$PY" -r "$ROOT/training/requirements.txt"
cd "$ROOT"

"$PY" -B training/train_detector.py --base "$BASE" --output "$RUN/detector"
"$PY" -B training/train.py --base "$BASE" --output "$RUN/standard"
"$PY" -B training/train.py --base "$BASE" --output "$RUN/deep" --depth 10 --lr .00012 --count 24000
"$PY" -B training/train.py --base "$BASE" --output "$RUN/faint" --faint --lr .00018 --count 24000 --epochs 1
"$PY" -B training/train.py --base "$BASE" --output "$RUN/mixed" --faint --mixed --lr .00015 --count 24000 --epochs 2

# Average parameter tensors at training time. Inference still
# uses exactly one detector and one Latin/Cyrillic recognizer.
"$PY" -B training/export.py --base "$BASE" --output "$RUN/combined" \
    --recognizer "$RUN/faint/epoch-1.onnx" "$RUN/standard/epoch-3.onnx" \
                 "$RUN/deep/epoch-3.onnx" "$BASE/rec.onnx" \
    --detector "$RUN/detector/step-600.onnx"
"$PY" -B training/export.py --base "$BASE" --output "$RUN/letters" \
    --recognizer "$RUN/combined/rec.onnx" "$RUN/mixed/epoch-2.onnx" \
    --detector "$RUN/detector/step-600.onnx"
"$PY" -B training/shortcuts.py --source "$RUN/letters" --output "$OUTPUT"
"$PY" -I -B Resources/helper/model_profile.py "$OUTPUT"
