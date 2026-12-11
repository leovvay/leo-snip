"""Export an offline Leo Snip model profile without changing the installed wheel."""

import argparse
import hashlib
import json
import tempfile
from pathlib import Path

import numpy as np
import onnx
from detector import DET_SHA256
from onnx import numpy_helper
from recognizer import BASE_SHA256, META_SHA256, pinned

UNCHANGED = {
    "meta.json": META_SHA256,
    "script.onnx": "5ba37030e817affede0097a7503b6829624104166c6e0b6aacecacf919fc7d11",
    "order.onnx": "23635dd2324b4ccc00c408af961273a2dedd2e4f0386bc54dba678c41bcf6b46",
    "rec_cjk.onnx": "4cec840b55e1bb7f375daf30a2975404a867a71ac1a5bc5b1629c4909ce16baa",
    "LICENSE": "50c88a018a7ee322e89f6b09401b237beb0cd331685879405b3db48993950a5f",
}


def weights(base, paths, output):
    """Only import finite, embedded tensors matching the original native graph."""
    if not paths:
        output.write_bytes(base)
        return []
    model = onnx.load_model_from_string(base)
    digests, candidates = [], []
    for path in paths:
        data = path.read_bytes()
        digests.append(hashlib.sha256(data).hexdigest())
        graph = onnx.load_model_from_string(data).graph
        if graph.node != model.graph.node:
            raise ValueError(f"{path.name} changes the native graph")
        for src, dst in zip(graph.initializer, model.graph.initializer, strict=True):
            if (
                src.name != dst.name
                or src.dims != dst.dims
                or src.data_type != dst.data_type
                or src.external_data
                or len(src.raw_data) != len(dst.raw_data)
            ):
                raise ValueError(f"Unexpected initializer for {dst.name}")
        candidates.append(graph.initializer)
    for group in zip(model.graph.initializer, *candidates, strict=True):
        dst, *values = group
        if all(v.raw_data == dst.raw_data for v in values):
            continue
        avg = np.mean([numpy_helper.to_array(v) for v in values], axis=0)
        if not np.isfinite(avg).all():
            raise ValueError(f"Nonfinite values for {dst.name}")
        dst.CopyFrom(numpy_helper.from_array(avg, dst.name))
    model.doc_string = (
        "Datalab Indra OCR. Leo Snip screen-text fine-tune. See accompanying LICENSE and NOTICE."
    )
    onnx.checker.check_model(model)
    onnx.save(model, output)
    return digests


def export(args):
    if args.output.exists():
        raise FileExistsError(f"Select a new output directory. Keeping {args.output}")
    args.output.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=args.output.parent) as tmp:
        root = Path(tmp)
        for name, digest in UNCHANGED.items():
            (root / name).write_bytes(pinned(args.base / name, digest))
        sources = {}
        for name, checkpoints, digest in (
            ("rec.onnx", args.recognizer, BASE_SHA256),
            ("det.onnx", args.detector, DET_SHA256),
        ):
            sources[name] = weights(pinned(args.base / name, digest), checkpoints, root / name)
        modified = ", ".join(name for name, files in sources.items() if files)
        notice = (
            f"Leo Snip local screen-text model. Modified by Leo Snip: {modified}.\n"
            "The original Indra OCR model is copyright Datalab, https://www.datalab.to/\n"
            "Source: https://huggingface.co/datalab-to/indra-ocr/tree/ed345c7f158eddbc7dee0c6a7269afb75a94f7e8\n"
            "These weights and derivatives remain under the enclosed modified OpenRAIL-M license.\n"
            "Original wheel attribution follows and describes the unmodified files only.\n\n"
        )
        (root / "NOTICE").write_text(notice + (args.base / "NOTICE").read_text())
        hashes = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(root.iterdir())}
        profile = {"base": "rapidocrlite==5.0.0a17", "sha256": hashes, "checkpoints": sources}
        (root / "profile.json").write_text(json.dumps(profile, indent=2, sort_keys=True) + "\n")
        root.rename(args.output)
    print(f"Exported {args.output}")


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--base", required=True, type=Path, help="Pinned RapidOCR Lite models/lite directory")
    cli.add_argument("--recognizer", nargs="+", type=Path, help="One checkpoint or several to average")
    cli.add_argument("--detector", nargs="+", type=Path, help="One checkpoint or several to average")
    cli.add_argument("--output", required=True, type=Path)
    options = cli.parse_args()
    if not (options.detector or options.recognizer):
        cli.error("Choose at least one trained checkpoint")
    export(options)
