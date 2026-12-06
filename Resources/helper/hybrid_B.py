#!/usr/bin/env python3
"""hybrid_B.py: hybrid merge "B" = LINE SELECTION + TOKEN REPAIR over RapidOCRLite and Apple Vision.

Inputs are the per-image records written by tool/rapid_server.py and `tool/ocrbench --boxes` (keys used: ok, text,
img_w, img_h, obs = [{"text","conf","x","y","w","h"}] with normalized top-left-origin boxes).

    merge(rapid_record, vision_record) -> str

CLI (run with python3 -I; the file has no local imports):
    hybrid_B.py <rapid.jsonl> <vision.jsonl> <out.jsonl> [--cases dev|test|all] [--split <split.json>]
writes one score.py-format record per image: api "hybrid-B", level "v1", langs "ru-RU,en-US", correction null, image,
run 1, cold false, idle false, ms = merge time, ok, error, text. The two inputs are joined by image basename.
--cases (default all) filters by the "dev"/"test" lists of split.json (default <this dir>/../results3/split.json).

How it works. Every rule and threshold was derived on the DEV half of corpus2 (odd case numbers) and checked on the
old 9-image corpus; TEST was never looked at.

 1. LAYOUT. RapidOCRLite owns rows and reading order (Vision reads tables column-wise and drops lines). Rapid
    detections are grouped into rows exactly like run_rapid.py's assemble() and checked against the record's own text.
    Each Vision observation joins the row it overlaps vertically; within a row, Rapid and Vision boxes that overlap
    horizontally form one unit (a text line, a table cell, a run of terminal columns). A Rapid unit without a Vision
    partner is kept as it is. A Vision fragment without a Rapid partner is ignored (on DEV these were stray bullets).

    R_nested: a Rapid detection lying mostly inside a larger Rapid detection of the same row is a duplicate / speck
    and is dropped (the only place where Rapid text is removed without Vision's say).

 2. LINE SELECTION (per unit read by both engines).
    - Rapid confidence (minimum over the unit's detections) below RC_LOW: Vision is preferred for this unit. If
      Rapid's text also contains characters that do not occur on screens (fullwidth forms, fractions, ...) or the two
      readings are too different to align, Vision's unit is taken whole; otherwise the unit is merged with Vision as
      the default side.
    - Otherwise Rapid is the default side; if the readings are too different to align (similarity of the
      look-alike-folded strings below SIM_MERGE) Rapid's unit is taken whole.
    Vision is never preferred when its text contains characters that do not occur on screens (its typical garbage)
    or is much shorter than Rapid's (below SHORT of its length: Vision drops text, Rapid does not).

 3. TOKEN REPAIR (units that are merged). The two readings are aligned character by character on a skeleton that
    folds Cyrillic/Latin twins and dash variants.
    Words (letter/digit/underscore runs):
      W_mixed    Rapid mixes scripts inside the word, Vision does not, same word shape -> Vision's word
      W_acronym  ... unless Vision's word is ALL-CAPS Cyrillic made only of twin letters -> Latin (CI, API)
      W_conf01   only digit/letter twins differ (0/O, 1/l): letter inside a letters-only run, digit inside a hex run
      W_amb      same shape, one engine all-Latin, the other all-Cyrillic, 2+ letters -> Latin
    Everything else:
      V_dash     dash variants: free-standing keeps Rapid's em dash, glued to a word/number is a hyphen;
                 Rapid's glued em dash where Vision has two hyphens is "--"
      H_brace    ( vs { and ) vs }: the brace wins, whoever read it
      H_double   Vision has one more "-" / "_" next to the same character: take it (Rapid collapses repeats)
      H_junk     a lone "-", "◦" or "|" token at the start of the unit or of a word that Vision does not see: dropped
      H_exotic   Rapid printed ™ £ § ¢ © ® or an off-screen character, Vision plain ASCII: Vision
      H_space_closer / H_space_dot   Rapid's space before , . ; : ? ! or after a dot inside an identifier goes if
                 Vision has none
      H_space_digit  Vision's space between digits or before % is added (digit grouping)
      H_sep      "," vs "." between digits: Vision, unless the text is tiny relative to the image
      Vision's other extra spaces and anything not listed keep the default side's reading; characters that do not
      occur on screens are never taken from Vision.

 4. CLEAN-UP of every output line (single engine, changes nothing in the DEV / old-corpus ground truth):
      C_script   a word that still mixes scripts follows its script-exclusive letters (else the majority)
      C_digit    digits + twin-only Cyrillic letters are Latin (5xx, p95)
      C_stop     He/Ha/Ho/... before a word with Cyrillic-only letters are Cyrillic (Не удалось)
      C_space_comma  "token ," -> "token,"
      C_space_dot    "token ." -> "token." on lines with Cyrillic words, not after a clock time

merge() never raises. No usable Vision record -> Rapid text with the clean-up. No usable Rapid record -> Vision text.
"""
import difflib
import json
import os
import re
import statistics
import sys
import time

API, LEVEL, LANGS = "hybrid-B", "v1", "ru-RU,en-US"

# ---- thresholds; in brackets the range over which DEV and old-corpus scores do not change
RC_LOW = 0.88      # Rapid unit confidence below which Vision is preferred                       [0.88 .. 0.89]
SHORT = 0.75       # ... but never if Vision's unit is shorter than this share of Rapid's         [0.70 .. 0.80]
SIM_MERGE = 0.5    # loose-skeleton similarity below which a unit is not merged token by token   [0.20 .. 0.65]
REL_FINE = 0.008   # text height / longest image side below which Vision's "," vs "." is ignored [0.007 .. 0.0095]
SHAPE_SIM = 0.7    # loose similarity that still counts as "same word shape" in W_mixed          [0.40 .. 0.80]
MIN_OV = 0.5       # Vision box joins a Rapid row if vertical overlap covers this share of the thinner one [0.2 .. 0.8]
DEDUPE = 0.7       # Vision box this much inside a wider Vision box of the same row is a duplicate         [0.4 .. 0.9]
NEST = 0.7         # Rapid box with this share of its area inside a larger Rapid box of the row is dropped [0.3 .. 0.85]
LINK = 0.25        # Rapid and Vision boxes form one unit if they share this much of the narrower width    [0.02 .. 0.9]

# ---- analysis hooks (not used in production)
DISABLED = set()   # rule names switched off for ablation
STATS = None       # dict collecting rule-fire counts when set


def _on(rule):
    return rule not in DISABLED


def _hit(rule):
    if STATS is not None:
        STATS[rule] = STATS.get(rule, 0) + 1


# ---------------------------------------------------------------------------------------------------------------------
# characters
# ---------------------------------------------------------------------------------------------------------------------
# Cyrillic / Latin twins (scriptfix.py pairs plus upper-case I, J, S)
_TWINS = [(0x0410, "A"), (0x0412, "B"), (0x0415, "E"), (0x041A, "K"), (0x041C, "M"), (0x041D, "H"), (0x041E, "O"),
          (0x0420, "P"), (0x0421, "C"), (0x0422, "T"), (0x0425, "X"), (0x0423, "Y"), (0x0430, "a"), (0x0435, "e"),
          (0x043E, "o"), (0x0440, "p"), (0x0441, "c"), (0x0443, "y"), (0x0445, "x"), (0x0456, "i"), (0x0458, "j"),
          (0x0455, "s"), (0x0406, "I"), (0x0408, "J"), (0x0405, "S")]
C2L = {chr(c): l for c, l in _TWINS}
L2C = {l: chr(c) for c, l in _TWINS}
EM_DASH = "\u2014"
DASHES = "\u2013\u2014\u2212\u2010\u2011\u2012"   # en, em, minus, hyphen, non-breaking hyphen, figure dash
APOS = "\u02bc\u2019\u2018\u00b4`"                # modifier apostrophe, right/left single quote, acute, backtick
DQUOT = "\u201c\u201d\u201e"
# loose shape twins: ONLY for measuring similarity, never for rewriting
_LOOSE = {"\u0433": "r", "\u043f": "n", "\u0438": "u", "\u043a": "k", "\u043c": "m", "\u0442": "t", "\u0437": "3",
          "\u0431": "6", "\u0451": "e", "\u0439": "u", "\u0457": "i", "\u0432": "b", "\u043d": "h", "\u044c": "b",
          "\u044f": "r", "\u0447": "4", "\u0434": "g", "\u043b": "n", "\u0448": "w", "\u0449": "w",
          "0": "o", "1": "l", "|": "l", "!": "l"}
# typographic characters that do occur in screen text; any other character outside ASCII / Cyrillic is "off-screen"
_TYPO_OK = set("\u00ab\u00bb\u2014\u2013\u00b7\u2022\u2116\u00b0\u2026\u00d7\u20ac\u00a3\u20bd\u20b4\u2192\u2190"
               "\u2191\u2193\u00b1\u2264\u2265\u2260\u2248\u00a9\u00ae\u2122\u2019\u2018\u201c\u201d\u201e\u00a2\u00a7")
# symbols Rapid invents inside code / terminal text
_R_SUSPECT = set("\u2122\u00a3\u00a7\u00a2\u00a9\u00ae")   # (TM), pound, section, cent, (C), (R)
_JUNK_TOK = "-\u25e6|"     # lone tokens Rapid invents from gutters and borders: hyphen, white bullet, bar
_CLOSERS = ",.;:?!"
_DIGIT_TWINS = {"0": "Oo\u041e\u043e", "1": "lI|"}   # zero vs Latin / Cyrillic O, one vs l, I, bar
_HEX = set("0123456789abcdefABCDEF")


def _is_cyr(ch):
    return "\u0400" <= ch <= "\u052f" and ch.isalpha()


def _is_lat(ch):
    o = ord(ch)
    return ch.isalpha() and (o < 0x250 or 0x1e00 <= o <= 0x1eff)


def _skel_char(ch):
    c = C2L.get(ch)
    if c:
        return c
    if ch in DASHES:
        return "-"
    if ch in APOS:
        return "'"
    if ch in DQUOT:
        return '"'
    return ch


def _skel(s):
    return "".join(_skel_char(c) for c in s)


def _loose(s):
    out = []
    for ch in s:
        if ch.isspace():
            continue
        c = _skel_char(ch).lower()
        c = _LOOSE.get(c, c)
        out.append(C2L.get(c, c))
    return "".join(out)


def _offscreen(ch):
    o = ord(ch)
    if o < 0x7f or 0x400 <= o <= 0x4ff:
        return False
    return ch not in _TYPO_OK


def _scripts(w):
    """(latin, cyrillic, latin-exclusive, cyrillic-exclusive, digits) letter counts; exclusive = has no twin."""
    lat = cyr = lx = cx = dig = 0
    for ch in w:
        if _is_cyr(ch):
            cyr += 1
            if ch not in C2L:
                cx += 1
        elif _is_lat(ch):
            lat += 1
            if ch not in L2C:
                lx += 1
        elif ch.isdigit():
            dig += 1
    return lat, cyr, lx, cx, dig


def _to_lat(w):
    return "".join(C2L.get(c, c) for c in w)


def _to_cyr(w):
    return "".join(L2C.get(c, c) for c in w)


def _ratio(a, b):
    if not a and not b:
        return 1.0
    return difflib.SequenceMatcher(None, a, b, autojunk=False).ratio()


# ---------------------------------------------------------------------------------------------------------------------
# 4. single-engine clean-up
# ---------------------------------------------------------------------------------------------------------------------
_WORD = re.compile(r"[^\W_]+", re.UNICODE)
_AFTER_TOKEN = r"(?<=[^\W_]|[)\]}\u00bb\"'%])"
_BEFORE_GAP = r"(?=\s|$|[)\]}\u00bb\"'])"
_SP_COMMA = re.compile(_AFTER_TOKEN + r" ," + _BEFORE_GAP)
_SP_DOT = re.compile(r"(?<![0-9]:[0-9]{2})" + _AFTER_TOKEN + r" \." + _BEFORE_GAP)
_CYR_WORD3 = re.compile(r"[\u0400-\u052f]{3,}")
# capitalised Russian / Ukrainian function words made only of twin letters, as both engines print them in Latin
_CYR_STOP = ("He", "Ha", "Ho", "Bo", "Co", "To", "Ta", "Te", "Ty", "Bce", "Ee", "OH", "HE", "HA", "HO")
_STOP_RE = re.compile(r"(?<![^\W_])(" + "|".join(sorted(_CYR_STOP, key=len, reverse=True)) + r")(?= ([^\W\d_]+))")


def _fix_word_script(w):
    lat, cyr, lx, cx, dig = _scripts(w)
    if not lat or not cyr:
        return w
    if lx and not cx:
        return _to_lat(w)
    if cx and not lx:
        return _to_cyr(w)
    if lat > cyr:
        return _to_lat(w)
    if cyr > lat:
        return _to_cyr(w)
    return w


def _fix_word_digits(w):
    lat, cyr, lx, cx, dig = _scripts(w)
    if dig and cyr and not cx and not lat:
        return _to_lat(w)
    return w


def _fix_stop(m):
    lat, cyr, lx, cx, dig = _scripts(m.group(2))
    return _to_cyr(m.group(1)) if cx and not lx else m.group(1)


def _cleanup(line):
    out = line
    if _on("C_script"):
        out = _WORD.sub(lambda m: _fix_word_script(m.group(0)), out)
    if _on("C_digit"):
        out = _WORD.sub(lambda m: _fix_word_digits(m.group(0)), out)
    if _on("C_stop"):
        out = _STOP_RE.sub(_fix_stop, out)
    if _on("C_space_comma"):
        out = _SP_COMMA.sub(",", out)
    if _on("C_space_dot") and _CYR_WORD3.search(out):
        out = _SP_DOT.sub(".", out)
    return out


# ---------------------------------------------------------------------------------------------------------------------
# 3. token repair
# ---------------------------------------------------------------------------------------------------------------------
def _conf01(w, s):
    """w (Rapid) and s (Vision), same length, differ only at digit/letter twins. Letter if the rest of the alphanumeric
    run is letters only (TIME0UT), digit if the run is hex-like with 4+ digits (0x7b3e04d9cla5f268), else undecided."""
    diff = []
    for k, (a, b) in enumerate(zip(w, s)):
        if a == b:
            continue
        if (a in _DIGIT_TWINS and b in _DIGIT_TWINS[a]) or (b in _DIGIT_TWINS and a in _DIGIT_TWINS[b]):
            diff.append(k)
        else:
            return None
    out, changed = list(w), False
    for k in diff:
        lo = k
        while lo > 0 and w[lo - 1].isalnum():
            lo -= 1
        hi = k + 1
        while hi < len(w) and w[hi].isalnum():
            hi += 1
        if w[lo:lo + 2].lower() == "0x":
            lo += 2
        rest = [w[i] for i in range(lo, hi) if i not in diff]
        letters = sum(c.isalpha() for c in rest)
        digits = sum(c.isdigit() for c in rest)
        a, b = w[k], s[k]
        dig, let = (a, b) if a.isdigit() else (b, a)
        if digits == 0 and letters >= 3:
            pick = let
        elif digits >= 4 and all(c in _HEX for c in rest):
            pick = dig
        else:
            continue
        if pick != out[k]:
            out[k], changed = pick, True
    return "".join(out) if changed else None


def _word_rule(w, s):
    """w = a Rapid word, s = the Vision text aligned to it. Return the replacement, or None for no decision."""
    if not s or s == w or not all(c.isalnum() or c == "_" for c in s):
        return None
    wl, wc, wlx, wcx, wd = _scripts(w)
    sl, sc, slx, scx, sd = _scripts(s)
    w_mixed, s_mixed = bool(wl and wc), bool(sl and sc)
    same_shape = _skel(w) == _skel(s)
    if w_mixed and not s_mixed:
        if not _on("W_mixed") or not (same_shape or _ratio(_loose(w), _loose(s)) >= SHAPE_SIM):
            return None
        if _on("W_acronym") and sc and not scx and same_shape and len(s) >= 2 and s.isupper():
            _hit("W_acronym")
            return _to_lat(w)
        if (wlx and not wcx and sc) or (wcx and not wlx and sl):
            return None  # Rapid's own exclusive letters contradict Vision's script: the clean-up decides
        _hit("W_mixed")
        return s
    if _on("W_conf01") and len(w) == len(s):
        rep = _conf01(w, s)
        if rep is not None:
            _hit("W_conf01")
            return rep
    if _on("W_amb") and same_shape and not w_mixed and not s_mixed and len(w) >= 2 \
            and ((wl and sc and not wc and not sl) or (wc and sl and not wl and not sc)):
        _hit("W_amb")
        return w if wl else s
    return None


def _variant_rule(R, V, i, j):
    """R[i] and V[j] differ but share a skeleton character (script twin, dash variant, quote variant)."""
    r, v = R[i], V[j]
    if _on("V_dash") and (r in DASHES or v in DASHES):
        left = R[i - 1] if i > 0 else " "
        right = R[i + 1] if i + 1 < len(R) else " "
        if left.isspace() and right.isspace():
            return r  # free-standing: Vision flattens em dashes to hyphens, Rapid's dash stays
        if r == EM_DASH and right.isalpha() and (V[j + 1:j + 2] == "-" or (j > 0 and V[j - 1] == "-")):
            _hit("V_ddash")
            return "--"
        _hit("V_dash")
        return "-"  # glued to a word or number: a hyphen
    return r


def _hunk_rule(R, V, i1, i2, j1, j2, ctx):
    rs, vs = R[i1:i2], V[j1:j2]
    left = R[i1 - 1] if i1 > 0 else ""
    right = R[i2] if i2 < len(R) else ""
    if any(_offscreen(c) for c in vs):
        return rs
    if _on("H_exotic") and rs and vs and len(vs) <= len(rs) + 1 and any(_offscreen(c) or c in _R_SUSPECT for c in rs) \
            and all(" " < c < "\x7f" for c in vs):
        _hit("H_exotic")
        return vs
    if rs == " " and vs == "":
        if _on("H_space_closer") and right and right in _CLOSERS \
                and (i2 + 1 >= len(R) or R[i2 + 1].isspace() or R[i2 + 1] in "\u00bb)\"'"):
            _hit("H_space_closer")
            return ""
        if _on("H_space_dot") and left == "." and i1 >= 2 and R[i1 - 2].isalnum() and right.isalnum():
            _hit("H_space_dot")
            return ""
        return rs
    if _on("H_double") and rs == "" and vs in ("-", "_") and (left == vs or right == vs):
        _hit("H_double")
        return vs
    if rs == "" and vs == " ":
        if _on("H_space_digit") and left.isdigit() and (right.isdigit() or right == "%"):
            _hit("H_space_digit")
            return " "
        return rs
    if _on("H_junk") and vs == "" and len(rs) == 2 and rs[0] in _JUNK_TOK and rs[1] == " " and (i1 == 0 or left.isspace()):
        _hit("H_junk")
        return ""
    if _on("H_brace") and rs and len(rs) == len(vs):
        res, hit = [], False
        for r, v in zip(rs, vs):
            if (r == "(" and v == "{") or (r == ")" and v == "}"):
                res.append(v)
                hit = True
            elif (r == "{" and v == "(") or (r == "}" and v == ")"):
                res.append(r)
                hit = True
            else:
                res.append(r)
        if hit:
            _hit("H_brace")
            return "".join(res)
    if _on("H_sep") and len(rs) == 1 and len(vs) == 1 and rs in ",." and vs in ",." and left.isdigit() and right.isdigit() \
            and (ctx.get("rel") is None or ctx["rel"] >= REL_FINE):
        _hit("H_sep")
        return vs
    if ctx.get("prefer_v"):
        # low-confidence Rapid unit: unlisted differences go to Vision, except spacing, quote style and anything
        # that would shorten letters / digits (Vision drops text, Rapid does not)
        if " " in rs or " " in vs:
            return rs
        if rs and vs and all(c in "\"'`" for c in rs + vs):
            return rs
        if len(vs) < SHORT * len(rs) and any(c.isalnum() for c in rs):
            return rs
        _hit("L_lowconf_hunk")
        return vs
    return rs


def _merge_unit(R, V, ctx):
    """Character alignment of the two readings on the skeleton, word rules first, then hunk rules."""
    ops = difflib.SequenceMatcher(None, _skel(R), _skel(V), autojunk=False).get_opcodes()
    n = len(R)
    prefer_v = bool(ctx.get("prefer_v"))
    # R boundary -> V boundary; around a Vision insert the start side maps after it and the end side before it
    bstart, bend = [None] * (n + 1), [None] * (n + 1)
    for tag, i1, i2, j1, j2 in ops:
        if tag == "equal":
            for k in range(i2 - i1 + 1):
                if bend[i1 + k] is None:
                    bend[i1 + k] = j1 + k
                bstart[i1 + k] = j1 + k
        else:
            if bend[i1] is None:
                bend[i1] = j1
            bstart[i2] = j2
            if i1 < i2:
                if bstart[i1] is None:
                    bstart[i1] = j1
                bend[i2] = j2
    resolved = {}                 # word start -> (word end, replacement)
    wid = [None] * (n + 1)        # position -> start of the resolved word covering it
    for m in re.finditer(r"\w+", R, re.UNICODE):
        a, b = m.span()
        ja, jb = bstart[a], bend[b]
        if ja is None or jb is None or jb < ja:
            continue
        w, s = R[a:b], V[ja:jb]
        rep = _word_rule(w, s)
        if rep is None and prefer_v and s and s != w and len(s) >= SHORT * len(w) \
                and not any(_offscreen(c) or c.isspace() for c in s):
            _hit("L_lowconf_word")
            rep = s
        if rep is not None and rep != w:
            resolved[a] = (b, rep)
            for k in range(a, b):
                wid[k] = a
    out = []
    for tag, i1, i2, j1, j2 in ops:
        if tag == "equal":
            for k in range(i2 - i1):
                i, j = i1 + k, j1 + k
                if i in resolved:
                    out.append(resolved[i][1])
                if wid[i] is not None:
                    continue
                out.append(R[i] if R[i] == V[j] else _variant_rule(R, V, i, j))
            continue
        if i1 == i2:
            if 0 < i1 < n and wid[i1] is not None and wid[i1 - 1] == wid[i1]:
                continue  # Vision insert inside a word that was resolved as a whole
            out.append(_hunk_rule(R, V, i1, i2, j1, j2, ctx))
            continue
        if any(wid[k] is not None for k in range(i1, i2)):
            for k in range(i1, i2):  # (part of) a resolved word: replacement at its start, Rapid for the rest
                if k in resolved:
                    out.append(resolved[k][1])
                if wid[k] is None:
                    out.append(R[k])
            continue
        out.append(_hunk_rule(R, V, i1, i2, j1, j2, ctx))
    return "".join(out)


# ---------------------------------------------------------------------------------------------------------------------
# 2. line selection
# ---------------------------------------------------------------------------------------------------------------------
def _select_and_merge(R, V, ctx):
    """One unit read by both engines -> merged text."""
    if R == V:
        return R
    lr, lv = _loose(R), _loose(V)
    sim = _ratio(lr, lv)
    rc = ctx.get("rconf")
    prefer_v = _on("L_lowconf") and rc is not None and rc < RC_LOW and not any(_offscreen(c) for c in V) \
        and len(lv) >= SHORT * len(lr)  # never when Vision's unit is much shorter: it drops text, Rapid does not
    ctx["prefer_v"] = prefer_v
    if prefer_v and (sim < SIM_MERGE or any(_offscreen(c) for c in R)):
        _hit("L_lowconf_whole")
        return V
    if sim < SIM_MERGE:
        _hit("L_lowsim_rapid")
        return R
    if prefer_v:
        _hit("L_lowconf_merge")
    return _merge_unit(R, V, ctx)


# ---------------------------------------------------------------------------------------------------------------------
# 1. layout
# ---------------------------------------------------------------------------------------------------------------------
def _rapid_rows(obs):
    """Same grouping as run_rapid.py assemble(): sort by y centre, start a new row when the centre is more than
    0.6 * median height below the running row mean, order each row by x."""
    items = [(o["y"] + o["h"] / 2.0, o["x"], o["h"], i) for i, o in enumerate(obs)]
    items.sort(key=lambda t: t[0])
    mh = statistics.median([t[2] for t in items]) or 1.0
    rows, cur = [], [items[0]]
    for it in items[1:]:
        if it[0] - sum(t[0] for t in cur) / len(cur) > 0.6 * mh:
            rows.append(cur)
            cur = [it]
        else:
            cur.append(it)
    rows.append(cur)
    return [[t[3] for t in sorted(r, key=lambda t: t[1])] for r in rows]


def _match_line(line, cand, obs):
    """Detections (in x order) whose texts joined by single spaces give `line`; None if there is no such set."""
    cand = sorted(cand, key=lambda i: obs[i]["x"])
    budget = [20000]

    def rec(pos, start, acc):
        budget[0] -= 1
        if budget[0] < 0:
            return None
        for k in range(start, len(cand)):
            t = obs[cand[k]]["text"]
            if t and line.startswith(t, pos):
                end = pos + len(t)
                if end == len(line):
                    return acc + [cand[k]]
                if line[end] == " ":
                    r = rec(end + 1, k + 1, acc + [cand[k]])
                    if r is not None:
                        return r
        return None

    return rec(0, 0, []) if line else None


def _rows_anchored(obs, text):
    """Rows from geometry. If they do not reproduce the record's own text (box centre vs polygon mean can disagree),
    rebuild them from the text lines; None if the detections cannot be matched to the text at all."""
    rows = _rapid_rows(obs)
    if "\n".join(" ".join(obs[i]["text"] for i in r) for r in rows) == text:
        return rows
    order = sorted(range(len(obs)), key=lambda i: obs[i]["y"] + obs[i]["h"] / 2.0)
    used, out = set(), []
    for line in text.split("\n"):
        pick = _match_line(line, [i for i in order if i not in used][:60], obs)
        if pick is None:
            return None
        used.update(pick)
        out.append(pick)
    return out if len(used) == len(obs) else None


def _drop_nested(robs, row):
    """Rapid sometimes detects the same glyphs twice (big tile numbers) or a speck inside a word: a detection whose
    box lies mostly inside a larger detection of the same row is dropped."""
    if len(row) < 2 or not _on("R_nested"):
        return row
    keep = []
    for i in row:
        a = robs[i]
        area = a["w"] * a["h"]
        nested = False
        for k in row:
            b = robs[k]
            if k == i or b["w"] * b["h"] <= area:
                continue
            iw = min(a["x"] + a["w"], b["x"] + b["w"]) - max(a["x"], b["x"])
            ih = min(a["y"] + a["h"], b["y"] + b["h"]) - max(a["y"], b["y"])
            if iw > 0 and ih > 0 and area > 0 and iw * ih >= NEST * area:
                nested = True
                break
        if nested:
            _hit("R_nested")
        else:
            keep.append(i)
    return keep or row


def _assign_vision(robs, rows, vobs):
    bands = []
    for row in rows:
        y0 = min(robs[i]["y"] for i in row)
        y1 = max(robs[i]["y"] + robs[i]["h"] for i in row)
        bands.append((y0, y1, (y0 + y1) / 2.0))
    per = [[] for _ in rows]
    for j, o in enumerate(vobs):
        a, b = o["y"], o["y"] + o["h"]
        best = None
        for k, (y0, y1, c) in enumerate(bands):
            ov = min(b, y1) - max(a, y0)
            if ov <= 0 or ov / max(1e-9, min(b - a, y1 - y0)) < MIN_OV:
                continue
            key = (-ov, abs((a + b) / 2.0 - c))
            if best is None or key < best[0]:
                best = (key, k)
        if best is not None:
            per[best[1]].append(j)
    return per


def _xov(a, b):
    return min(a["x"] + a["w"], b["x"] + b["w"]) - max(a["x"], b["x"])


def _dedupe(vobs, idxs):
    keep = []
    for j in sorted(idxs, key=lambda j: -vobs[j]["w"]):
        if not any(_xov(vobs[j], vobs[k]) >= DEDUPE * vobs[j]["w"] for k in keep):
            keep.append(j)
    return keep


def _units(robs, row, vobs, vidx):
    """Connected components of horizontally overlapping Rapid / Vision boxes of one row, left to right."""
    nodes = [(0, i, robs[i]) for i in row] + [(1, j, vobs[j]) for j in vidx]
    par = list(range(len(nodes)))

    def find(a):
        while par[a] != a:
            par[a] = par[par[a]]
            a = par[a]
        return a

    for a in range(len(nodes)):
        for b in range(a + 1, len(nodes)):
            if nodes[a][0] != nodes[b][0]:
                oa, ob = nodes[a][2], nodes[b][2]
                if _xov(oa, ob) >= LINK * min(oa["w"], ob["w"]):
                    par[find(a)] = find(b)
    groups = {}
    for a, nd in enumerate(nodes):
        groups.setdefault(find(a), []).append(nd)
    out = []
    for g in groups.values():
        rs = sorted([nd[1] for nd in g if nd[0] == 0], key=lambda i: robs[i]["x"])
        vs = sorted([nd[1] for nd in g if nd[0] == 1], key=lambda j: vobs[j]["x"])
        out.append((min(nd[2]["x"] for nd in g), rs, vs))
    out.sort(key=lambda t: t[0])
    return [(rs, vs) for _, rs, vs in out]


def _valid_obs(obs):
    if not isinstance(obs, list) or not obs:
        return False
    for o in obs:
        if not isinstance(o, dict) or not isinstance(o.get("text"), str):
            return False
        for k in ("x", "y", "w", "h"):
            v = o.get(k)
            if isinstance(v, bool) or not isinstance(v, (int, float)) or v != v:
                return False
    return True


def _minconf(obs, idxs):
    cs = [obs[i].get("conf") for i in idxs]
    cs = [c for c in cs if isinstance(c, (int, float)) and not isinstance(c, bool)]
    return min(cs) if cs else None


# ---------------------------------------------------------------------------------------------------------------------
# public API
# ---------------------------------------------------------------------------------------------------------------------
def _usable(rec):
    return isinstance(rec, dict) and bool(rec.get("ok")) and isinstance(rec.get("text"), str)


def merge(rapid_record, vision_record):
    """Merge one image's RapidOCRLite record and Apple Vision record into one text. Never raises."""
    r_ok, v_ok = _usable(rapid_record), _usable(vision_record)
    r_text = rapid_record["text"] if r_ok else ""
    v_text = vision_record["text"] if v_ok else ""
    if not r_ok or not r_text.strip():
        return v_text
    try:
        robs = rapid_record.get("obs")
        if not _valid_obs(robs):
            return "\n".join(_cleanup(line) for line in r_text.split("\n"))
        rows = _rows_anchored(robs, r_text)
        if rows is None:  # boxes and text disagree: do not trust the boxes
            return "\n".join(_cleanup(line) for line in r_text.split("\n"))
        rows = [_drop_nested(robs, row) for row in rows]
        vobs = vision_record.get("obs") if v_ok else None
        if not _valid_obs(vobs):
            return "\n".join(_cleanup(" ".join(robs[i]["text"] for i in row)) for row in rows)
        img_w, img_h = rapid_record.get("img_w"), rapid_record.get("img_h")
        if not all(isinstance(d, (int, float)) and not isinstance(d, bool) and d > 0 for d in (img_w, img_h)):
            img_w = img_h = None
        lines = []
        for row, vi in zip(rows, _assign_vision(robs, rows, vobs)):
            parts = []
            for rs, vs in _units(robs, row, vobs, _dedupe(vobs, vi)):
                if not rs:
                    continue
                rt = " ".join(robs[i]["text"] for i in rs)
                if vs:
                    vt = " ".join(vobs[j]["text"] for j in vs)
                    ctx = {"rconf": _minconf(robs, rs), "rel": None}
                    if img_w:
                        ctx["rel"] = statistics.median(robs[i]["h"] for i in rs) * img_h / float(max(img_w, img_h))
                    try:
                        rt = _select_and_merge(rt, vt, ctx)
                    except Exception:
                        pass  # keep Rapid's unit
                parts.append(rt)
            lines.append(_cleanup(" ".join(p for p in parts if p)))
        return "\n".join(lines)
    except Exception:
        try:
            return "\n".join(_cleanup(line) for line in r_text.split("\n"))
        except Exception:
            return r_text


def _load(path):
    recs, order = {}, []
    with open(path, encoding="utf-8") as fh:
        for ln in fh:
            ln = ln.strip()
            if not ln:
                continue
            try:
                o = json.loads(ln)
            except ValueError:
                continue
            if isinstance(o, dict) and isinstance(o.get("image"), str) and o.get("type") is None:
                key = os.path.basename(o["image"])
                if key not in recs:
                    order.append(key)
                recs[key] = o
    return recs, order


def main(argv):
    cases, split, pos = "all", None, []
    args = list(argv[1:])
    i = 0
    while i < len(args):
        if args[i] in ("--cases", "--split") and i + 1 < len(args):
            if args[i] == "--cases":
                cases = args[i + 1]
            else:
                split = args[i + 1]
            i += 2
        else:
            pos.append(args[i])
            i += 1
    if len(pos) != 3 or cases not in ("dev", "test", "all"):
        sys.stderr.write("usage: python3 -I hybrid_B.py <rapid.jsonl> <vision.jsonl> <out.jsonl> "
                         "[--cases dev|test|all] [--split <split.json>]\n")
        return 2
    rapid_path, vision_path, out_path = pos
    keep = None
    if cases != "all":
        split = split or os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "results3", "split.json")
        with open(split, encoding="utf-8") as fh:
            keep = set(json.load(fh)[cases])
    rr, order = _load(rapid_path)
    vv, vorder = _load(vision_path)
    order += [k for k in vorder if k not in rr]
    n = 0
    with open(out_path, "w", encoding="utf-8") as fo:
        for img in order:
            if keep is not None and os.path.splitext(img)[0] not in keep:
                continue
            r, v = rr.get(img), vv.get(img)
            ok = _usable(r) or _usable(v)
            err = None if ok else "no usable record from either engine"
            t0 = time.perf_counter()
            try:
                text = merge(r, v)
            except Exception as e:  # merge() does not raise; belt and braces
                ok, err, text = False, repr(e)[:300], ""
            ms = (time.perf_counter() - t0) * 1000.0
            fo.write(json.dumps({"api": API, "level": LEVEL, "langs": LANGS, "correction": None, "image": img, "run": 1,
                                 "cold": False, "idle": False, "ms": round(ms, 3), "ok": ok, "error": err, "text": text},
                                ensure_ascii=False) + "\n")
            n += 1
    sys.stderr.write("hybrid-B: wrote %d records to %s (cases=%s)\n" % (n, out_path, cases))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
