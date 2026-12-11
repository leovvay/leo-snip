"""Leo Snip resident helper: RapidOCRLite + the frozen hybrid-B merge.

Run by the app with the venv python:
    <venv>/bin/python -I -B -u ocr_helper.py [--warmup <image>]

Protocol: JSON Lines. Requests on stdin, answers on stdout, one request at a time. stdout carries nothing else: fd 1 is
re-pointed at stderr for the whole process (library chatter, C-level prints) and answers go through a private dup of
the original stdout. The helper exits when stdin closes. It never logs recognized text.

  start-up   -> {"type":"ready","protocol":1,"import_ms","init_ms","warm_ms","merge_sha256","model","python"}
             or {"type":"fatal","error":"..."} followed by exit code 3 (wrong merge file, engine cannot load)
  {"op":"begin","id":N,"path":"<image>"}
             RapidOCRLite runs right away (the app runs Apple Vision meanwhile)
             -> {"type":"rapid","id":N,"ok","error","ms","decode_ms","infer_ms"}
  {"op":"merge","id":N,"vision":<Vision record or null>[,"dump_rapid":"<file>"]}
             Select the Rapid reading using Vision, restore missing text and join letter-spaced units,
             then call hybrid_B.merge for the image of the matching "begin".
             -> {"type":"result","id":N,"ok":true,"text","rapid_ok","rapid_error","vision_ok","rapid_ms","merge_ms"}
             or {"type":"result","id":N,"ok":false,"error":"..."} (no matching "begin")
             "dump_rapid" appends the original RapidOCRLite record plus refinement counts as one JSON line.
  {"op":"ping"} -> {"type":"pong"}
  {"op":"quit"} -> exit 0
  anything else -> {"type":"error","error":"..."}

The RapidOCRLite part (engine parameters, image loading, assemble(), build_obs() and the record layout) is the logic
of the benchmark's tool/rapid_server.py; hybrid_B.py next to this file is its byte-for-byte copy of the benchmark's
frozen merge and is refused if its sha256 differs.

Steps outside the benchmark's tools:
  - an image with a side shorter than MIN_SIDE is padded before RapidOCRLite sees it (pad_small() below). Images of
    MIN_SIDE and more on both sides are not padded;
  - faint UI text may get one additional Rapid reading (adaptive_ocr.py);
  - restore credible Vision-only rows and cells, and join a unit spelled out letter by letter
    when Apple Vision reads it as words (refine_layout() below).
"""
import hashlib
import json
import os
import re
import statistics
import sys
import time
import types
from pathlib import Path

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
# letter-spaced text, see refine_layout()
TRACK_MIN = 4       # one-character tokens RapidOCRLite must print before a unit counts as spelled out
TRACK_SINGLE = 0.5  # ... and their share of the unit's tokens
TRACK_ALNUM = 0.8   # ... and the share of letters and digits among them (at least half of them letters)
TRACK_PIECES = 0.5  # Apple Vision must read the unit in at most this share of RapidOCRLite's token count
TRACK_SHORT = 0.75  # ... without being shorter than this share of it, spaces aside (the merge's SHORT)
TRACK_SIM = 0.5     # ... and with at least this similarity to it, spaces aside (the merge's SIM_MERGE)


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
    return mod


hybrid = load_merge()
merge = hybrid.merge

t0 = time.perf_counter()
try:
    import numpy as np
    from PIL import Image
    from rapidocr import RapidOCR
except Exception as e:  # venv broken or missing packages
    fatal("cannot import RapidOCRLite: %r" % (e,))
# Isolated Python (-I) does not search the script directory. Only expose the
# bundled helper directory while loading our companion module.
sys.path.insert(0, HERE)
try:
    import adaptive_ocr
    import model_profile
except Exception as e:
    fatal("cannot load OCR refinement: %r" % (e,))
finally:
    sys.path.pop(0)
import_ms = (time.perf_counter() - t0) * 1000

model_id = "stock"
profile_dir = Path(HERE) / "screen-model"
t0 = time.perf_counter()
try:
    if profile_dir.is_dir():
        model_id = model_profile.verify(profile_dir)
        PARAMS["Det.model_dir"] = str(profile_dir)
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


def rapid_record(path, *, allow_retry=True):
    """First reading and an optional second reading. No image survives this call."""
    ok, err, text, obs, w, h = True, None, "", [], None, None
    dec = inf = asm = obsms = None
    t = time.perf_counter()
    try:
        with Image.open(path) as source:
            image = source.convert("RGB")
        im = np.asarray(image)[:, :, ::-1].copy()
        luminance = image.convert("L") if allow_retry and adaptive_ocr.eligible(image.size, MIN_SIDE) else None
        del image  # release the extra RGB copy before full-screen OCR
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
    retry = None
    if ok and luminance is not None:
        start = time.perf_counter()
        try:
            del im
            variant = adaptive_ocr.enhance(luminance)
            if variant is not None:
                alt_text, alt_obs, *_ = ocr(variant)
                retry = dict(rec, text=alt_text, obs=alt_obs)
        except Exception as e:
            # A bad second reading must never discard a successful first one.
            rec["adaptive_error"] = type(e).__name__
        rec["adaptive_ms"] = round((time.perf_counter() - start) * 1000, 2)
    return rec, retry


# ---- letter-spaced text ---------------------------------------------------------------------------------------------
def usable(rec):
    return isinstance(rec, dict) and bool(rec.get("ok")) and isinstance(rec.get("text"), str)


def spelled_out(rt, vt):
    """True if RapidOCRLite's reading rt of a unit is letter-spaced text spelled out letter by letter and Apple
    Vision's reading vt of the same unit is that text in words."""
    rtok, vtok = rt.split(), vt.split()
    singles = [t for t in rtok if len(t) == 1]
    if len(singles) < TRACK_MIN or len(singles) < TRACK_SINGLE * len(rtok):
        return False
    letters, alnum = sum(t.isalpha() for t in singles), sum(t.isalnum() for t in singles)
    if 2 * letters < len(singles) or alnum < TRACK_ALNUM * len(singles):
        return False  # page numbers, a ruler, a formula ("x + y = z"): not a word
    if not vtok or len(vtok) > TRACK_PIECES * len(rtok):
        return False  # Vision spells it out too: these are separate characters (key caps, column letters)
    if any(hybrid._offscreen(c) for c in vt):
        return False
    lr, lv = hybrid._loose(rt), hybrid._loose(vt)
    return len(lv) >= TRACK_SHORT * len(lr) and hybrid._ratio(lr, lv) >= TRACK_SIM


# ---- bidirectional layout -------------------------------------------------------------------------------------------
def overlaps(a, b):
    """Include partially clipped duplicates which fell just outside the merge's row or cell cutoff."""
    dy = min(a["y"] + a["h"], b["y"] + b["h"]) - max(a["y"], b["y"])
    return (dy > 0.25 * min(a["h"], b["h"])
            and hybrid._xov(a, b) > 0.2 * min(a["w"], b["w"]))


_SHORTCUT = re.compile(r"[⌘⌃⇧⌥]{1,4}(?:[A-Z0-9.,;/=+\[\]←→↑↓⇥↩⌫⎋-]|F[1-9][0-9]?)")


def preserve_shortcuts(rec, vision):
    """Keep a clear, isolated keyboard legend from the expanded recognizer.

    The frozen merge regards Mac key symbols as OCR noise and can replace a
    valid chord with ASCII. Only exclude a conflicting Vision box if it covers
    the same small cell. Keep larger observations that also contain a label.
    """
    if model_id == "stock" or not usable(rec) or not usable(vision) or not _SHORTCUT.search(rec["text"]):
        return vision
    keys = [b for b in rec["obs"] if (b.get("conf") or 0) >= 0.8 and _SHORTCUT.fullmatch(b["text"])]
    if not keys or not hybrid._valid_obs(vision.get("obs")):
        return vision

    def conflict(box):
        return any(box["text"] != key["text"] and len(box["text"]) <= len(key["text"]) + 2
                   and overlaps(key, box) and hybrid._xov(key, box) > 0.6 * max(key["w"], box["w"])
                   for key in keys)

    return dict(vision, obs=[b for b in vision["obs"] if not conflict(b)])


def fill_gaps(lines, gaps):
    """Keep Rapid-only cells. Restore substantial Vision text only in unoccupied space.

    The frozen merge discards units with no Rapid partner. Insert those readings into
    its layout before it runs, keeping existing line membership and reading order.
    """
    occupied = [box for row in lines for box in row]
    standalone = []
    added = 0
    for row, box in sorted(gaps, key=lambda gap: -gap[1]["w"]):
        text = box["text"].strip()
        # Isolated icons, bullets and separators were the reason for the old one-way rule.
        if (box.get("conf", 0) < 0.9 or box["w"] <= 0 or box["h"] <= 0
                or sum(c.isalnum() for c in text) < 2 or not text.isprintable()):
            continue
        if any(overlaps(box, other) for other in occupied):
            continue
        if row is None:
            standalone.append(box)
        else:
            lines[row].append(box)
        occupied.append(box)
        added += 1
    if added:
        for line in lines:
            line.sort(key=lambda box: box["x"])
    if standalone:
        for group in hybrid._rapid_rows(standalone):
            lines.append([standalone[i] for i in group])
        lines.sort(key=lambda line: statistics.median(b["y"] + b["h"] / 2 for b in line))
    return added


def refine_layout(rec, vision, original):
    """Use hybrid-B's own row assignment and units. A whole missing Vision row has
    no assignment, while an omitted cell has a row but no linked Rapid detection.
    Also preserve agreements on the original pixels and join letter-spaced text.
    """
    try:
        if not usable(rec) or not usable(vision):
            return rec, 0
        robs, vobs = rec.get("obs"), vision.get("obs")
        if not hybrid._valid_obs(robs) or not hybrid._valid_obs(vobs):
            return rec, 0
        rows = hybrid._rows_anchored(robs, rec["text"])
        if rows is None:
            return rec, 0
        kept = [hybrid._drop_nested(robs, row) for row in rows]
        assigned = hybrid._assign_vision(robs, kept, vobs)
        seen = {j for vi in assigned for j in vi}
        gaps = [(None, box) for j, box in enumerate(vobs) if j not in seen]
        first_by_text = {}
        if rec is not original:
            for box in original["obs"]:
                first_by_text.setdefault(box["text"], []).append(box)
        joined, absorbed = {}, set()
        for index, (row, vi) in enumerate(zip(kept, assigned)):
            for rs, vs in hybrid._units(robs, row, vobs, hybrid._dedupe(vobs, vi)):
                if not rs:
                    gaps.extend((index, vobs[j]) for j in vs)
                    continue
                if not vs:
                    continue
                vt = " ".join(vobs[j]["text"] for j in vs)
                rt = " ".join(robs[i]["text"] for i in rs)
                if rt == vt:
                    continue
                agreed = len(vs) == 1 and any(overlaps(vobs[vs[0]], b) for b in first_by_text.get(vt, ()))
                if not agreed and not spelled_out(rt, vt):
                    continue
                x0, y0 = min(robs[i]["x"] for i in rs), min(robs[i]["y"] for i in rs)
                x1 = max(robs[i]["x"] + robs[i]["w"] for i in rs)
                y1 = max(robs[i]["y"] + robs[i]["h"] for i in rs)
                joined[rs[0]] = {"text": vt, "conf": hybrid._minconf(robs, rs), "x": x0, "y": y0,
                                 "w": round(x1 - x0, 6), "h": round(y1 - y0, 6)}
                absorbed.update(rs[1:])
        if not joined and not gaps:
            return rec, 0
        lines = [[joined.get(i, robs[i]) for i in row if i not in absorbed] for row in rows]
        added = fill_gaps(lines, gaps)
        if not joined and not added:
            return rec, 0
        obs = [box for line in lines for box in line]
        text = "\n".join(" ".join(box["text"] for box in line) for line in lines)
        if hybrid._rows_anchored(obs, text) is None:
            return rec, 0
        return dict(rec, text=text, obs=obs), added
    except Exception as e:
        original["layout_error"] = type(e).__name__
        return rec, 0


# ---- start-up -------------------------------------------------------------------------------------------------------
warm_ms = None
if "--warmup" in sys.argv[1:-1]:
    # The engine loads its models lazily: pay for that now, not on the first capture.
    t0 = time.perf_counter()
    warm, _ = rapid_record(sys.argv[sys.argv.index("--warmup") + 1], allow_retry=False)
    warm_ms = (time.perf_counter() - t0) * 1000
    if not warm["ok"]:
        fatal("RapidOCRLite warm-up failed: %s" % warm["error"])

send({"type": "ready", "protocol": PROTOCOL, "import_ms": round(import_ms, 1), "init_ms": round(init_ms, 1),
      "warm_ms": round(warm_ms, 1) if warm_ms is not None else None, "merge_sha256": MERGE_SHA256,
      "model": model_id, "python": "%d.%d.%d" % sys.version_info[:3]})


# ---- request loop ---------------------------------------------------------------------------------------------------
pending = None  # (id, first reading, optional retry) of the last "begin"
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
            retry = None
            rec = {"image": "", "ms": 0.0, "ok": False, "error": "no image path", "text": "", "img_w": None,
                   "img_h": None, "obs_ms": None, "obs": []}
        else:
            rec, retry = rapid_record(path)
        pending = (rid, rec, retry)
        send({"type": "rapid", "id": rid, "ok": rec["ok"], "error": rec["error"],
              "ms": rec["ms"] + rec.get("adaptive_ms", 0),
              "decode_ms": rec.get("decode_ms"), "infer_ms": rec.get("infer_ms")})
    elif op == "merge":
        rid = msg.get("id")
        if pending is None or pending[0] != rid:
            send({"type": "result", "id": rid, "ok": False, "error": "no matching begin"})
            continue
        _, rec, retry = pending
        pending = None
        vision = msg.get("vision")
        t0 = time.perf_counter()
        use_retry = usable(vision) and adaptive_ocr.prefer_retry(rec, retry, vision, overlaps)
        reading = retry if use_retry else rec
        partner = preserve_shortcuts(reading, vision)
        selected, added = refine_layout(reading, partner, rec)
        text = merge(selected, partner)
        merge_ms = (time.perf_counter() - t0) * 1000
        dump = msg.get("dump_rapid")
        if isinstance(dump, str) and dump:
            try:
                with open(dump, "a", encoding="utf-8") as fh:
                    record = dict(rec, model=model_id, adaptive_retry=retry is not None,
                                  adaptive_used=use_retry, vision_added=added)
                    fh.write(json.dumps(record, ensure_ascii=False) + "\n")
            except OSError:
                pass
        send({"type": "result", "id": rid, "ok": True, "text": text, "rapid_ok": rec["ok"],
              "rapid_error": rec["error"], "vision_ok": usable(vision), "rapid_ms": rec["ms"] + rec.get("adaptive_ms", 0),
              "merge_ms": round(merge_ms, 3)})
    elif op == "ping":
        send({"type": "pong"})
    elif op == "quit":
        break
    else:
        send({"type": "error", "error": "unknown op"})
