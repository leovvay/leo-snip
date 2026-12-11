<p align="center"><img src="icon.png" width="128" alt="Leo Snip icon"></p>

<h1 align="center">Leo Snip</h1>

<p align="center">
  <b>Press a shortcut, drag a region, paste the text.</b><br>
  Offline screen OCR for macOS. Two engines read every capture at the same time,<br>
  and only a few megabytes stay in memory between bursts of captures.
</p>

| | Measured | Conditions |
| --- | --- | --- |
| **Fast** | **119 ms** to recognize a screenshot | median of 48 runs on mostly whole Retina screens, p90 145 ms, engines loaded |
| **Accurate** | **1.81 %** character error rate, against 3.17 % for Apple Vision alone | mean over 119 held-out synthetic screenshots, whitespace ignored: 43 % lower |
| **Light** | **4-5 MB, 0 % CPU, 0 wake-ups** while idle | menu-bar icon hidden; about 9 MB with the icon shown (the default). The app is 1.9 MB |

<sub>These figures predate adaptive contrast, bidirectional merging and optional local model training. Speed and memory were measured on a MacBook Pro,
Apple M5 Max, macOS 27.2.1, release build. Accuracy came from an unpublished synthetic corpus where Apple Vision alone
did better on 37 of 119 images. See the <a href="docs/benchmarks.md#adaptive-contrast-and-bidirectional-merging">new
before-and-after measurements</a>.</sub>

**[Install](#install)** · [First run](#first-run-and-permissions) · [Daily use](#daily-use) ·
[How it works](#how-it-works) · [Measurements](docs/benchmarks.md) · [Reference](docs/reference.md) ·
[Known limits](#known-limits)

Leo Snip is a menu-bar utility for Apple Silicon Macs (macOS 26 or later), built from source. It works offline: the
only network access is creating the Python environment for one of the engines, the screenshot is deleted right after
recognition, and the recognized text is never logged. Its merge rules were built for screens that mix Russian and
English and know the Ukrainian letters too; Apple Vision runs with ru-RU + en-US.

### Fast

Both engines start with the same pixels at the same time. In the original benchmark, Apple Vision took
118 ms (median), RapidOCRLite 68 ms, and merging the two readings 0.6 ms. Per image that is a median of 119 ms, p90
145 ms and a worst case of 160 ms over 48 runs, on images that are mostly whole Retina screens of 5.1-5.9 megapixels,
larger than a typical region capture. One real capture through the shortcut (892 characters) took 137.4 ms.

The engines are not kept in memory for this. They start when you press the shortcut and load while you drag the
region: 260-325 ms from nothing to both engines ready in file mode, plus the launch of a worker process in the app.
These figures are recognition and engine start; the whole path from releasing the mouse to text on the clipboard was
not timed separately. [Speed details](docs/benchmarks.md#speed)

### Accurate

RapidOCRLite and Apple Vision each read the capture. For faint text, RapidOCRLite can read a higher-contrast copy
once more. The helper combines their detections and passes them to the frozen rules in `hybrid_B.py`.
Where the engines disagree the merge repairs Cyrillic/Latin look-alike letters,
digit/letter twins such as 0/O, dash variants, braces and the spacing around punctuation.

An optional [screen-text profile](training/README.md) fine-tunes RapidOCRLite’s line detector and recognizer for
English, Russian, Ukrainian, code and keyboard legends. Its output vocabulary adds ⌘ ⇧ ⌃ ⌥ ⇥ ↩ ⌫ ⎋. Across 486
synthetic captures, including development images and unusually many keyboard menus, mean character error in the
final text went from 2.37% to 1.16%. Some images got worse. See the [breakdown and limitations](docs/benchmarks.md#local-screen-text-profile).

On 119 held-out synthetic screenshots the original merge had a mean character error rate of 1.81 % (whitespace ignored),
against 2.32 % for RapidOCRLite alone and 3.17 % for Apple Vision alone. It copied 94.9 % of the links, e-mail
addresses, hashes and file paths exactly, against 91.7 % and 90.2 %. It is not better everywhere: Apple Vision alone
was the better reader on 37 of the 119 screenshots, and the medians are closer (1.146 % against 1.481 %). The
benchmark is internal, AI agents generated its ground truth, and the corpus is not published.
[Method and limits](docs/benchmarks.md#accuracy)

### Light

Leo Snip is two kinds of process, and only one of them stays. The resident agent holds the global shortcut and the
menu-bar item. With the icon hidden it never starts AppKit: 4.0 MB after launch and 5.2 MB after a session of
captures, 2-3 threads, 0.0 % CPU and 0 wake-ups over a 5 s sample, no timers. With the icon shown, the default, it is
about 9 MB.

Everything heavy lives in worker processes that start with a capture and exit 30 s (default) after the last one: an
engine worker of about 26 MB and a Python helper of about 118 MB in the original measurement. The Swift executable
has zero SwiftPM dependencies. The stock bundle is about 1.9 MiB. A locally trained bundle includes about 17 MiB
of model files. The Python environment is created separately. For scale,
the earlier single-process design of this same app kept about 167 MB resident for as long as it ran.
[Footprint details](docs/benchmarks.md#background-footprint)

## Install

Leo Snip is built from source. You need:

- macOS 26 or later on Apple Silicon (the build is arm64 only). macOS 26 and Swift 6.2 are the declared minimums; the
  timings and footprints in this README come from a build run on macOS 27.2.1.
- Xcode command line tools with Swift 6.2 or later: `xcode-select --install`, then check `swift --version`. An older
  toolchain refuses `Package.swift` (swift-tools-version 6.2, macOS 26).
- [uv](https://docs.astral.sh/uv/) at `~/.local/bin/uv`. The standalone installer puts it there by default (unless
  `UV_INSTALL_DIR`, `XDG_BIN_HOME` or `XDG_DATA_HOME` is set): `curl -LsSf https://astral.sh/uv/install.sh | sh`.

```sh
git clone https://github.com/leovvay/leo-snip.git
cd leo-snip
scripts/make-signing-identity.sh  # optional, once: later rebuilds keep their Screen Recording grant (see below)
scripts/build.sh                  # builds build/Leo Snip.app (release, arm64)
scripts/setup-venv.sh             # optional: create the Python environment now and see any error here
mkdir -p ~/Applications
ditto "build/Leo Snip.app" ~/Applications/"Leo Snip.app"
open ~/Applications/"Leo Snip.app"
```

**Optional local training.** After setting up the Python environment, run `training/fit.sh` and rebuild with
`scripts/build.sh`. The build automatically includes an exported `build/ocr-model/` when present. To use the
wheel’s original weights again, run `LEO_SNIP_MODEL_DIR=stock scripts/build.sh`. Training dependencies stay in a
separate environment. Read the [training guide](training/README.md) and [model terms](#third-party-components)
before creating or sharing a trained build.

**What is downloaded.** The RapidOCRLite engine runs in a Python environment at
`~/Library/Application Support/leo-snip/venv`. Creating it is the only network access Leo Snip needs: uv downloads a
managed Python 3.12 build (from GitHub) if none is installed, then the hash-pinned wheels in
`Resources/helper/requirements.txt` from PyPI: `rapidocrlite` 5.0.0a17, which carries the OCR model weights, `numpy`,
`pillow`, `pyyaml`, `requests`, `tqdm`, `certifi`, `charset-normalizer`, `idna` and `urllib3`. The app does this on
first launch if `scripts/setup-venv.sh` has not; once the environment exists the app does not need uv at all, until a
later build ships a changed `requirements.txt`. `rapidocrlite` 5.0.0a17 is an alpha release of a separate PyPI project
(its import name is `rapidocr`); if that release is withdrawn, setup fails for new installs.

**uv somewhere else, or behind a proxy?** The in-app setup looks only at `~/.local/bin/uv`. It runs with a minimal
environment (`HOME`, `PATH=/usr/bin:/bin`, `TMPDIR`, `LANG`) and does not read `UV`, so a uv from Homebrew, pip or
cargo is not found, and proxy, package-index and certificate variables from your shell do not reach it either. Either
link uv there, or build the environment from a shell before the first launch (the script honours `UV` and keeps your
shell's environment, so use this form behind a proxy or a private index):

```sh
mkdir -p ~/.local/bin && ln -sf "$(command -v uv)" ~/.local/bin/uv
# or
UV="$(command -v uv)" scripts/setup-venv.sh
```

`scripts/setup-venv.sh --venv DIR` deletes `DIR` before it rebuilds it. Point it only at a venv directory.

## First run and permissions

1. Open Leo Snip. A viewfinder icon appears in the menu bar. Open its menu: during the first launch of a build the
   status line shows "Setting up environment: …" and "Warming up…"; wait for "Ready". Once the engines have exited it
   reads "Ready — engines start with a capture", which is also what later launches show right away. If it says
   "Helper error — Vision only", see below.
2. Press <kbd>⌃⇧⌘2</kbd>. The first time, macOS asks for Screen Recording: allow Leo Snip in System Settings >
   Privacy & Security > Screen & System Audio Recording, then quit and reopen Leo Snip.
3. Press <kbd>⌃⇧⌘2</kbd> again and drag a region (Escape cancels). The HUD near the cursor says "Copied: N characters"
   and the text is on the clipboard.

**The one-time warm-up.** The first launch of a build warms both engines once, so that the first capture does not pay
for it. Apple Vision starts warming up at once, while the Python environment is created if it is missing ("Setting up
environment: …"); then the Python helper starts and warms up ("Warming up…"). On an earlier build the very first
warm-up took about 25-30 s while Apple Vision compiled its model; that figure was not re-measured on this build. The
same warm-up runs again after a macOS update, or after a warm-up that failed.

**Permissions.** Screen Recording is the only one. The shortcut is a Carbon hotkey (`RegisterEventHotKey`), so Leo
Snip needs neither Accessibility nor Input Monitoring. "Launch at Login" goes through `SMAppService` and may need
approval in the Login Items pane of System Settings > General.

**After every rebuild.** By default the app is signed ad hoc (`codesign -s -`, no keychain identity), so each build
has a new code hash and macOS asks for Screen Recording again. Remove the stale "Leo Snip" entry under Privacy &
Security > Screen & System Audio Recording, or run `tccutil reset ScreenCapture local.leovvay.leosnip`, then grant it
again and reopen the app.

**Keeping the grant across rebuilds.** Run `scripts/make-signing-identity.sh` once. It creates a self-signed
code-signing certificate ("Leo Snip Local Signing") in a keychain of its own and puts that keychain's password into
your login keychain; `scripts/build.sh` then signs with it, without a dialog. macOS identifies such a build by the
bundle id and the certificate instead of the code hash, so Screen Recording is granted once more, to the first build
signed this way, and later builds keep it. The price: anything that runs as you can sign with that certificate, and a
program signed with it under Leo Snip's bundle id gets Leo Snip's Screen Recording grant. The certificate is trusted
by nothing and does not get the app past Gatekeeper on another Mac. `LEO_SNIP_SIGN_IDENTITY=- scripts/build.sh` makes
an ad-hoc build anyway; the script's last lines say how to remove the identity.

**Status line "Helper error — Vision only".** RapidOCRLite could not start; captures still work, with Apple Vision's
text alone. The menu gives no reason; the log does. The usual cause is the environment step: uv not at
`~/.local/bin/uv`, or no network on first launch. Run `scripts/setup-venv.sh` from a shell to see the error. The app
tries again with the next burst of captures; to see why it fails, watch its log while you press the shortcut:

```sh
log stream --level info --predicate 'subsystem == "local.leovvay.leosnip"'
```

**The shortcut does nothing?** The "Recognize Region" menu item shows the active shortcut (F-keys and Space never show
there). If it shows none, another app holds the combination and registration failed without an alert. The menu item
still works; pick another shortcut in "Settings…".

## Daily use

Press the shortcut, drag, paste. The first capture of a burst starts the engines while you drag; if the drag ends
before they are up, the HUD says "Warming up models, please wait…" and the capture waits for them. Captures within
`engineIdleSeconds` (default 30 s) of the last one find the engines loaded and pay for recognition only.

| Menu item | What it does |
| --- | --- |
| Recognize Region | Same as the shortcut; shows the shortcut in force |
| Copy Last Result | Copies the last recognized text again |
| (status line) | "Ready — engines start with a capture", "Setting up environment: *step*…", "Warming up…", "Ready", "Helper error — Vision only" |
| Join Lines | Joins wrapped lines with single spaces before copying (off by default) |
| Settings… | Shortcut recorder, a "Default" button (back to ⌃⇧⌘2), "Hide menu bar icon" |
| Launch at Login | Registers this copy of the app as a login item |
| Quit | Quits the agent and its workers |

**Changing the shortcut.** In "Settings…", click the "Keyboard shortcut:" field and press the new combination. It
must include ⌘, ⌃ or ⌥ (⇧ alone is refused). Any combination containing ⇧⌘3, ⇧⌘4 or ⇧⌘5, with or without ⌃ or ⌥, is
refused because those are the system screenshot shortcuts. Allowed keys: letters, digits, `- = [ ] ; ' , . / \` and
the backtick, F1-F12, Space, Return, Tab and the arrow keys. If another app holds the combination, Settings says "The
system refused to register this shortcut."

**Hiding the icon.** "Hide menu bar icon" restarts the agent without AppKit, the 4.0-5.2 MB mode; the shortcut keeps
working. To get Settings back, open Leo Snip again from Finder or Spotlight and uncheck the box. With the icon hidden
there is no menu, so:

- Join Lines: `defaults write local.leovvay.leosnip joinLines -bool true`
- Launch at Login: `"$HOME/Applications/Leo Snip.app/Contents/MacOS/LeoSnip" --login-item on` (also `off` and
  `status`). Use the installed copy, not the one in `build/`, which `scripts/build.sh` deletes and recreates on every
  rebuild (see [File mode](docs/reference.md#file-mode)).
- Quit: `osascript -e 'quit app id "local.leovvay.leosnip"'` (macOS may ask whether Terminal may control Leo Snip the
  first time), or end the `LeoSnip` process in Activity Monitor
- Copy Last Result does not exist: the last text is kept only while there is a menu to offer it.

What each HUD message means: [HUD messages](docs/reference.md#hud-messages).

**Languages.** Apple Vision runs with ru-RU and en-US only, language detection off and language correction on; this
is fixed in code (`Recognition/VisionRecognizer.swift`), not a setting. The merge rules contain cases for
Cyrillic/Latin look-alike letters, Ukrainian ones included; the benchmark had only a few Ukrainian screens. No
per-language score exists. Other languages and scripts, accented Latin included, were not measured and may come out
worse: Vision is not set up for them, and the merge treats characters outside ASCII, Cyrillic and common typography as
likely misreads when it chooses between the two engines.

## How it works

```
agent (resident)    shortcut (Carbon RegisterEventHotKey)
                    -> Screen Recording pre-check
                    -> starts the engine worker; both engines load while the region is being picked
                    -> /usr/sbin/screencapture -i -x <capture dir, 0700>/<uuid>.png      native Retina pixels
engine worker       -> "begin" to the Python helper: RapidOCRLite reads the PNG     helper = child of the worker
(on demand)            Apple Vision reads the same PNG in the worker, concurrently
                                                    RecognizeTextRequest, .accurate, ru-RU + en-US
                       optional contrast retry in the helper, using the same RapidOCRLite instance
                    -> "merge" to the helper with the Vision record, select reading and fill layout gaps
                                                    hybrid_B.merge(rapid_record, vision_record)
                    -> HUD (worker); clipboard (agent, or the worker when the icon is hidden)
agent               -> deletes the PNG
                    engineIdleSeconds (default 30 s) after the last capture: the worker and the helper exit
```

**The engines.** RapidOCRLite runs Indra OCR in a Python helper. The stock build uses the weights in the wheel.
A build with a local profile loads its verified model directory from the signed bundle. Both use the native
RapidOCRLite runtime and work offline after setup. Apple Vision runs in the Swift worker at the `.accurate` level. There is no
`.fast` fallback.

**Small captures.** Given a small image (one line of a UI, a button), RapidOCRLite's detector returns one line as
overlapping pieces; it appears to enlarge the image until the letters are too big for it. So before RapidOCRLite
reads an image, the helper pads any side shorter than 736 px up to 736 px by repeating the edge pixels, then maps the
boxes back. An image of 736 px or more on both sides is passed on as it is, and Apple Vision always reads the capture
itself. [What this was checked on](docs/benchmarks.md#small-captures).

**Faint text.** The helper looks for low-contrast strokes on flat backgrounds. It can stretch the contrast in
memory and run RapidOCRLite a second time while Vision reads the original. It compares both readings with Vision
and keeps the original if the retry loses a reliable text region. There is no additional model or download.
The [measurements and limits](docs/benchmarks.md#adaptive-contrast-and-bidirectional-merging) cover light and dark
backgrounds, including very faint labels.

**Letter-spaced text.** RapidOCRLite spells out a title set with wide letter spacing one letter at a time ("C O M I N
G S O O N"), with letters lost or doubled, and the merge keeps RapidOCRLite's spacing. So before the merge, a unit
that RapidOCRLite reads mostly as single characters while Apple Vision reads the same place as words gets Vision's
text. Rows of real single characters (key caps, column letters, page numbers) stay as they are, because Vision reads
those one by one too. [What this was checked on](docs/benchmarks.md#letter-spaced-text).

**The merge ("hybrid-B", `Resources/helper/hybrid_B.py`).** RapidOCRLite supplies the initial rows and reading order.
The helper keeps Rapid-only text and inserts credible Vision-only lines and cells into empty positions.
It skips isolated symbols and overlapping detections. For each text unit both engines read, the merge picks
the reading it trusts more, from RapidOCRLite's
confidence and from which reading looks like screen text, then repairs single words and characters where the engines
disagree: Cyrillic/Latin look-alikes, digit/letter twins such as 0/O, dash variants, braces, spacing around
punctuation. A final pass fixes words that still mix scripts. Every rule is documented at the top of the file.

**The merge file is frozen.** `hybrid_B.py` is byte for byte the file the benchmark froze. `scripts/build.sh` refuses
to build and the helper refuses to start ("sha256 mismatch") if its sha256 is not `5738bef6…3eb2`. This is
deliberate. To change the merge, edit the file, then update `MERGE_SHA256` in both `scripts/build.sh` and
`Resources/helper/ocr_helper.py`. Its docstring and command-line defaults, and some comments in the helper and in
`Recognition/`, refer to a private benchmark workspace that is not part of this repository.

**Agent and workers.** They talk JSON Lines over the worker's stdin/stdout (`Worker/WorkerProtocol.swift`). A worker
exits when its stdin closes, so it cannot outlive the agent. A worker that dies during a capture is replaced once and
the capture is repeated. A worker is always the same build as the agent: when a new build has been installed over the
running app, the next use starts the app over, so `ditto` over a running Leo Snip is fine. If no worker can start at
all, a system notice says so.

**Failure handling.** If the helper dies it is restarted once and the capture is repeated on the new process. If
RapidOCRLite stays unavailable (no environment, the helper refuses to start, a second death), the capture returns
Apple Vision's text and the HUD says so.

**Start-up cost.** The environment and the standard library of its Python are compiled to bytecode once, when the
environment is created (an older environment is compiled in place on the next launch, without uv). The helper runs
with `python -I -B` and starts for every burst of captures, so it never compiles anything itself.

## Known limits

- macOS 26 or later on Apple Silicon only; arm64 build; source only, no notarized binary release.
- Ad-hoc signed by default: every rebuild asks for Screen Recording again, unless you create the local signing
  identity ([First run and permissions](#first-run-and-permissions)).
- Apple Vision's languages are fixed at ru-RU + en-US. Other languages and scripts were not measured.
- Accuracy was measured on synthetic screenshots only. Error rates are higher on terminals (3.82 %), code editors
  (2.93 %), monospace text (3.22 %) and dark themes (2.61 %); Apple Vision alone did better than the merge on 37 of
  119 screenshots, on Slack-style team-chat threads and on macOS app UI.
- Small captures are outside the benchmark and were checked separately
  ([Small captures](docs/benchmarks.md#small-captures)). In a small capture, text at font sizes under about 11 px is
  still misread often, and very large letters (font sizes around 100 px) can gain stray characters.
- Letter-spaced text is only as good as Apple Vision's reading of it: where Vision misreads it or spells it out too,
  RapidOCRLite's letter-by-letter reading stays ([Letter-spaced text](docs/benchmarks.md#letter-spaced-text)).
- Two engines cost memory during a burst: about 26 MB for the engine worker plus about 118 MB for the Python helper,
  on top of the agent, until `engineIdleSeconds` after the last capture. Set it lower to give that back sooner; the
  next burst then pays the engine start again (260-325 ms in file mode, plus launching the worker process).
- The in-app environment setup finds uv only at `~/.local/bin/uv`, passes on no proxy, index or certificate settings,
  and needs network access the first time. Its failure shows as "Helper error — Vision only" in the menu (no reason
  given), as "RapidOCRLite unavailable — Vision only" in the HUD after each capture, and in full in the log.
- `rapidocrlite` 5.0.0a17 is an alpha release; if it is withdrawn from PyPI, a fresh setup fails.
- A helper that cannot start is tried again by every new engine worker, so each burst of captures waits for that
  attempt before falling back to Vision-only text.
- If the shortcut is already taken by another app, registration fails without an alert; the only sign is the missing
  shortcut next to "Recognize Region".
- With the icon hidden there is no menu: no Quit item, and Join Lines, Launch at Login and Copy Last Result have no UI
  (see [Daily use](#daily-use)).
- The two `LSEnvironment` allocator switches are unofficial.
- The bundle id `local.leovvay.leosnip` is also the defaults domain, the log subsystem and the key of Apple Vision's
  model cache. A fork that changes it loses the Screen Recording grant and the compiled-model cache once.
- `hybrid_B.py` is hash-locked; see [How it works](#how-it-works) before editing it.

## Third-party components

The source tree and stock bundle exclude model weights and Python packages. An optional trained build includes
a local copy of the models with the original license and a notice identifying the changes. The model export,
training environments and checkpoints live under the ignored `build/` directory.

- **Apple Vision** and the other Apple frameworks Leo Snip uses (listed under
  [Background footprint](docs/benchmarks.md#background-footprint)) are part of macOS; `/usr/sbin/screencapture` is a system tool.
- **RapidOCRLite** (`rapidocrlite` on PyPI) provides the OCR engine code, under Apache-2.0.
- **Indra OCR model weights** by [Datalab](https://www.datalab.to)
  ([source](https://huggingface.co/datalab-to/indra-ocr)). These are the "lite" models RapidOCRLite runs here,
  shipped inside the `rapidocrlite` wheel. They are **not** under Apache-2.0 like the RapidOCR code: they are licensed
  under the AI Pubs Open RAIL-M License (Modified), which binds whoever installs and runs them. In short, that licence:
  - forbids use, except personal or research use, if you, your employer or an affiliated entity is above the revenue
    or funding thresholds it sets;
  - forbids any use, personal and research included, if that entity offers a product or service that competes with
    Datalab's;
  - extends its terms, through its Share-a-Like clause, to the model's output (here, the recognized text) and
    derivatives of it;
  - requires attribution.

  Read the [pinned model license](https://github.com/RapidAI/RapidOCRLite/blob/v5.0.0a17/python/src/rapidocr/models/lite/LICENSE)
  and `NOTICE` before using Leo Snip at work or distributing it. A trained build also carries these files under
  `Contents/Resources/helper/screen-model/`.
- **Other Python packages** (`numpy`, `pillow`, `pyyaml`, `requests`, `tqdm`, `certifi`, `charset-normalizer`, `idna`
  and `urllib3`) are installed by uv under their own licences and are not redistributed here.

## License

[MIT](LICENSE) for the code in this repository. The OCR model weights that RapidOCRLite installs on your Mac are not
part of this repository and come under their own, more restrictive licence: see
[Third-party components](#third-party-components).
