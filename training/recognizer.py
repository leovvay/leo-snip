"""Train the shipped Indra recognizer without changing RapidOCR Lite's native graph contract."""

import hashlib
import json
from pathlib import Path

import numpy as np
import onnx
import torch
import torch.nn.functional as F
from onnx import numpy_helper
from torch import nn

# Native code identifies the stem, five convolutions per block and head by order.
# Replacing the whole graph with a PyTorch export can break that contract.
BASE_SHA256 = "e243be069b357e56a0e867a21d7482e498df42fb19678bfb67a25f48b1f06151"
META_SHA256 = "ff6ec58f91c93a475ae9505ad21c73c3ecda0b378f1d889dd83408e10832d1bb"


def pinned(path, digest):
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError(f"{path.name} does not match the RapidOCR Lite 5.0.0a17 base")
    return data


class Recognizer(nn.Module):
    def __init__(self, base: Path, depth: int, *, recognizer_hash=BASE_SHA256):
        super().__init__()
        self.base = base
        self.original = pinned(base / "rec.onnx", recognizer_hash)
        self.tokens = [""] + json.loads(json.loads(pinned(base / "meta.json", META_SHA256))["vocab"])["chars"]
        self.ids = {c: i for i, c in enumerate(self.tokens)}
        model = onnx.load_model_from_string(self.original)
        graph = model.graph
        convs = [n for n in graph.node if n.op_type == "Conv"]
        self.stem = tuple(convs[0].input[1:])
        self.bn = tuple(next(n for n in graph.node if n.op_type == "BatchNormalization").input[1:])
        self.blocks = [[tuple(n.input[1:]) for n in convs[i : i + 5]] for i in range(1, len(convs) - 1, 5)]
        self.head = tuple(convs[-1].input[1:])
        if not 0 <= depth <= len(self.blocks):
            raise ValueError("depth must be between 0 (head) and 10 (all temporal blocks)")
        tune = set(self.head)
        for block in self.blocks[len(self.blocks) - depth :]:
            for pair in block:
                tune.update(pair)
        self.index = {}
        self.weights = nn.ParameterList()
        for w in graph.initializer:
            self.index[w.name] = len(self.weights)
            self.weights.append(
                nn.Parameter(torch.from_numpy(numpy_helper.to_array(w).copy()), requires_grad=w.name in tune)
            )

    def tensors(self, names):
        return [self.weights[self.index[k]] for k in names]

    def extract(self, image, widths):
        # The width stride is four. Zero out padding after each residual connection,
        # and exclude padding from the average used by the squeeze/excitation gates.
        lengths = (widths + 3) // 4
        x = F.conv2d(image, *self.tensors(self.stem), stride=(32, 4)).squeeze(2)
        scale, bias, mean, var = self.tensors(self.bn)
        x = F.hardswish(F.batch_norm(x, mean, var, scale, bias)).transpose(1, 2).contiguous()
        mask = (torch.arange(x.size(1), device=image.device)[None, :] < lengths[:, None]).unsqueeze(2)
        x = x * mask

        def linear(z, pair):
            w, b = self.tensors(pair)
            return F.linear(z, w.squeeze(2), b)

        for dw, expand, first, second, project in self.blocks:
            w, b = self.tensors(dw)
            # Nine shifts avoid the costly grouped Conv1d CPU fallback on macOS.
            z = F.pad(x, (0, 0, 4, 4))
            z = sum(z[:, i : i + x.size(1), :] * w[:, 0, i] for i in range(9)) + b
            z = F.hardswish(linear(z, expand))
            pooled = (z * mask).sum(1) / lengths[:, None]
            gate = linear(F.relu(linear(pooled, first)), second).sigmoid()
            x = (x + linear(z * gate[:, None, :], project)) * mask
        return x, lengths

    def forward(self, image, widths, classes=None):
        x, lengths = self.extract(image, widths)
        w, b = self.tensors(self.head)
        if classes is not None:
            w, b = w[classes], b[classes]
        return F.linear(x, w.squeeze(2), b), lengths

    @torch.no_grad()
    def save(self, path):
        """Keep all operations, shapes, untrained tensors and token indices intact."""
        model = onnx.load_model_from_string(self.original)
        for tensor in model.graph.initializer:
            parameter = self.weights[self.index[tensor.name]]
            if not parameter.requires_grad:
                continue
            value = parameter.detach().cpu().numpy()
            initial = numpy_helper.to_array(tensor)
            if not np.isfinite(value).all() or initial.shape != value.shape:
                raise ValueError(f"Bad weights for {tensor.name}")
            tensor.CopyFrom(numpy_helper.from_array(value, name=tensor.name))
        model.doc_string = (
            "Datalab Indra OCR. Leo Snip screen-text fine-tune. See accompanying LICENSE and NOTICE."
        )
        onnx.checker.check_model(model)
        onnx.save(model, path)
