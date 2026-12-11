"""Fine-tune an Indra CTC recognizer on synthetic UI or manually transcribed line crops."""

import argparse
import hashlib
import itertools
import json
import random
import shutil
import time
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F
from lines import examples, labeled_lines
from rapidfuzz.distance import Levenshtein
from recognizer import BASE_SHA256, Recognizer

HERE = Path(__file__).resolve().parent


def read_data(args, model):
    # Split by transcription so different fonts or backgrounds of a line stay together.
    sources = []
    if args.count:
        sources.extend(examples(args.text, args.count, args.seed, args.faint, args.mixed))
    if args.lines:
        sources.extend(labeled_lines(args.lines))
    train, dev = [], []
    for text, line in sources:
        try:
            letters = [model.ids[ch] for ch in text]
        except KeyError as error:
            raise ValueError(f"Character outside the pinned vocabulary: {error}") from None
        steps = len(letters) + sum(a == b for a, b in itertools.pairwise(letters))
        if steps > (line.shape[1] + 3) // 4:
            raise ValueError(f"Too narrow for CTC ({line.shape[1]} pixels, {steps} steps)")
        is_dev = int.from_bytes(hashlib.sha256(text.encode()).digest()[:4], "big") % 10 == 0
        (dev if is_dev else train).append((line, text, letters))
    if not train or not dev:
        raise ValueError("Provide enough distinct training lines for both partitions")
    return train, dev


def batches(rows, batch, rng=None):
    if rng:
        rng.shuffle(rows)
    rows.sort(key=lambda v: v[0].shape[1] // 96)
    chunks = [rows[i : i + batch] for i in range(0, len(rows), batch)]
    if rng:
        rng.shuffle(chunks)
    for chunk in chunks:
        widths = [v[0].shape[1] for v in chunk]
        padded = (max(widths) + 7) // 8 * 8
        images = np.zeros((len(chunk), 1, 32, padded), dtype=np.float32)
        for i, (line, _, _) in enumerate(chunk):
            images[i, 0, :, : line.shape[1]] = 1 - line.astype(np.float32) / 255
        yield torch.from_numpy(images), torch.tensor(widths), chunk


@torch.no_grad()
def evaluate(model, dev, batch):
    edits = chars = exact = 0
    for images, widths, chunk in batches(dev, batch):
        logits, lengths = model(images, widths)
        guesses = logits.argmax(-1)
        for seq, n, (_, text, _) in zip(guesses, lengths, chunk):
            ids = torch.unique_consecutive(seq[:n]).tolist()
            guess = "".join(model.tokens[k] for k in ids).strip()
            d = Levenshtein.distance(text, guess)
            edits += d
            chars += len(text)
            exact += int(not d)
    return {"lines": len(dev), "edits": edits, "chars": chars, "exact": exact, "cer": round(edits / chars, 6)}


def run(args):
    started = time.monotonic()
    torch.set_num_threads(args.threads)
    torch.manual_seed(args.seed)
    rng = random.Random(args.seed)
    model = Recognizer(args.base, args.depth)
    args.output.mkdir(parents=True, exist_ok=False)
    shutil.copyfile(args.base / "LICENSE", args.output / "LICENSE")
    (args.output / "NOTICE").write_text(
        "Modified by Leo Snip for screen text. Fine-tuned the Indra OCR CTC recognizer "
        "from Datalab (https://huggingface.co/datalab-to/indra-ocr, revision "
        "ed345c7f158eddbc7dee0c6a7269afb75a94f7e8). Original weights copyright Datalab. "
        "The modified model is distributed under the enclosed modified OpenRAIL-M license.\n"
    )
    print("Rendering and loading line crops", flush=True)
    train, dev = read_data(args, model)
    params = [p for p in model.parameters() if p.requires_grad]
    # Keep unrelated output rows fixed. The complete vocabulary participates in
    # decoding during development evaluation and native inference.
    active = sorted({0} | {k for _, _, ids in train for k in ids})
    classes = torch.tensor(active)
    lookup = {num: i for i, num in enumerate(active)}
    opt = torch.optim.AdamW(params, lr=args.lr, weight_decay=0)
    info = {
        "base": BASE_SHA256,
        "seed": args.seed,
        "batch": args.batch,
        "lr": args.lr,
        "depth": args.depth,
        "training_lines": len(train),
        "development_lines": len(dev),
        "distinct_training_texts": len({r[1] for r in train}),
        "active_classes": len(active),
        "synthetic_lines": args.count,
        "faint": args.faint,
        "mixed": args.mixed,
        "pytorch": str(torch.__version__),
        "threads": args.threads,
    }
    print(json.dumps(info), flush=True)
    history = []

    def record(epoch, loss=None):
        data = evaluate(model, dev, args.batch)
        data.update(epoch=epoch, loss=loss, elapsed=round(time.monotonic() - started, 2))
        if epoch:
            dest = args.output / f"epoch-{epoch}.onnx"
            model.save(dest)
            data["sha256"] = hashlib.sha256(dest.read_bytes()).hexdigest()
        history.append(data)
        print(json.dumps(data), flush=True)
        (args.output / "training.json").write_text(json.dumps(dict(info, history=history), indent=2) + "\n")

    record(0)
    for epoch in range(1, args.epochs + 1):
        loss_sum = 0
        for step, (images, widths, chunk) in enumerate(batches(train, args.batch, rng), 1):
            labels = torch.tensor([lookup[k] for _, _, ids in chunk for k in ids])
            sizes = torch.tensor([len(row[2]) for row in chunk])
            opt.zero_grad(set_to_none=True)
            logits, lengths = model(images, widths, classes)
            scores = logits.log_softmax(-1).transpose(0, 1)
            loss = F.ctc_loss(scores, labels, lengths, sizes, blank=0)
            loss.backward()
            torch.nn.utils.clip_grad_norm_(params, max_norm=1.0, error_if_nonfinite=True)
            opt.step()
            loss_sum += loss.item() * len(chunk)
            if step % 100 == 0:
                print(f"epoch {epoch}, step {step}, {time.monotonic() - started:.1f} s", flush=True)
        record(epoch, round(loss_sum / len(train), 7))


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--base", required=True, type=Path, help="Pinned RapidOCR Lite models/lite directory")
    cli.add_argument("--output", required=True, type=Path, help="A new folder for the resulting weights")
    cli.add_argument("--lines", type=Path, help="Optional directory of transcribed single-line PNG/TXT pairs")
    cli.add_argument("--faint", action="store_true", help="Render more very low contrast text")
    cli.add_argument(
        "--mixed", action="store_true", help="Include more mixed-script labels and technical symbols"
    )
    cli.add_argument(
        "--text", type=Path, default=HERE / "text", help="UTF-8 text files for synthetic rendering"
    )
    cli.add_argument(
        "--count", type=int, default=16000, help="Number of synthetic training and development crops"
    )
    cli.add_argument("--epochs", type=int, default=3)
    cli.add_argument(
        "--depth", type=int, default=4, help="Number of final temporal blocks to update alongside the head"
    )
    cli.add_argument("--batch", type=int, default=32)
    cli.add_argument("--lr", type=float, default=0.00025)
    cli.add_argument("--threads", type=int, default=5)
    cli.add_argument("--seed", type=int, default=3917)
    run(cli.parse_args())
