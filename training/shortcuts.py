"""Append macOS keyboard tokens to a trained Indra profile, preserving all old logits."""

import argparse
import hashlib
import io
import json
import random
import shutil
import string
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np
import onnx
import torch
import torch.nn.functional as F
from lines import examples, normalize
from onnx import numpy_helper
from PIL import Image
from recognizer import Recognizer
from torch import nn
from train import batches

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "Resources" / "helper"))
from model_profile import FILES, verify

sys.path.pop(0)

# The character at the right seeds a new classifier with roughly similar visual features.
SEED_GLYPHS = {"⌘": "8", "⇧": "↑", "⌃": "^", "⌥": "X", "⇥": "→", "↩": "←", "⌫": "←", "⎋": "O"}
# Shortcut crops are deliberately overrepresented during training. Restore a
# conservative prior for normal screen text. Control resembles a small caret
# or the top of a letter and was the main source of false insertions.
PENALTY = {"⌘": 9, "⇧": 10, "⌃": 18, "⌥": 11, "⇥": 9, "↩": 10, "⌫": 10, "⎋": 10}
MODIFIERS = ("⌘", "⌘", "⇧⌘", "⌥⌘", "⌃⌘", "⌃⇧", "⇧⌥", "⇧", "⌥", "⌃", "⌃⌥⌘", "⌥⇧⌘")
LEGENDS = string.ascii_uppercase + "0123456789[];.,/+-=←→↑↓"


def key_crops(rng, count):
    specs = []
    for _ in range(count):
        p = rng.random()
        if p < 0.62:
            text = rng.choice(MODIFIERS) + rng.choice(LEGENDS)
        elif p < 0.80:
            text = rng.choice(("", "", "⌘", "⇧", "⌃", "⌥")) + rng.choice("⇥↩⌫⎋")
        else:
            text = "".join(rng.choices("08XKOH@#+*^<>%[]()$&=→↑" + string.ascii_letters, k=rng.randint(2, 6)))
        if rng.random() < 0.12:
            text = rng.choice(("Align ", "Find ", "Save ", "Sort ", "Track ", "Move ", "View ")) + text
        specs.append(
            {
                "text": text,
                "size": rng.randint(10, 17),
                "scale": rng.choice([1, 2]),
                "mono": rng.random() < 0.54,
                "bold": rng.random() < 0.14,
            }
        )
    rendered = subprocess.run(
        ["swift", str(HERE / "KeyMasks.swift")],
        input=json.dumps(specs).encode(),
        stdout=subprocess.PIPE,
        check=True,
    )
    stream = io.BytesIO(rendered.stdout)
    for spec in specs:
        n = int.from_bytes(stream.read(4), "little")
        with Image.open(io.BytesIO(stream.read(n))) as mask:
            img = mask.convert("L")
        img = img.crop(img.getbbox())
        h = max(img.height, spec["size"] * spec["scale"] * 0.68)
        x = round(h * rng.uniform(0.26, 0.53))
        y = round(h * rng.uniform(0.12, 0.38))
        bottom = round(h * rng.uniform(0.12, 0.38))
        paper, ink = rng.randint(200, 255), rng.randint(0, 76)
        if rng.random() < 0.5:
            ink, paper = paper, ink
        line = Image.new("L", (img.width + 2 * x, img.height + y + bottom), paper)
        line.paste(ink, (x, y, x + img.width, y + img.height), img)
        yield spec["text"], normalize(line)


@torch.no_grad()
def cache(model, rows, batch_size, symbols):
    # All original scores stay fixed. Collapse all unlabelled classes into one
    # logit with the same combined probability to avoid caching a 1,678-wide head.
    kept = sorted({0} | {k for _, _, ids in rows for k in ids if k < len(model.tokens)})
    indices = torch.tensor(kept)
    lookup = {num: i for i, num in enumerate(kept)}
    lookup.update({len(model.tokens) + i: len(kept) + 1 + i for i in range(len(symbols))})
    w, b = model.tensors(model.head)
    result = []
    for images, widths, chunk in batches(rows, batch_size, random.Random(73)):
        x, steps = model.extract(images, widths)
        old = F.linear(x, w.squeeze(2), b)
        targets = old[:, :, indices]
        old[:, :, indices] = -torch.inf
        frozen = torch.cat((targets, old.logsumexp(-1, keepdim=True)), dim=-1)
        labels = torch.tensor([lookup[k] for _, _, ids in chunk for k in ids])
        sizes = torch.tensor([len(row[2]) for row in chunk])
        result.append((x, steps, frozen, labels, sizes))
    return result


def export(source, output, model, layer):
    output.parent.mkdir(parents=True, exist_ok=True)
    if output.exists():
        raise FileExistsError(output)
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        root = Path(tmp)
        for name in FILES:
            if name not in ("rec.onnx", "meta.json"):
                shutil.copyfile(source / name, root / name)
        m = onnx.load_model_from_string(model.original)
        added = {model.head[0]: layer.weight[:, :, None], model.head[1]: layer.bias}
        for t in m.graph.initializer:
            if t.name in added:
                a = np.concatenate((numpy_helper.to_array(t), added[t.name].detach().numpy()), axis=0)
                t.CopyFrom(numpy_helper.from_array(a, t.name))
        m.doc_string += " Leo Snip added and trained macOS key classes."
        onnx.checker.check_model(m)
        onnx.save(m, root / "rec.onnx")
        meta = json.loads((source / "meta.json").read_text())
        vocab = json.loads(meta["vocab"])
        vocab["chars"].extend(SEED_GLYPHS)
        meta["vocab"] = json.dumps(vocab, ensure_ascii=False)
        (root / "meta.json").write_text(json.dumps(meta, ensure_ascii=False))
        with (root / "NOTICE").open("a") as f:
            f.write("\nLeo Snip further modified rec.onnx and meta.json to add keyboard symbols.\n")
        record = json.loads((source / "profile.json").read_text())
        record["keyboard_symbols"] = "".join(SEED_GLYPHS)
        record["sha256"] = {name: hashlib.sha256((root / name).read_bytes()).hexdigest() for name in FILES}
        (root / "profile.json").write_text(json.dumps(record, indent=2, sort_keys=True) + "\n")
        verify(root)
        root.rename(output)


def run(args):
    verify(args.source)
    torch.set_num_threads(5)
    torch.manual_seed(args.seed)
    rng = random.Random(args.seed)
    record = json.loads((args.source / "profile.json").read_text())
    model = Recognizer(args.source, 0, recognizer_hash=record["sha256"]["rec.onnx"])
    model.requires_grad_(False)
    symbols = list(SEED_GLYPHS)
    if any(c in model.ids for c in symbols):
        raise ValueError("This profile already knows the additional symbols")
    ids = {c: i for i, c in enumerate(model.tokens + symbols)}
    rows = list(key_crops(rng, args.count))
    rows.extend(examples(HERE / "text", args.count // 3, args.seed, False, True))
    training = [(img, t, [ids[c] for c in t]) for t, img in rows]
    print(f"Extracting {len(training)} lines", flush=True)
    samples = cache(model, training, 64, symbols)
    w, b = model.tensors(model.head)
    layer = nn.Linear(w.size(1), len(symbols))
    with torch.no_grad():
        seeds = [ids[c] for c in SEED_GLYPHS.values()]
        layer.weight.copy_(w[seeds, :, 0])
        layer.bias.copy_(b[seeds] - 3.0)
    opt = torch.optim.AdamW(layer.parameters(), lr=0.01)
    for epoch in range(1, args.epochs + 1):
        rng.shuffle(samples)
        total = 0.0
        for x, steps, frozen, labels, sizes in samples:
            opt.zero_grad(set_to_none=True)
            out = torch.cat((frozen, layer(x)), dim=-1).log_softmax(-1).transpose(0, 1)
            loss = F.ctc_loss(out, labels, steps, sizes)
            loss.backward()
            torch.nn.utils.clip_grad_norm_(layer.parameters(), 1.0, error_if_nonfinite=True)
            opt.step()
            total += loss.item() * len(steps)
        print(f"epoch {epoch}, loss {total / len(rows):.5f}", flush=True)
    with torch.no_grad():
        layer.bias.sub_(torch.tensor([PENALTY[c] for c in symbols]))
    export(args.source, args.output, model, layer)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--source", type=Path, required=True)
    cli.add_argument("--output", type=Path, required=True)
    cli.add_argument("--count", type=int, default=12000)
    cli.add_argument("--epochs", type=int, default=12)
    cli.add_argument("--seed", type=int, default=917)
    run(cli.parse_args())
