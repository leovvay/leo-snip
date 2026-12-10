"""Leo Snip resident helper: RapidOCRLite + the frozen hybrid-B merge.

Run by the app with the venv python:
    <venv>/bin/python -I -B -u ocr_helper.py [--warmup <image>]

Protocol: JSON Lines. Requests on stdin, answers on stdout, one request at a time. stdout carries nothing else: fd 1 is
re-pointed at stderr for the whole process (library chatter, C-level prints) and answers go through a private dup of
the original stdout. The helper exits when stdin closes. It never logs recognized text.

  start-up   -> {"type":"ready","protocol":1,"import_ms","init_ms","warm_ms","merge_sha256","python"}
             or {"type":"fatal","error":"..."} followed by exit code 3 (wrong merge file, engine cannot load)
  {"op":"begin","id":N,"path":"<image>"}
             RapidOCRLite runs right away (the app runs Apple Vision meanwhile)
             -> {"type":"rapid","id":N,"ok","error","ms","decode_ms","infer_ms"}
  {"op":"merge","id":N,"vision":<Vision record or null>[,"dump_rapid":"<file>"]}
             hybrid_B.merge(rapid_record, vision_record) for the image of the matching "begin"
             -> {"type":"result","id":N,"ok":true,"text","rapid_ok","rapid_error","vision_ok","rapid_ms","merge_ms"}
             or {"type":"result","id":N,"ok":false,"error":"..."} (no matching "begin")
             "dump_rapid" (debugging) appends the RapidOCRLite record to that file as one JSON line.
  {"op":"ping"} -> {"type":"pong"}
  {"op":"quit"} -> exit 0
  anything else -> {"type":"error","error":"..."}

The RapidOCRLite part (engine parameters, image loading, assemble(), build_obs() and the record layout) is the logic
of the benchmark's tool/rapid_server.py; hybrid_B.py next to this file is its byte-for-byte copy of the benchmark's
frozen merge and is refused if its sha256 differs.

One step is not in the benchmark's tool: an image with a side shorter than MIN_SIDE is padded before RapidOCRLite sees
it (pad_small() below). Images of MIN_SIDE and more on both sides take the benchmark's path unchanged.
"""
import hashlib
import json
import os
import statistics
import sys
import time
import types

sys.dont_write_bytecode = True

# Keep stdout clean: answers go to a private dup of fd 1; fd 1 itself now points at stderr.
_OUT = os.fdopen(os.dup(1), "w", encoding="utf-8", buffering=1)
os.dup2(2, 1)
sys.stdout = sys.stderr

PROTOCOL = 1
MERGE_SHA256 = "5738bef6ead5789983b42b24213e91866f92962e5568de526a023bd517ec3eb2"
HERE = os.path.dirname(os.path.abspath(__file__))
PARAMS = {"Global.use_cls": False, "Det.model_type": "lite", "Rec.model_type": "lite"}
MIN_SIDE = 736  # px; shorter sides are padded up to this before detection, see pad_small()


def send(obj):
    _OUT.write(json.dumps(obj, ensure_ascii=False) + "\n")
    _OUT.flush()


def fatal(msg):
    send({"type": "fatal", "error": msg})
    sys.exit(3)


def load_merge():
    """Hash hybrid_B.py and execute exactly the bytes that were hashed."""
    path = os.path.join(HERE, "hybrid_B.py")
    try:
        with open(path, "rb") as fh:
            data = fh.read()
    except OSError as e:
        fatal("cannot read hybrid_B.py: %r" % (e,))
    digest = hashlib.sha256(data).hexdigest()
    if digest != MERGE_SHA256:
        fatal("hybrid_B.py sha256 mismatch: got %s, expected %s" % (digest, MERGE_SHA256))
    mod = types.ModuleType("hybrid_B")
    mod.__file__ = path
    exec(compile(data, path, "exec"), mod.__dict__)
    return mod.merge


merge = load_merge()

t0 = time.perf_counter()
try:
    import numpy as np
    from PIL import Image
    from rapidocr import RapidOCR
except Exception as e:  # venv broken or missing packages
    fatal("cannot import RapidOCRLite: %r" % (e,))
import_ms = (time.perf_counter() - t0) * 1000

t0 = time.perf_counter()
try:
    eng = RapidOCR(params=PARAMS)
except Exception as e:
    fatal("cannot start RapidOCRLite: %r" % (e,))
init_ms = (time.perf_counter() - t0) * 1000


# ---- small captures -------------------------------------------------------------------------------------------------
def pad_small(im):
    """Given a small capture (one line of a UI, a button), RapidOCRLite's detector returns one line as overlapping
    pieces ("D" + "evs merge" + "sync"): it appears to enlarge the image until the letters are too big for it.
    Padding a short side up to MIN_SIDE stops that. Of the sizes tried, 368 and 490 read clearly worse; 960 reads
    very large letters better and small ones worse.

    The padding repeats the edge pixels: a flat background stays flat, and a line cut in half by the top or bottom of
    the capture smears into bars instead of staying half-readable. Returns the image and the left / top padding;
    an image that is already large enough is returned as it is."""
    h, w = im.shape[:2]
    ph, pw = max(0, MIN_SIDE - h), max(0, MIN_SIDE - w)
    if not ph and not pw:
        return im, 0, 0
    top, left = ph // 2, pw // 2
    return np.pad(im, ((top, ph - top), (left, pw - left), (0, 0)), mode="edge"), left, top


def unpad(boxes, txts, scores, left, top, w, h):
    """Detections of a padded image, back in the coordinates of the w x h capture. A detection centred in the padding
    is not part of the capture and is dropped; the others are clipped to it."""
    if boxes is None or txts is None or len(txts) == 0:
        return boxes, txts, scores
    out_boxes, out_txts, out_scores = [], [], []
    for k, (b, t) in enumerate(zip(boxes, txts)):
        b = np.asarray(b, dtype=float).reshape(-1, 2) - (left, top)
        cx, cy = b[:, 0].mean(), b[:, 1].mean()
        if not (0 <= cx <= w and 0 <= cy <= h):
            continue
        b[:, 0] = b[:, 0].clip(0, w)
        b[:, 1] = b[:, 1].clip(0, h)
        out_boxes.append(b)
        out_txts.append(t)
        out_scores.append(scores[k] if scores is not None else None)
    return out_boxes, out_txts, out_scores if scores is not None else None


# ---- tool/rapid_server.py logic; the only addition is the padding step in ocr() ------------------------------------
def assemble(boxes, txts):
    """Group line boxes into rows by y, order each row by x (identical to results2/scripts/run_rapid.py)."""
    if boxes is None or txts is None or len(txts) == 0:
        return ""
    items = []
    for b, t in zip(boxes, txts):
        b = np.asarray(b, dtype=float).reshape(-1, 2)
        ys, xs = b[:, 1], b[:, 0]
        items.append((float(ys.mean()), float(xs.min()), float(ys.max() - ys.min()), t))
    items.sort(key=lambda x: x[0])
    mh = statistics.median([i[2] for i in items]) or 1.0
    rows, cur = [], [items[0]]
    for it in items[1:]:
        if it[0] - sum(i[0] for i in cur) / len(cur) > 0.6 * mh:
            rows.append(cur)
            cur = [it]
        else:
            cur.append(it)
    rows.append(cur)
    return "\n".join(" ".join(i[3] for i in sorted(r, key=lambda x: x[1])) for r in rows)


def build_obs(boxes, txts, scores, img_w, img_h):
    """One entry per detection: axis-aligned box of the polygon, normalized, top-left origin."""
    if boxes is None or txts is None or len(txts) == 0:
        return []
    obs = []
    for b, t, s in zip(boxes, txts, scores if scores is not None else [None] * len(txts)):
        b = np.asarray(b, dtype=float).reshape(-1, 2)
        x0, x1 = float(b[:, 0].min()), float(b[:, 0].max())
        y0, y1 = float(b[:, 1].min()), float(b[:, 1].max())
        obs.append({"text": str(t), "conf": round(float(s), 4) if s is not None else None,
                    "x": round(x0 / img_w, 6), "y": round(y0 / img_h, 6),
                    "w": round((x1 - x0) / img_w, 6), "h": round((y1 - y0) / img_h, 6)})
    return obs


def load(path):
    return np.array(Image.open(path).convert("RGB"))[:, :, ::-1].copy()


def ocr(im):
    c0 = time.perf_counter()
    h, w = im.shape[:2]
    padded, left, top = pad_small(im)
    res = eng(padded, use_cls=False)
    boxes, txts, scores = getattr(res, "boxes", None), getattr(res, "txts", None), getattr(res, "scores", None)
    if padded is not im:
        boxes, txts, scores = unpad(boxes, txts, scores, left, top, w, h)
    c = time.perf_counter()
    txt = assemble(boxes, txts)
    d = time.perf_counter()
    obs = build_obs(boxes, txts, scores, w, h)
    e = time.perf_counter()
    return txt, obs, w, h, (c - c0) * 1000, (d - c) * 1000, (e - d) * 1000


def rapid_record(path):
    """The record rapid_server.py writes for one image (the keys hybrid_B.merge reads, plus timings)."""
    ok, err, text, obs, w, h = True, None, "", [], None, None
    dec = inf = asm = obsms = None
    t = time.perf_counter()
    try:
        im = load(path)
        dec = (time.perf_counter() - t) * 1000
        text, obs, w, h, inf, asm, obsms = ocr(im)
    except Exception as e:
        ok, err = False, repr(e)[:300]
        text, obs = "", []
    ms = (time.perf_counter() - t) * 1000 - (obsms or 0.0)  # decode + engine + assemble(), run_rapid.py convention
    rec = {"image": os.path.basename(path), "ms": round(ms, 1), "ok": ok, "error": err, "text": text}
    if ok:
        rec.update({"decode_ms": round(dec, 1), "infer_ms": round(inf, 1), "asm_ms": round(asm, 1)})
    rec.update({"img_w": w, "img_h": h, "obs_ms": round(obsms, 1) if obsms is not None else None, "obs": obs})
    return rec


# ---- start-up -------------------------------------------------------------------------------------------------------
warm_ms = None
if "--warmup" in sys.argv[1:-1]:
    # The engine loads its models lazily: pay for that now, not on the first capture.
    t0 = time.perf_counter()
    warm = rapid_record(sys.argv[sys.argv.index("--warmup") + 1])
    warm_ms = (time.perf_counter() - t0) * 1000
    if not warm["ok"]:
        fatal("RapidOCRLite warm-up failed: %s" % warm["error"])

send({"type": "ready", "protocol": PROTOCOL, "import_ms": round(import_ms, 1), "init_ms": round(init_ms, 1),
      "warm_ms": round(warm_ms, 1) if warm_ms is not None else None, "merge_sha256": MERGE_SHA256,
      "python": "%d.%d.%d" % sys.version_info[:3]})


# ---- request loop ---------------------------------------------------------------------------------------------------
def usable(rec):
    return isinstance(rec, dict) and bool(rec.get("ok")) and isinstance(rec.get("text"), str)


pending = None  # (id, RapidOCRLite record) of the last "begin"
for raw in sys.stdin:
    line = raw.strip()
    if not line:
        continue
    try:
        msg = json.loads(line)
        op = msg.get("op") if isinstance(msg, dict) else None
    except Exception:
        send({"type": "error", "error": "request is not JSON"})
        continue
    if op == "begin":
        rid, path = msg.get("id"), msg.get("path")
        if not isinstance(path, str) or not path:
            rec = {"image": "", "ms": 0.0, "ok": False, "error": "no image path", "text": "", "img_w": None,
                   "img_h": None, "obs_ms": None, "obs": []}
        else:
            rec = rapid_record(path)
        pending = (rid, rec)
        send({"type": "rapid", "id": rid, "ok": rec["ok"], "error": rec["error"], "ms": rec["ms"],
              "decode_ms": rec.get("decode_ms"), "infer_ms": rec.get("infer_ms")})
    elif op == "merge":
        rid = msg.get("id")
        if pending is None or pending[0] != rid:
            send({"type": "result", "id": rid, "ok": False, "error": "no matching begin"})
            continue
        rec, pending = pending[1], None
        vision = msg.get("vision")
        dump = msg.get("dump_rapid")
        if isinstance(dump, str) and dump:
            try:
                with open(dump, "a", encoding="utf-8") as fh:
                    fh.write(json.dumps(rec, ensure_ascii=False) + "\n")
            except OSError:
                pass
        t0 = time.perf_counter()
        text = merge(rec, vision)
        merge_ms = (time.perf_counter() - t0) * 1000
        send({"type": "result", "id": rid, "ok": True, "text": text, "rapid_ok": rec["ok"],
              "rapid_error": rec["error"], "vision_ok": usable(vision), "rapid_ms": rec["ms"],
              "merge_ms": round(merge_ms, 3)})
    elif op == "ping":
        send({"type": "pong"})
    elif op == "quit":
        break
    else:
        send({"type": "error", "error": "unknown op"})
