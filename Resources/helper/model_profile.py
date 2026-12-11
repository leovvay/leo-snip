"""Verify an optional locally trained profile before passing it to the native loader."""

import hashlib
import json
from pathlib import Path

FILES = (
    "det.onnx",
    "rec.onnx",
    "meta.json",
    "script.onnx",
    "rec_cjk.onnx",
    "order.onnx",
    "LICENSE",
    "NOTICE",
)


def verify(directory: Path) -> str:
    """Det.model_dir bypasses RapidOCR Lite's own bundled model checks."""
    manifest = (directory / "profile.json").read_bytes()
    profile = json.loads(manifest)
    if not isinstance(profile, dict) or profile.get("base") != "rapidocrlite==5.0.0a17":
        raise ValueError("Incompatible RapidOCR Lite model profile")
    hashes = profile.get("sha256")
    if not isinstance(hashes, dict) or set(hashes) != set(FILES):
        raise ValueError("Incomplete RapidOCR Lite model profile")
    for name in FILES:
        path = directory / name
        if path.is_symlink() or hashlib.sha256(path.read_bytes()).hexdigest() != hashes[name]:
            raise ValueError(f"Bad model file: {name}")
    return hashlib.sha256(manifest).hexdigest()


if __name__ == "__main__":
    import sys

    print(verify(Path(sys.argv[1])))
