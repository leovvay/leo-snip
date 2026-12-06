# ocr-hotkey

Personal macOS menu-bar utility: press a hotkey, select a screen region, get the text in the clipboard.
Recognition is a hybrid of RapidOCRLite (lite, PP-OCRv6 + Indra weights) and Apple Vision, merged by the
"hybrid-B" rules that won a 200-screenshot benchmark (Russian/English/Ukrainian screens).

macOS 26+, Apple Silicon. Offline: nothing is sent anywhere. The only download is the one-time creation of the
Python environment for RapidOCRLite.

## Build and install

```sh
scripts/build.sh                       # -> build/OCR Hotkey.app (release, ad-hoc signed)
scripts/setup-venv.sh                  # optional: create the helper venv now instead of on first launch
ditto "build/OCR Hotkey.app" ~/Applications/"OCR Hotkey.app"
```

Requirements: Xcode command line tools (Swift 6.2+) and [uv](https://docs.astral.sh/uv/) at `~/.local/bin/uv`.

The app is signed ad hoc (`codesign -s -`), with no keychain identity. Every rebuild has a new code hash, so after
a rebuild macOS may ask for Screen Recording again: System Settings > Privacy & Security > Screen & System Audio
Recording, remove the old "OCR Hotkey" entry if it is stale, add the new one, relaunch.

## First run

1. Open `OCR Hotkey.app`. A viewfinder icon appears in the menu bar; the status line reads "Warming up…" until both
   engines are loaded (first launch of a new build: about 25-30 s while Vision compiles its model; later launches:
   under a second). If the helper venv is missing it is created first ("Setting up environment…").
2. Press ⌃⇧⌘2. The first time macOS asks for Screen Recording: allow it in System Settings and relaunch the app.
3. Press ⌃⇧⌘2 again, drag a region (Escape cancels). The HUD near the cursor says "Copied: N characters" and
   the text is on the clipboard.
4. To move to ⇧⌘2: free that shortcut in OhMyShot, then "Settings…" in the menu and press ⇧⌘2 in the shortcut
   field. ⇧⌘3, ⇧⌘4 and ⇧⌘5 are refused: they belong to the system.

Menu: "Recognize Region", "Copy Last Result", status line, "Join Lines" (join wrapped
lines with spaces, off by default), "Settings…", "Launch at Login", "Quit".

Defaults (domain `local.leovvay.ocrhotkey`): `hotkeyKeyCode` (virtual key code, default 19 = "2"),
`hotkeyModifiers` (Carbon mask: ⌘ 256, ⇧ 512, ⌥ 2048, ⌃ 4096; default 4864), `joinLines` (bool),
`skipScreenRecordingCheck` (bool; skips the permission pre-check and goes straight to `screencapture`).

## How it works

```
hotkey (Carbon RegisterEventHotKey)
  -> /usr/sbin/screencapture -i -x <tmp>.png        native Retina pixels, deleted right after recognition
  -> "begin" to the helper: RapidOCRLite starts     resident Python process, engine loaded at launch
     Apple Vision runs in the app, concurrently     RecognizeTextRequest, .accurate, ru-RU + en-US, correction on
  -> "merge" to the helper with the Vision record   hybrid_B.merge(rapid_record, vision_record)
  -> general pasteboard + HUD
```

- `Resources/helper/hybrid_B.py` is a byte-for-byte copy of the benchmark's frozen merge. The helper hashes it at
  start (sha256 `5738bef6…3eb2`) and refuses to run if it differs; `scripts/build.sh` checks the same.
- If the helper dies it is restarted once and the capture is repeated on the new process. If RapidOCRLite is
  unavailable (no venv, helper refuses to start, second death), the capture returns Vision-only text and the HUD
  says so. There is no `.fast` Vision fallback: it cannot read Cyrillic.
- A capture during warm-up waits for the engines (the HUD says "Warming up models, please wait…").
- Logging: `log stream --level info --predicate 'subsystem == "local.leovvay.ocrhotkey"'`. Per capture:
  `capture_ms vision_ms rapid_ms merge_ms total_ms engine chars`. The recognized text is never logged.

### Helper protocol

JSON Lines over the helper's stdin/stdout, one request at a time (full description at the top of
`Resources/helper/ocr_helper.py`):

| app -> helper | helper -> app |
| --- | --- |
| (start) | `{"type":"ready","protocol":1,"import_ms","init_ms","warm_ms","merge_sha256","python"}` or `{"type":"fatal","error"}` |
| `{"op":"begin","id":N,"path":"<image>"}` | `{"type":"rapid","id":N,"ok","error","ms","decode_ms","infer_ms"}` |
| `{"op":"merge","id":N,"vision":<record or null>}` | `{"type":"result","id":N,"ok","text","rapid_ok","rapid_error","vision_ok","rapid_ms","merge_ms"}` |
| `{"op":"ping"}` / `{"op":"quit"}` | `{"type":"pong"}` / exit |

The Vision record is what the benchmark's `ocrbench --boxes` wrote: `ok`, `text`, `img_w`, `img_h`,
`obs: [{text, conf, x, y, w, h}]` (normalized, top-left origin, conf `%.4f`, boxes `%.6f`).

## File mode (verification)

The same pipeline without UI; run the binary inside the bundle so it has the app's identity and resources:

```sh
BIN="build/OCR Hotkey.app/Contents/MacOS/OCRHotkey"
"$BIN" --file shot.png                      # merged text
"$BIN" --file shot.png --json               # + engine and timings
"$BIN" --files-from paths.txt --json        # batch, one resident helper; --passes N repeats the list
"$BIN" --warmup --json                      # start-up only: time to ready
"$BIN" --files-from paths.txt --json --dump-records /tmp/rec   # also write vision.jsonl / rapid.jsonl
"$BIN" --login-item status|on|off           # "Launch at Login" for this copy of the app, without the menu
```

`--json` prints one line per image (`type: result`, `engine`: `hybrid` | `vision-only` | `rapid-only` | `none`,
`ms`: total / vision / vision_ocr / rapid / rapid_engine / merge / merge_fn, `text`), a `startup` line first and
a `summary` line (resident memory of app and helper) last.

## Layout

```
Sources/OCRHotkey/
  App/          entry point, AppDelegate, AppController (wires the features)
  Capture/      RegionCapturing (interface), screencapture implementation, Screen Recording permission
  Hotkey/       HotkeyRegistering (interface), Carbon implementation, HotkeyCombo
  Recognition/  TextRecognitionService (interface), hybrid implementation, Vision recognizer + record
  Helper/       OCRHelping (interface), Python process, supervisor (restart), venv installer
  UI/           status menu, HUD, settings window, login item
  Output/       pasteboard, line joining
  CLI/          file mode
  Support/      identity, logging, preferences
Resources/      Info.plist, warm-up sample image, helper/ (ocr_helper.py, hybrid_B.py, requirements.txt)
                Icon/ (AppIcon.icns goes into the bundle; AppIcon.svg and AppIcon-1024.png are its sources)
scripts/        build.sh, setup-venv.sh
```

Files outside the repo: `~/Library/Application Support/ocr-hotkey/` (venv, `helper.log`) and
`~/Library/Caches/local.leovvay.ocrhotkey/` (Vision's compiled model, created by the system).
