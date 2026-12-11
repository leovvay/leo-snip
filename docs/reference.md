# Leo Snip: reference

[Settings and defaults](#settings-and-defaults) · [HUD messages](#hud-messages) · [File mode](#file-mode) ·
[Helper protocol](#helper-protocol) · [Layout](#layout) · [Privacy and files on disk](#privacy-and-files-on-disk) ·
[Uninstall](#uninstall)

## Settings and defaults

Domain `local.leovvay.leosnip`. The numeric keys are read type-strictly: written as strings they are ignored and the
default applies, so write them with `-int` or `-float`.

| Key | Type | Default | Read |
| --- | --- | --- | --- |
| `hotkeyKeyCode` | integer | 19 (the "2" key; Carbon virtual key code) | at launch; set together with `hotkeyModifiers` |
| `hotkeyModifiers` | integer | 4864 = ⌃⇧⌘ (Carbon mask: ⌘ 256, ⇧ 512, ⌥ 2048, ⌃ 4096) | at launch; set together with `hotkeyKeyCode` |
| `joinLines` | boolean | false | live |
| `hideMenuBarIcon` | boolean | false | at launch (the Settings checkbox restarts the agent for you) |
| `skipScreenRecordingCheck` | boolean | false; skips the permission pre-check and goes straight to `screencapture` | live |
| `engineIdleSeconds` | number | 30; how long the engines stay loaded after the last capture; 0 = let them go at once | live |

Set the shortcut in Settings rather than with `defaults`; if you do write it, set both hotkey keys together, because
one without the other is ignored. `preparedBuild` is written by the app (the build whose engines were last warmed up)
and is not a setting.

```sh
defaults write local.leovvay.leosnip joinLines -bool true
defaults write local.leovvay.leosnip engineIdleSeconds -float 0     # release the engines right after each capture
defaults write local.leovvay.leosnip hotkeyKeyCode -int 19          # ⌃⇧⌘2; relaunch to apply
defaults write local.leovvay.leosnip hotkeyModifiers -int 4864
```

## HUD messages

The HUD appears near the cursor after a capture.

| HUD message | Meaning |
| --- | --- |
| Copied: N characters ("1 character" for one) | The text is on the clipboard: merged from both engines after a capture, or copied again by Copy Last Result |
| Copied: N characters / RapidOCRLite unavailable — Vision only | The Python helper is down; Apple Vision's text was copied |
| Copied: N characters / Vision unavailable — RapidOCRLite only | Apple Vision failed; RapidOCRLite's text was copied |
| No text found | The result was empty: nothing readable in the region, or both engines failed or no worker answered (the log says which) |
| Couldn't capture the region | `/usr/sbin/screencapture` could not be started. If it runs but writes no file, Leo Snip treats that as a cancel and shows nothing |
| Warming up models, please wait… | The region was ready before the engines were; it waits for them |
| Screen Recording access is required. Allow it in System Settings and restart Leo Snip. | The permission is missing, or a rebuild reset it |
| Couldn't change launch at login | The "Launch at Login" menu item failed |

## File mode

The same pipeline without UI, for verification and timing. Run these from the repo root, and run the binary inside the
bundle so it has the app's identity and resources. `paths.txt` is a text file you write, one image path per line.

```sh
BIN="build/Leo Snip.app/Contents/MacOS/LeoSnip"
"$BIN" --file Resources/warmup.png                             # merged text
"$BIN" --file Resources/warmup.png --json                      # + engine and timings
"$BIN" --files-from paths.txt --json                           # batch, one resident helper
"$BIN" --files-from paths.txt --json --passes 3                # go through the list 3 times
"$BIN" --warmup --json                                         # start-up only: time to ready
"$BIN" --files-from paths.txt --json --dump-records /tmp/rec   # also append vision.jsonl and rapid.jsonl there
```

`--dump-records DIR` creates `DIR` if needed and appends the Vision and RapidOCRLite records to `DIR/vision.jsonl` and
`DIR/rapid.jsonl`, so a rerun into the same directory adds to the old files. The RapidOCRLite text and detections
are from the original pass. `model` is `stock` for the wheel or the SHA-256 of the trained profile’s `profile.json`.
The helper also includes this value in its `ready` message. `adaptive_ms` measures contrast analysis and any second pass when eligible,
`adaptive_retry` indicates a second reading, `adaptive_used` indicates that it won, and `vision_added` counts
Vision-only boxes inserted before merging. The final text is in the CLI's `result` line. The raw dumps alone
cannot reproduce the adaptive reading.

`--login-item` acts on the copy of the app the binary is in. `BIN` above is the build copy, which `scripts/build.sh`
deletes and recreates on every rebuild, so use the installed copy:

```sh
APP_BIN="$HOME/Applications/Leo Snip.app/Contents/MacOS/LeoSnip"
"$APP_BIN" --login-item status                                 # "Launch at Login" for the installed copy
"$APP_BIN" --login-item on
"$APP_BIN" --login-item off
```

`--json` prints a `startup` line first (`ms`: total, venv_install, helper_ready, helper_import, helper_warm,
vision_warm), then one `result` line per image (`engine`: `hybrid` | `vision-only` | `rapid-only` | `none`, `chars`,
`ms`: total, vision, vision_ocr, rapid, rapid_engine, merge, merge_fn, and `text`), and a `summary` line last (image
and failure counts, resident memory of the app and the helper). `rapid_engine` includes the optional contrast pass.
`merge_fn` includes selection and layout recovery. The login item records where the app was when it was
registered: after moving the app, run `--login-item off`, then `--login-item on`.

**Logging.** `log stream --level info --predicate 'subsystem == "local.leovvay.leosnip"'`. Per capture:
`capture_ms vision_ms rapid_ms merge_ms total_ms engine chars`. The log also carries lifecycle events and error
messages: worker start and exit, shortcut registration, environment and helper errors (for example "uv not found at
…"). Leo Snip's log lines never contain the recognized text; file mode with `--json` or `--dump-records` does print or
write it.

## Helper protocol

JSON Lines over the helper's stdin/stdout, one request at a time; the full description is at the top of
`Resources/helper/ocr_helper.py`. The helper exits when its stdin closes.

| app -> helper | helper -> app |
| --- | --- |
| (start) | `{"type":"ready","protocol":1,"import_ms","init_ms","warm_ms","merge_sha256","python"}` or `{"type":"fatal","error"}` |
| `{"op":"begin","id":N,"path":"<image>"}` | `{"type":"rapid","id":N,"ok","error","ms","decode_ms","infer_ms"}` |
| `{"op":"merge","id":N,"vision":<record or null>}` | `{"type":"result","id":N,"ok","text","rapid_ok","rapid_error","vision_ok","rapid_ms","merge_ms"}` |
| `{"op":"ping"}` / `{"op":"quit"}` | `{"type":"pong"}` / exit |

The Vision record (`Recognition/VisionRecord.swift`): `ok`, `error` (always null as the app writes it), `text`,
`img_w`, `img_h`, `obs: [{text, conf, x, y, w, h}]` (normalized, top-left origin, conf `%.4f`, boxes `%.6f`).

## Layout

```
Package.swift   SwiftPM manifest (macOS 26, one executable target, no dependencies)
Sources/LeoSnip/
  App/          entry point, Agent (the resident process), its two event loops (AppDelegate with AppKit,
                HeadlessLoop without), AppController (wires the features), single-instance lock
  Worker/       the on-demand process: WorkerHost (worker side), WorkerClient (agent side: start, idle, exit),
                the wire protocol, and the agent's stand-ins for recognition, HUD, Settings and clipboard
  Capture/      RegionCapturing (interface), screencapture implementation, Screen Recording permission
  Hotkey/       HotkeyRegistering (interface), Carbon implementation, HotkeyCombo
  Recognition/  TextRecognitionService (interface), hybrid implementation, Vision recognizer and record,
                line reconstruction, RecognitionResult
  Helper/       OCRHelping (interface), Python process, supervisor (restart), venv installer
  UI/           status menu (agent), HUD and Settings window (worker), login item
  Output/       clipboard, line joining
  CLI/          file mode, --login-item
  Support/      identity, logging, preferences
Resources/      Info.plist, warm-up sample image, helper/ (ocr_helper.py, adaptive_ocr.py, hybrid_B.py, requirements.txt),
                Icon/ (AppIcon.icns goes into the bundle; AppIcon.svg and AppIcon-1024.png are its sources)
scripts/        build.sh, setup-venv.sh
docs/           benchmarks.md (how the numbers were measured), reference.md (this file)
icon.png        the icon used by the README
LICENSE         MIT
```

`build/` is git-ignored: a fresh clone runs `scripts/build.sh` first.

## Privacy and files on disk

Leo Snip's own code makes no network requests: the Swift sources and the Python helper contain no networking calls
(checked by reading the code, not by capturing traffic). The only network access is the creation of the Python
environment described in [Install](../README.md#install), where uv fetches Python 3.12 if needed and the wheels.

The region screenshot is written to a temporary directory readable only by your user (mode 0700) and deleted right
after recognition; the directory is emptied at launch and on quit, so a screenshot left behind when the app is killed
mid-recognition stays until the next launch.

The recognized text goes on the general system clipboard. Other apps and clipboard managers can read it, and macOS
may sync it to your other devices (Universal Clipboard); Leo Snip does not mark it as concealed or local-only.

Leo Snip's log lines never contain the recognized text: they carry per-capture timings, the engine and the character
count, plus lifecycle events and error messages. `helper.log` holds the Python helper's stderr (library messages and
errors); the helper's own code does not write the recognized text there.

| Path | What |
| --- | --- |
| `~/Library/Application Support/leo-snip/` | the Python environment (`venv`), `helper.log` (the last helper run only) and `agent.lock` |
| `$TMPDIR/leo-snip-captures/` | a region screenshot between capture and recognition |
| `~/Library/Caches/local.leovvay.leosnip/` | Apple Vision's compiled model, created by the system |
| `~/Library/Preferences/local.leovvay.leosnip.plist` | the settings above |

uv keeps its own cache and the managed Python it downloaded in its own data directories.

## Uninstall

1. While the app still exists, check the login item (it records the app's location; adjust the path if you put the
   app elsewhere): `"$HOME/Applications/Leo Snip.app/Contents/MacOS/LeoSnip" --login-item status`. If it prints
   `enabled` or `requires approval`, run the same command with `--login-item off`.
2. Quit Leo Snip (menu, `osascript -e 'quit app id "local.leovvay.leosnip"'`, for which macOS may ask whether Terminal
   may control Leo Snip the first time, or end the `LeoSnip` process in Activity Monitor).
3. Delete `~/Applications/Leo Snip.app`, and the clone with its `build/` folder if you no longer need it.
4. `rm -rf ~/Library/Application\ Support/leo-snip ~/Library/Caches/local.leovvay.leosnip`
5. `defaults delete local.leovvay.leosnip`
6. Remove "Leo Snip" under System Settings > Privacy & Security > Screen & System Audio Recording.
7. Optional: uv's package cache and its managed Python stay; remove them with uv's own commands if you want them gone.
