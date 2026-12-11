"""A bounded second RapidOCRLite reading for faint text on flat UI backgrounds."""
from collections import Counter

import numpy as np


TILE = 32
MAX_PIXELS = 8 * 1024 * 1024  # up to a 4K frame including detector padding
LOCAL_PIXELS = 2_000_000


def eligible(size, min_side):
    """Bound both tiling and the detector's larger padding on narrow strips."""
    w, h = size
    padded_w = max(min_side, w + (-w % TILE))
    padded_h = max(min_side, h + (-h % TILE))
    return min(w, h) >= 6 and padded_w * padded_h <= MAX_PIXELS


def _otsu(hist, area):
    """Per-tile Otsu split, dark pixel count and separation of the two class means."""
    left = hist.cumsum(axis=1)
    sums = (hist * np.arange(256)).cumsum(axis=1, dtype=np.float64)
    total = sums[:, -1:]
    # Between-class variance, up to a constant factor. Empty partitions score zero.
    variance = (sums * area - total * left) ** 2 / np.maximum(left * (area - left), 1)
    split = variance.argmax(axis=1)
    rows = np.arange(len(hist))
    weight = left[rows, split]
    mass = sums[rows, split]
    dark = mass / np.maximum(weight, 1)
    light = (total[:, 0] - mass) / np.maximum(area - weight, 1)
    return split, weight, light - dark


def enhance(luminance):
    """Return a same-size BGR image or None. Both readings use the original coordinates.

    Only stretch tiles with a flat background, a distinct minority of ink and
    a small separation between the two classes.
    """
    # On a large capture sample one pixel in four. Only consider a second
    # full-resolution reading if the faint ink shares a dominant background.
    full = np.asarray(luminance)
    large = full.size > LOCAL_PIXELS
    step = 2 if large else 1
    # Keep a tile 32 physical pixels wide even when sampling. Larger tiles can
    # hide a single muted table cell between two high-contrast rows.
    tile = TILE // step
    gray = full[::step, ::step]
    h, w = gray.shape
    padded = np.pad(gray, ((0, -h % tile), (0, -w % tile)), mode="edge")
    ny, nx = padded.shape[0] // tile, padded.shape[1] // tile
    area = tile * tile
    tiles = padded.reshape(ny, tile, nx, tile).transpose(0, 2, 1, 3).reshape(-1, area)
    # Avoid building histograms for empty tiles and ordinary high-contrast type.
    span = np.ptp(tiles, axis=1)
    idx = np.flatnonzero((span >= 6) & (span <= 100))
    if not len(idx):
        return None
    bins = tiles[idx] + 256 * np.arange(len(idx), dtype=np.int32)[:, None]
    hist = np.bincount(bins.ravel(), minlength=len(idx) * 256).reshape(-1, 256)
    split, weight, contrast = _otsu(hist, area)
    ink = np.minimum(weight, area - weight)
    faint = ((hist.max(axis=1) >= area * 0.45) & (ink >= area * 0.015) & (ink <= area * 0.40)
             & (contrast >= 6) & (contrast <= 78))
    idx = idx[faint]
    if not len(idx) or ink[faint].sum() < 60:
        return None

    bg = hist[faint].argmax(axis=1)[:, None]
    dark_ink = weight[faint, None] < area / 2
    spread = contrast[faint, None]
    # On a single background, use one transfer curve across the page. A dim
    # line can run through the same tiles as a high-contrast heading.
    page_hist = np.bincount(gray.ravel(), minlength=256)
    paper = page_hist.argmax()
    common = (bg[:, 0] == paper) & (dark_ink[:, 0] == (paper >= 128))
    if page_hist[paper] > 0.55 * gray.size and common.sum() > len(idx) / 2:
        gain = 230 / np.median(spread[common])
        curve = (np.arange(256) - paper) * gain + (255 if paper >= 128 else 0)
        enhanced = np.clip(curve, 0, 255).astype(np.uint8)[full]
        return np.repeat(enhanced[:, :, None], 3, axis=2)

    if large:
        return None

    # On a mixed background only change the faint tiles. A soft ramp around
    # the threshold preserves antialiasing on small letters, in either polarity.
    lo = np.where(dark_ink, 0, bg)
    hi = np.where(dark_ink, bg, 255)
    alpha = np.clip((tiles[idx] - split[faint, None]) / spread + 0.5, 0, 1)
    tiles[idx] = np.where(tiles[idx] == bg, bg, lo + alpha * (hi - lo))
    result = tiles.reshape(ny, nx, tile, tile).transpose(0, 2, 1, 3).reshape(padded.shape)
    return np.repeat(result[:h, :w, None], 3, axis=2)


def _pairs(text):
    # Character pairs tolerate differences in line breaks and column ordering.
    chars = "".join(text.split())
    return Counter(zip(chars, chars[1:]))


def _confidence(boxes):
    """Character-weighted confidence, compared only between two readings by the same engine."""
    weight = sum(len(b["text"]) for b in boxes)
    return sum(len(b["text"]) * (b["conf"] or 0) for b in boxes) / max(weight, 1)


def prefer_retry(original, retry, vision, overlaps):
    """A stronger reading needs independent support from Vision. Never trade away
    a substantial part of a page just because the shorter text agrees better."""
    if not retry or not retry["text"].strip():
        return False
    first, second = original["text"], retry["text"]
    reference = vision.get("text") or ""
    if first == second or first == reference or len(second) + 2 < 0.9 * len(first):
        return False
    expected = _pairs(reference)
    if not expected:
        return False

    def agreement(pairs):
        hits = (pairs & expected).total()
        return hits, 2 * hits / (pairs.total() + expected.total())

    initial, enhanced = _pairs(first), _pairs(second)
    old_hits, old_score = agreement(initial)
    hits, score = agreement(enhanced)
    if score < 0.65 or score <= old_score:
        # Vision can miss entire faint lines too. A more complete retry can have
        # a lower Dice score even while confirming more of Vision's reading.
        if (hits <= old_hits or hits < 0.85 * expected.total()
                or enhanced.total() > 2 * initial.total()
                or _confidence(retry["obs"]) <= max(0.9, _confidence(original["obs"]))):
            return False
        # With weak overall similarity, require the retry to independently
        # account for almost all character pairs in the first Rapid reading too.
        if score < 0.65 and (enhanced & initial).total() < 0.9 * initial.total():
            return False
    # A higher page score can hide the loss of a short but correct Rapid-only
    # label. Keep the first pass if the retry left a reliable text region blank.
    for box in original["obs"]:
        if (box["conf"] or 0) >= 0.9 and any(c.isalnum() for c in box["text"]):
            if not any(overlaps(box, other) for other in retry["obs"]):
                return False
    return True
