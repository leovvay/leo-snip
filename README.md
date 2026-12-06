# Leo Snip

Personal macOS menu-bar utility: press a hotkey, select a screen region, get the text in the clipboard.
Recognition is a hybrid of RapidOCRLite (lite, PP-OCRv6 + Indra weights) and Apple Vision, merged by the
"hybrid-B" rules that won a 200-screenshot benchmark (Russian/English/Ukrainian screens).

macOS 26+, Apple Silicon. Offline: nothing is sent anywhere. The only download is the one-time creation of the
Python environment for RapidOCRLite.

## Build and install

```sh
scripts/build.sh                       # -> build/Leo Snip.app (release, ad-hoc signed)
scripts/setup-venv.sh                  # optional: create the helper venv now instead of on first launch
ditto "build/Leo Snip.app" ~/Applications/"Leo Snip.app"
```

Requirements: Xcode command line tools (Swift 6.2+) and [uv](https://docs.astral.sh/uv/) at `~/.local/bin/uv`.

The app is signed ad hoc (`codesign -s -`), with no keychain identity. Every rebuild has a new code hash, so after
a rebuild macOS may ask for Screen Recording again: System Settings > Privacy & Security > Screen & System Audio
Recording, remove the old "Leo Snip" entry if it is stale, add the new one, relaunch.

## First run

1. Open `Leo Snip.app`. A viewfinder icon appears in the menu bar. The first launch of a build brings both engines
   up once ("Warming up…"; the very first time about 25-30 s while Vision compiles its model, and if the helper
   venv is missing it is created first, "Setting up environment…"), then lets them go again. Later launches load
   nothing: the status line reads "Ready — engines start with a capture".
2. Press ⌃⇧⌘2. The first time macOS asks for Screen Recording: allow it in System Settings and relaunch the app.
3. Press ⌃⇧⌘2 again, drag a region (Escape cancels). The HUD near the cursor says "Copied: N characters" and
   the text is on the clipboard.
4. To move to ⇧⌘2: free that shortcut in OhMyShot, then "Settings…" in the menu and press ⇧⌘2 in the shortcut
   field. ⇧⌘3, ⇧⌘4 and ⇧⌘5 are refused: they belong to the system.

Menu: "Recognize Region", "Copy Last Result", status line, "Join Lines" (join wrapped
lines with spaces, off by default), "Settings…", "Launch at Login", "Quit".

Defaults (domain `local.leovvay.leosnip`): `hotkeyKeyCode` (virtual key code, default 19 = "2"),
`hotkeyModifiers` (Carbon mask: ⌘ 256, ⇧ 512, ⌥ 2048, ⌃ 4096; default 4864), `joinLines` (bool),
`hideMenuBarIcon` (bool), `skipScreenRecordingCheck` (bool; skips the permission pre-check and goes straight to
`screencapture`), `engineIdleSeconds` (how long the engines stay loaded after the last capture; default 30,
0 = let them go at once).

## How it works

```
agent (resident)   hotkey (Carbon RegisterEventHotKey)
                     -> starts the worker, which loads both engines while the region is being picked
                     -> /usr/sbin/screencapture -i -x <tmp>.png     native Retina pixels, deleted after recognition
worker (on demand)   -> "begin" to the helper: RapidOCRLite starts  Python process, child of the worker
                        Apple Vision runs in the worker, concurrently
                                                                    RecognizeTextRequest, .accurate, ru-RU + en-US
                     -> "merge" to the helper with the Vision record
                                                                    hybrid_B.merge(rapid_record, vision_record)
                     -> general pasteboard + HUD
                     30 s without a capture: the worker and the helper exit
```

### Background footprint

The app is two kinds of process, and only one of them is resident. Memory below is `phys_footprint`
(`footprint -p <pid>`), measured on an Apple Silicon Mac.

- **Agent** (`LeoSnip`): the global shortcut, the menu-bar item, the `screencapture` call. It never loads an
  engine and never creates a window. With the icon hidden it does not start AppKit at all (a Carbon event loop in
  `App/HeadlessLoop.swift`): about 4 MB, 2-3 threads, no timers, no wake-ups. With the icon shown it is an AppKit
  accessory app with one status item: about 9 MB. Switching the icon in Settings starts the agent over in the
  other mode (the Settings window closes and comes back).
- **Workers** (`LeoSnip --worker`), started by the agent and gone when they are not needed:
  - the engine worker has Vision, the Python helper and the HUD (and copies to the pasteboard for an agent that
    runs without AppKit). It starts when the shortcut
    is pressed, so the engines load (0.3-0.8 s) while the region is being picked, stays for `engineIdleSeconds`
    after the last use, then the agent closes its stdin and it exits together with the helper. While it lives it
    is what the whole app used to be: 100-400 MB with the helper;
  - the Settings worker has the Settings window and nothing else (about 20 MB), and leaves with the window.

Before this split the app idled at about 170 MB (18 MB app + 150 MB Python helper, up to 390 MB after large
captures) for as long as it ran.

What keeps the agent small:

- Nothing is brought up before it is certain to be used: the engines start only after the Screen Recording check
  has passed, and a region picker left open for two minutes gives them back.
- `Resources/Info.plist` sets two unofficial switches for the agent through `LSEnvironment`:
  `MallocSpaceEfficient=1` (the allocator returns freed memory instead of keeping it) and
  `LIBDISPATCH_CONTINUATION_ALLOCATOR=0`. Together they are worth about 2.5 MB; without them (or when the binary
  is started from a shell instead of LaunchServices) the agent is about 6.5 MB and behaves the same. Child
  processes do not inherit them.
- The last recognized text is kept only while there is a menu to offer "Copy Last Result".

The agent and its workers talk in JSON Lines over the worker's stdin/stdout (`Worker/WorkerProtocol.swift`). A
worker exits when its stdin closes, so it cannot outlive the agent; a worker that dies during a capture is replaced
once and the capture is repeated. A worker is always the same build as the agent: when a new build has been
installed over the running app, the next use starts the app over instead (`ditto` over a running Leo Snip is
fine). If no worker can be started at all, a system notice says so.

Known limits: with the icon hidden there is no Quit item (quit from Activity Monitor, or
`osascript -e 'quit app id "local.leovvay.leosnip"'`); a helper that cannot start is tried again by every new
engine worker, so each burst of captures then waits for it before falling back to Vision-only text.

- `Resources/helper/hybrid_B.py` is a byte-for-byte copy of the benchmark's frozen merge. The helper hashes it at
  start (sha256 `5738bef6…3eb2`) and refuses to run if it differs; `scripts/build.sh` checks the same.
- If the helper dies it is restarted once and the capture is repeated on the new process. If RapidOCRLite is
  unavailable (no venv, helper refuses to start, second death), the capture returns Vision-only text and the HUD
  says so. There is no `.fast` Vision fallback: it cannot read Cyrillic.
- A capture that is ready before the engines are waits for them (the HUD says "Warming up models, please wait…").
- The helper venv, and the standard library of the Python it points at, are compiled to bytecode when the venv is
  created (an older venv is compiled in place on the next launch, without uv): the helper now starts for every
  burst of captures, and without `.pyc` files each start compiled the same modules again (0.1-0.4 s).
- Logging: `log stream --level info --predicate 'subsystem == "local.leovvay.leosnip"'`. Per capture:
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
BIN="build/Leo Snip.app/Contents/MacOS/LeoSnip"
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
Sources/LeoSnip/
  App/          entry point, Agent (the resident process), its two event loops (AppDelegate with AppKit,
                HeadlessLoop without), AppController (wires the features), single-instance lock
  Worker/       the on-demand process: WorkerHost (worker side), WorkerClient (agent side, start/idle/exit),
                the wire protocol, and the agent's stand-ins for recognition, HUD, Settings and pasteboard
  Capture/      RegionCapturing (interface), screencapture implementation, Screen Recording permission
  Hotkey/       HotkeyRegistering (interface), Carbon implementation, HotkeyCombo
  Recognition/  TextRecognitionService (interface), hybrid implementation, Vision recognizer + record
  Helper/       OCRHelping (interface), Python process, supervisor (restart), venv installer
  UI/           status menu (agent), HUD and settings window (worker), login item
  Output/       pasteboard, line joining
  CLI/          file mode
  Support/      identity, logging, preferences
Resources/      Info.plist, warm-up sample image, helper/ (ocr_helper.py, hybrid_B.py, requirements.txt)
                Icon/ (AppIcon.icns goes into the bundle; AppIcon.svg and AppIcon-1024.png are its sources)
scripts/        build.sh, setup-venv.sh
```

Files outside the repo: `~/Library/Application Support/leo-snip/` (venv, `helper.log`, `agent.lock`),
`$TMPDIR/leo-snip-captures/` (a region screenshot between capture and recognition; emptied at launch and on quit) and
`~/Library/Caches/local.leovvay.leosnip/` (Vision's compiled model, created by the system).
