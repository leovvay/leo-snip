"""Teach the pinned RapidOCR Lite detector to reproduce clear text boxes on dim UI."""

import argparse
import copy
import hashlib
import json
import random
import shutil
import time
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F
from detector import DET_SHA256, Detector
from lines import CODE, IDENTIFIERS, MONO, PROSE, VALUES, font, generated_line
from PIL import Image, ImageDraw

HERE = Path(__file__).parent


def screen(texts, rng):
    """Render a clear view and a view with the exact same layout and mixed contrast."""
    width, height = 448, 192
    dark = rng.random() < 0.45
    bg = rng.randrange(0, 60) if dark else rng.randrange(193, 256)
    sign = 1 if dark else -1
    base = Image.new("L", (width, height), bg)
    if rng.random() < 0.5:
        draw = ImageDraw.Draw(base)
        for _ in range(rng.randint(1, 4)):
            x, y = rng.randrange(width), rng.randrange(height)
            end = (x, height) if rng.random() < 0.5 else (width, y)
            draw.line(((x, y), end), fill=bg + sign * rng.randrange(12, 72))
    alt = base.copy()
    face = rng.choice(MONO if rng.random() < 0.35 else PROSE)
    px = rng.randint(8, 24)
    f = font(face, px * 2)
    y = rng.randrange(1, 32)
    step = int(px * rng.uniform(1.25, 1.9))
    x0 = rng.randrange(4, 60)
    p_dim = rng.choice((0.0, 0.35, 0.7, 1.0, 1.0))
    while y < height:
        if rng.random() < 0.5:
            text = rng.choice(texts)
        else:
            text = generated_line(rng, rng.choice((CODE, IDENTIFIERS, VALUES)))
        if rng.random() < 0.2:
            text = text[: rng.randint(2, 15)]
        mask = f.getmask(text, mode="L")
        glyphs = Image.frombytes("L", mask.size, bytes(mask))
        glyphs = glyphs.resize(
            (max(1, glyphs.width // 2), max(1, glyphs.height // 2)), Image.Resampling.LANCZOS
        )
        x = x0 if rng.random() < 0.8 else rng.randint(0, 240)
        box = (x, y, x + glyphs.width, y + glyphs.height)
        normal = rng.randrange(130, 194)
        dim = rng.randrange(12, 78) if rng.random() < p_dim else normal
        for img, ink in ((base, normal), (alt, dim)):
            img.paste(bg + sign * ink, box, glyphs)
        y += step
    return np.stack((np.asarray(base), np.asarray(alt)))


def train(args):
    started = time.monotonic()
    torch.manual_seed(args.seed)
    torch.set_num_threads(4)
    rng = random.Random(args.seed)
    source = Detector(args.base).to(args.device)
    student = copy.deepcopy(source)
    source.requires_grad_(False)
    opt = torch.optim.AdamW(student.parameters(), lr=args.lr, weight_decay=0)
    args.output.mkdir(parents=True, exist_ok=False)
    shutil.copyfile(args.base / "LICENSE", args.output / "LICENSE")
    (args.output / "NOTICE").write_text(
        "Datalab Indra OCR (https://huggingface.co/datalab-to/indra-ocr, revision "
        "ed345c7f158eddbc7dee0c6a7269afb75a94f7e8), copyright Datalab. "
        "Modified by Leo Snip for faint text detection. See the enclosed modified OpenRAIL-M license.\n"
    )
    texts = [s for p in sorted((HERE / "text").glob("*.txt")) for s in p.read_text().splitlines() if s]
    info = {
        "base": DET_SHA256,
        "batch": args.batch,
        "device": args.device,
        "seed": args.seed,
        "lr": args.lr,
        "steps": args.steps,
        "history": [],
    }
    total = 0.0
    for step in range(1, args.steps + 1):
        inputs = np.stack([screen(texts, rng) for _ in range(args.batch)])
        clear, faint = (1 - torch.from_numpy(inputs).to(args.device).float() / 255).split(1, dim=1)
        with torch.no_grad():
            target = source(clear)
            ink = target[:, :1].sigmoid()
        opt.zero_grad(set_to_none=True)
        estimate = student(faint)
        mask_loss = F.binary_cross_entropy_with_logits(estimate[:, :1], ink)
        box_loss = F.smooth_l1_loss(estimate[:, 1:], target[:, 1:], reduction="none")
        loss = mask_loss + 0.25 * (ink * box_loss).mean()
        loss.backward()
        torch.nn.utils.clip_grad_norm_(student.parameters(), 1.0, error_if_nonfinite=True)
        opt.step()
        total += float(loss.detach())
        if step % 100 == 0 or step == args.steps:
            path = args.output / f"step-{step}.onnx"
            student.save(path)
            row = {
                "step": step,
                "loss": total / step,
                "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
                "elapsed": round(time.monotonic() - started, 1),
            }
            info["history"].append(row)
            (args.output / "training.json").write_text(json.dumps(info, indent=2) + "\n")
            print(json.dumps(row), flush=True)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--base", required=True, type=Path)
    cli.add_argument("--output", required=True, type=Path)
    cli.add_argument("--device", default="mps")
    cli.add_argument("--steps", type=int, default=600)
    cli.add_argument("--batch", type=int, default=8)
    cli.add_argument("--lr", type=float, default=0.00015)
    cli.add_argument("--seed", type=int, default=42730)
    train(cli.parse_args())
