# Fine-tune RapidOCR Lite for Mac screenshots

The recipe builds a local Indra profile for the native engine in `rapidocrlite==5.0.0a17`. It trains
the text detector, adapts the Latin and Cyrillic recognizer, then teaches the recognizer eight additional
keyboard symbols. Apple Vision, the script router, Chinese recognizer and reading-order weights stay unchanged.
The [measurements](../docs/benchmarks.md#local-screen-text-profile) include the weaker results.

## Recreate the profile

Run these commands from the repository root on Apple Silicon. The recipe uses macOS system fonts, AppKit,
Swift, Python 3.12 and PyTorch's MPS backend for detector training. The recognition training uses the CPU.
It reads synthetic text from [text/](text/) and never records the desktop or reads the clipboard.

1. If Leo Snip has already set up the pinned runtime, use it as the read-only source of weights. Otherwise
   run `scripts/setup-venv.sh` first. The model path can also be supplied through `LEO_SNIP_BASE` pointing
   at an existing `rapidocr/models/lite` directory. Check the [model license](#model-terms) before proceeding.
2. Train and build.

   ```sh
   training/fit.sh
   scripts/build.sh
   ```

The recipe installs its own packages with uv into `build/finetune.XXXXXXXX/venv`. The app uses its normal
Python environment. The training directory contains checkpoints and training histories. Keep the final
`build/ocr-model/` directory to include the profile on subsequent builds. The signed app has its own copy.
All generated weights are local and excluded from Git.

To keep multiple profiles, pass an unused output path. The recipe refuses to overwrite an existing export.

```sh
training/fit.sh "$PWD/build/another-profile"
LEO_SNIP_MODEL_DIR="$PWD/build/another-profile" scripts/build.sh
```

To use the stock weights from the wheel again, run `LEO_SNIP_MODEL_DIR=stock scripts/build.sh`.
This leaves all training outputs in place. A fresh checkout builds in stock mode by default.
Every build replaces `build/Leo Snip.app`. Installing the bundle is a separate step.

## What is trained

- **Detection.** [detector.py](detector.py) reconstructs the native detector with its convolutional
  feature pyramid and line geometry outputs. [train_detector.py](train_detector.py) renders 4,800 paired
  screens in 600 updates. The original detector on a clearer view provides target text probabilities
  and top and bottom distances for the same pixels on a dimmer view. Some views keep their contrast to
  retain ordinary text. No hand-labelled boxes are required.
- **Recognition.** [recognizer.py](recognizer.py) reads the original ONNX tensors, uses the same width
  mask and ten temporal blocks, and exposes the features before the final CTC classifier. [train.py](train.py)
  trains the output head and a configurable number of final blocks. The stem stays fixed. Each transcription
  is assigned to training or development by its SHA-256, so every rendering of the same text stays together
  in that run. Training computes the loss over the active characters. Decoding uses the whole vocabulary.
- **Weight averaging.** Four runs use normal, deeper, faint and mixed-script settings. The first three
  selected checkpoints and the original recognizer contribute 12.5% each to the final weights. The mixed
  checkpoint contributes 50%. [export.py](export.py) averages corresponding parameters of the same model
  and keeps the original operator sequence. At runtime there is one recognizer for these scripts.
- **Keyboard legends.** [KeyMasks.swift](KeyMasks.swift) renders 12,000 combinations and look-alikes
  with AppKit. [shortcuts.py](shortcuts.py) adds 4,000 ordinary lines. It initializes eight new classifier
  rows from visually related characters and learns only these rows. The new classes are ⌘ ⇧ ⌃ ⌥ ⇥ ↩ ⌫ ⎋.
  Their final biases are reduced to limit false insertions, especially Control in faint text. The original
  1,678 indices, including the blank, retain their meanings.

The export carries `profile.json`, the model files and their notices. The build verifies the manifest
before packaging. The helper also verifies it because selecting a [custom model directory](https://github.com/RapidAI/RapidOCRLite/blob/v5.0.0a17/python/src/rapidocr/_indra_lite.py)
bypasses the wheel's stock digest checks. Use profiles you trust. A checksum records integrity relative
to the supplied manifest. It cannot establish the origin of a new profile.

## Train on your own corrections

Use one legible text line per PNG with a UTF-8 TXT file of the same name. Preserve the true case, script
and punctuation. Leave approximately 20% of the line height above and below the ink and 30% at each end.
Keep a separate set of complete screenshots outside this training folder for evaluation. Labels for
`train.py` must fit the original character vocabulary. The keyboard stage runs after the main recognizer.

Given a training environment printed by `fit.sh`, for example with its directory in `RUN`, adapt the
original recognizer and pair it with the trained detector. The synthetic training lines remain enabled
by default. Use `--count 0` for labelled examples alone.

```sh
BASE="$HOME/Library/Application Support/leo-snip/venv/lib/python3.12/site-packages/rapidocr/models/lite"
PY="$RUN/venv/bin/python"
"$PY" training/train.py --base "$BASE" --lines /path/to/line-crops --output "$RUN/custom"
"$PY" training/export.py --base "$BASE" --recognizer "$RUN/custom/epoch-1.onnx" \
    --detector "$RUN/detector/step-600.onnx" --output "$RUN/custom-letters"
"$PY" training/shortcuts.py --source "$RUN/custom-letters" --output "$RUN/custom-profile"
LEO_SNIP_MODEL_DIR="$RUN/custom-profile" scripts/build.sh
```

Choose the checkpoint using separate development data. The example uses epoch one. Seeds and direct
dependencies are fixed, but different fonts, hardware and runtime versions can change the weights.

## Check a built app

```sh
BIN="$PWD/build/Leo Snip.app/Contents/MacOS/LeoSnip"
DIR="$(mktemp -d)"
"$BIN" --files-from /path/to/region-paths.txt --json --dump-records "$DIR"
head -1 "$DIR/rapid.jsonl"
```

Compare the `model` field with the digest printed by the build. Stock builds report `stock`.
The original first-pass output is in `rapid.jsonl`. Final clipboard text appears in each JSON result.
The dumps include recognized text, so use non-sensitive examples and a fresh directory per run.

## Model terms

The base [Indra OCR weights](https://huggingface.co/datalab-to/indra-ocr/tree/ed345c7f158eddbc7dee0c6a7269afb75a94f7e8)
are copyright Datalab. Read the [pinned modified OpenRAIL-M license](https://github.com/RapidAI/RapidOCRLite/blob/v5.0.0a17/python/src/rapidocr/models/lite/LICENSE)
and [notice](https://github.com/RapidAI/RapidOCRLite/blob/v5.0.0a17/python/src/rapidocr/models/lite/NOTICE).
The terms include use restrictions, attribution, distribution and share-alike requirements covering
derivatives and output. A trained app contains model files. Keep the license and modification notice with
the export and review the terms before sharing or deploying it.
