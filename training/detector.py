"""Differentiable version of the pinned detector. Its three maps describe lines and vertical bounds."""

from pathlib import Path

import onnx
import torch
import torch.nn.functional as F
from onnx import numpy_helper
from recognizer import pinned
from torch import nn

DET_SHA256 = "46b0050ce4c4692f887a1a9c038480223af1c7a91b3fcced2657d9cf00290dc4"


class Detector(nn.Module):
    def __init__(self, base: Path):
        super().__init__()
        self.original = pinned(base / "det.onnx", DET_SHA256)
        graph = onnx.load_model_from_string(self.original).graph
        t = {a.name: torch.from_numpy(numpy_helper.to_array(a).copy()) for a in graph.initializer}
        self.layers = nn.ModuleDict()
        self.plan = []
        self.names = {}
        nodes = {n.output[0]: i for i, n in enumerate(graph.node)}
        nodes["x"] = -1
        for i, n in enumerate(graph.node):
            if i > 148:
                break
            if i == 142:
                self.plan.append((i, "pack", 131, None))
            elif n.op_type == "Conv":
                stride, groups = [next(a for a in n.attribute if a.name == k) for k in ("strides", "group")]
                weight, bias = n.input[1:]
                outc, inc, kernel, _ = t[weight].shape
                layer = nn.Conv2d(
                    inc * groups.i, outc, kernel, stride=stride.ints[0], padding=kernel // 2, groups=groups.i
                )
                layer.weight.data.copy_(t[weight])
                layer.bias.data.copy_(t[bias])
                self.layers[str(i)] = layer
                self.names[weight], self.names[bias] = (str(i), "weight"), (str(i), "bias")
                self.plan.append((i, "Conv", nodes[n.input[0]], str(i)))
            elif n.op_type in ("HardSwish", "Add", "Resize") or i == 143:
                self.plan.append((i, n.op_type, nodes[n.input[0]], nodes.get(n.input[-1])))

    def forward(self, image):
        # Width and height must be multiples of 32. The three pyramid upsampling
        # operations then all use a factor of two, as in the native execution path.
        v = {-1: image}
        for i, kind, a, b in self.plan:
            if kind == "Conv":
                v[i] = self.layers[b](v[a])
            elif kind == "HardSwish":
                v[i] = F.hardswish(v[a])
            elif kind == "Resize":
                v[i] = F.interpolate(v[a], scale_factor=2, mode="nearest")
            elif kind == "Add":
                v[i] = v[a] + v[b]
            elif kind == "pack":
                v[i] = F.pixel_unshuffle(v[a], 2)
            else:
                v[i] = torch.cat((v[a], v[b]), 1)
        h = F.pixel_shuffle(v[148], 2)
        return torch.cat((h[:, :1], 8 * F.softplus(h[:, 1:])), dim=1)

    @torch.no_grad()
    def save(self, path):
        model = onnx.load_model_from_string(self.original)
        for t in model.graph.initializer:
            if t.name in self.names:
                key, field = self.names[t.name]
                p = getattr(self.layers[key], field)
                if p.requires_grad:
                    t.CopyFrom(numpy_helper.from_array(p.detach().cpu().contiguous().numpy(), t.name))
        model.doc_string = (
            "Datalab Indra OCR. Leo Snip contrast adaptation of the line detector. See LICENSE and NOTICE."
        )
        onnx.checker.check_model(model)
        onnx.save(model, path)
