# Leo Snip: measurements

How the numbers in the [README](../README.md) were measured, and what they do not cover:
[speed](#speed) · [background footprint](#background-footprint) · [accuracy](#accuracy).

## Speed

All timings except the first-launch warm-up: MacBook Pro (Mac17,6), Apple M5 Max, 64 GB RAM, macOS 27.2.1, release
arm64 build, the same binary as installed. Three different costs, kept apart:

| What | When you pay it | Measured |
| --- | --- | --- |
| Recognition, engines loaded | every capture | median 119 ms, p90 145 ms, min 92 ms, max 160 ms (16 images × 3 passes, mostly whole screens) |
| Engine start, nothing to both engines ready | first capture of a burst, while you drag | 260-325 ms (7 runs, file mode `--warmup`: no worker process launch) |
| First launch of a new build | once per build or macOS update | about 25-30 s on an earlier build; not re-measured on this one |

- **Recognition** was measured in file mode with one resident helper: 48 runs (16 images × 3 passes), every one
  merged from both engines. The 16 images: 13 full-screen Retina screenshots of 2924×1730 or 3346×1750 pixels
  (5.1-5.9 megapixels), 2 phone screenshots of 1206×2622 and the bundled 1200×420 sample, with 51 to 729 recognized
  characters each (median about 290). These are whole screens, not region captures. Inside the 119 ms the engines run
  concurrently: Apple Vision median 118 ms (max 158 ms), RapidOCRLite median 68 ms (max 130 ms), merge median 0.6 ms
  (max 1.7 ms).
- **One real capture** through the shortcut in the installed app: recognition took 137.4 ms for 892 characters
  (Apple Vision 135.9 ms, RapidOCRLite 48.6 ms, merge 1.3 ms). The drag itself took 1.7 s, and the engines loaded
  during it.
- **Engine start**, 7 runs: 325, 260, 266, 268, 260, 265 and 278 ms. In a typical run the Python helper is ready after
  about 260 ms (import about 150 ms, model warm-up about 80 ms) while Apple Vision warms up in about 160 ms, side by
  side. This is file mode with `--warmup`, where the command-line process runs Vision and starts the Python helper
  itself; in the app the agent first launches the engine worker process, which these figures do not include. After
  `engineIdleSeconds` (default 30 s) without a capture the engines exit, and the next burst pays this again.
- The figures above cover recognition and engine start. The time from releasing the mouse to text on the clipboard
  (writing the screenshot, the pasteboard, the HUD) was not measured separately.

Reproduce on your machine with [file mode](reference.md#file-mode), from the repo root: `--warmup --json` for the engine start,
`--files-from paths.txt --json --passes 3` for recognition (`paths.txt`: your own images, one path per line).

## Background footprint

Leo Snip is one resident process, the agent, plus on-demand processes: the engine worker with its Python helper, and
the Settings worker. Memory is `phys_footprint` (`footprint -p <pid>`), not resident size, on the machine above,
release build, launched normally through LaunchServices.

| Process | Lives | Footprint |
| --- | --- | --- |
| Agent, icon hidden | always | 4.0 MB after launch, 5.2 MB after a session of captures; 2-3 threads; 0.0 % CPU and 0 wake-ups over a 5 s `top` sample; no timers |
| Agent, icon shown (the default) | always | about 9 MB |
| Engine worker | from the shortcut press until `engineIdleSeconds` (default 30 s) after its last use; also started by the one-time warm-up and by any HUD message (Copy Last Result shows one without loading an engine) | about 26 MB with the engines loaded |
| Python helper | with the engine worker, while the engines are loaded | about 118 MB |
| Settings worker | while the Settings window is open | about 20 MB |

- **Agent** (`LeoSnip`): the global shortcut, the menu-bar item, the `screencapture` call and, with the icon shown, the
  clipboard copy; it deletes each screenshot after recognition. It never loads an engine and never creates a window.
  With the icon hidden it does not start AppKit at all: a Carbon event loop (`App/HeadlessLoop.swift`) handles the
  shortcut and the "reopen" and "quit" Apple events. With the icon shown it is an AppKit accessory app with one status
  item. Switching the icon in Settings starts the agent over in the other mode (the Settings window closes and comes
  back).
- **Engine worker** (`LeoSnip --worker`): Apple Vision, the Python helper (its child) and the HUD; it also writes the
  clipboard for an agent that runs without AppKit.
- **Settings worker**: the Settings window and nothing else, so an open window never keeps an engine loaded.
- **No growth over 20 cycles.** In 20 capture cycles in a row the agent's file descriptors, threads, Mach ports and
  footprint did not grow; this covers the agent only. The rise from 4.0 MB to 5.2 MB in the table is from launch to
  the end of a session of captures.
- **For scale:** the earlier single-process design of this app kept 18 MB of app plus a 149 MB Python helper, about
  167 MB with 15 threads, resident for as long as it ran, and up to about 390 MB after large captures.
- **Size:** a 1.14 MB executable (1,137,872 bytes) in a 1.9 MB app bundle; the Python environment is created
  separately on first launch. 3,557 lines of Swift with zero SwiftPM dependencies (Apple frameworks only: Foundation,
  AppKit, Carbon, Vision, ServiceManagement, CoreGraphics, ImageIO, CryptoKit, os) and 1,028 lines of Python in two
  files.

What keeps the agent small:

- The engines start only when you press the shortcut and the Screen Recording check has passed, so that they load
  while you drag. If you cancel with Escape they have still started, and exit after `engineIdleSeconds` as usual. A
  region picker left open for two minutes gives them back (they start again when the region arrives); the worker then
  exits after `engineIdleSeconds` as usual.
- `Resources/Info.plist` sets two unofficial allocator switches for the agent through `LSEnvironment`:
  `MallocSpaceEfficient=1` (freed memory goes back to the system) and `LIBDISPATCH_CONTINUATION_ALLOCATOR=0`. They are
  worth about 2.5 MB: started from a shell instead of through LaunchServices, the hidden-icon agent is about 6.5 MB.
  Child processes do not inherit them.
- The last recognized text is kept only while there is a menu to offer "Copy Last Result".
- The Python environment is compiled to bytecode when it is created, so a helper started for a new burst does not
  compile its modules again.

## Accuracy

The numbers come from an internal benchmark whose screenshots, ground truth and scoring tools are not published, so
they cannot be reproduced from this repository. Speed can be (see [Speed](#speed)); accuracy cannot.

Headline set: 119 synthetic screenshots held out from the design of the merge, made by the same generation pipeline as
the screenshots it was tuned on (see Tuning below). Mean and median of the per-image character error rate (CER, lower
is better):

| Engine | Mean CER | Median CER | Images above 5 % CER | Identifiers copied exactly |
| --- | --- | --- | --- | --- |
| **Leo Snip merge (hybrid-B)** | **1.809 %** | **1.146 %** | **6** of 119 | **387 / 408 (94.9 %)** |
| RapidOCRLite alone | 2.324 % | 1.594 % | 9 of 119 | 374 / 408 (91.7 %) |
| Apple Vision alone | 3.172 % | 1.481 % | 20 of 119 | 368 / 408 (90.2 %) |

On these 119 held-out synthetic screenshots the merge's mean CER is 22 % lower than RapidOCRLite alone (1.81 % vs
2.32 %). Image by image, comparing the flat character-edit count on each image:

- against RapidOCRLite alone: better on 91, worse on 8, tied on 20; mean difference -0.515 percentage points, 95 %
  percentile-bootstrap interval over images [-0.795, -0.320];
- against Apple Vision alone: better on 77, **worse on 37**, tied on 5, so Vision alone is the better reader on about
  a third of them; mean difference -1.363 points, interval [-2.151, -0.715];
- against the better of the two engines on each image: at least as good on 78 of 119 (strictly better on 61), so worse
  on the remaining images, and worse than both engines on 4.

Where it is weaker:

- Terminals (3.82 % mean CER, 15 images) and code editors (2.93 %, 15 images), and monospace text in general (3.22 %
  against 1.34 % for proportional fonts). Some of the terminal error comes from the metric: rule and bar characters
  (`= - _ | +`) are 30 % of one terminal ground truth and a smaller share of others, and an en dash read for a
  monospace hyphen counts as an error. How much of the 3.82 % this accounts for was not computed.
- Apple Vision alone did better on Slack-style team-chat threads (0.97 % against the merge's 1.41 %, 10 images) and on
  macOS app UI (1.33 % against 2.00 %, 15 images).
- On these synthetic pages, dark themes averaged 2.61 % against 1.29 % for light ones.

What the numbers mean, and what they do not:

- **CER** is the Levenshtein edit distance divided by the ground-truth length, on Unicode code points, with no
  look-alike folding: a Latin "a" where the screen shows a Cyrillic "а" is an error. **Mean** is the average of the
  per-image CERs.
- The CER is **flat**: all whitespace, line breaks included, is collapsed before scoring, so the numbers say nothing
  about preserved line breaks, indentation or reading order. Word-level scores are not reported here.
- **Identifiers copied exactly** counts the URLs, e-mail addresses, UUIDs, SHA hashes and file paths of the ground
  truth (408 tokens, mostly SHA hashes and file paths, few UUIDs) that appear verbatim, case- and script-sensitive, in
  the OCR text; a token with even one wrong character does not count. The tokens come from synthetic pages, and no
  interval is given for these counts.
- **All images are synthetic** HTML pages rendered in headless Chrome by nine generators: chats and team threads,
  terminals, code editors, browser pages and docs, macOS-style app UI, dashboards and tables, identifier-heavy pages.
  The text is mostly Russian and English, with a few Ukrainian screens. Images from one generator share fonts and
  themes, so the effective sample is smaller than 119. No real screenshot was scored; results on real screens may
  differ.
- **The ground truth was generated, not transcribed.** AI agents wrote each page's text once and produced both the
  HTML and the ground-truth text from it. It matches that source text, not necessarily what Chrome rendered: CSS
  transforms, font fallback and similar can differ, and at least one such mismatch was found and fixed during the
  corpus check. There is no human-labelled ground truth. The same agents re-checked against the PNG only the images
  where both engines scored badly (above 8 % flat CER, or line counts off by more than 2), so the two engines inside
  the merge influenced which images were re-checked. A later agent compared the 8 hardest images with their ground
  truth line by line and found no error.
- **Tuning.** AI agents derived the rules and thresholds on 41 other screenshots plus an older, smaller corpus; their
  design brief also carried aggregate baseline scores over both those 41 and the 40 screenshots then used to pick
  hybrid-B among three candidate designs. Another candidate (hybrid-C) is roughly tied with it overall and was slightly
  ahead on identifiers on these 119. The 119 were never given to the designers and were scored only after the merge
  file was frozen. They were generated in a window that overlaps the freeze; nothing shows a designer used them, but
  timestamps alone cannot rule it out.
- **Not independent.** AI agents generated the corpus, ran the engines and scored them in one internal session; an
  agent then recomputed the final numbers from the raw outputs with its own code and found no mismatch. This is not a
  third-party or peer-reviewed benchmark.
- **Same settings, not the same code path.** The benchmark ran both engines through its own tools, with no tuning for
  either baseline: Apple Vision at the `.accurate` level with ru-RU + en-US and language correction on, the settings
  the app uses, and RapidOCRLite 5.0.0a17, an alpha release. The shipped `hybrid_B.py` has the same sha256 as the
  benchmarked file. An earlier build of this app, from before the rename to Leo Snip, reproduced the benchmark's merged
  output exactly on every benchmark image; this build was not re-run on the corpus. Since then the helper pads images
  with a side under 736 px before RapidOCRLite reads them ([Small captures](#small-captures)), which the benchmark's
  tools did not do. Whether any benchmark image was that small was not checked; a benchmark image that small would
  now get a different RapidOCRLite reading.
- **Not measured:** real screenshots, photos, scans, PDFs, handwriting, low-resolution or compressed images, emoji,
  fonts outside the corpus, accuracy per language, languages outside the corpus and layout fidelity. Few of the
  screenshots were 1x (non-Retina).

### Small captures

The benchmark images are whole screenshots. A capture of one line or one button is a different case: RapidOCRLite's
detector returns one line as overlapping pieces ("Devs merge sync" came out as "D evs merge sync"). The same image
enlarged two to four times is broken up the same way and the same image with a margin around it is not, so the
detector appears to enlarge a small image until the letters are too big for it. The helper now pads any side shorter
than 736 px up to 736 px before RapidOCRLite reads the image. This was checked once, on the M5 Max used for the
timings above, with a throwaway script that is not part of this repository; it is not a benchmark.

| | Before | With padding |
| --- | --- | --- |
| 399 generated crops: mean flat CER | 21.3 % | 6.1 % |
| 399 generated crops: read exactly | 159 | 291 |
| 56 lines cut out of one real Retina screenshot: mean flat CER | 10.3 % | 1.9 % |
| 56 lines cut out of one real Retina screenshot: read exactly | 26 | 43 |
| Median time per capture, the 399 crops, file mode | 55.9 ms | 52.1 ms |

- **Generated crops.** Text drawn with Pillow in SF, Helvetica and Menlo on a dark, a white and a grey background, at
  font sizes from 8 to 110 px: 288 single lines, 54 crops of two or five lines, 27 crops that cut through the line
  above and the line below, 27 that cut through a letter at each end, and the screenshot from the bug report at three
  scales. English and Russian. Apple Vision alone scores 12.2 % on the same crops.
- **Real lines.** Each line RapidOCRLite found with confidence 0.95 or more in one full-screen capture was cut out
  with a margin of 0.3 of its height and read again. The reference is RapidOCRLite's own reading of that line in the
  full screenshot, not a human transcription. Two of the 56 got worse by one character, 23 got better.
- **What is left.** After padding, single lines at 8 to 10 px font size still have 6-9 % CER, and at 110 px 10 %
  (stray characters next to very large letters). Crops that cut through a letter at each end read the cut letters as
  garbage either way.
- **Why edge pixels.** Padding with the border colour instead leaves a half-visible line above or below the capture
  readable as garbage (26 % CER on the 27 such crops, against 2.7 % with repeated edge pixels).
- **Why 736.** On the 399 crops, padding to 368 px gave 6.8 % and to 490 px 6.4 %. Padding to 960 px gave 5.9 %: better
  on 110 px letters (1.8 %), worse on 8 and 9 px ones and on the multi-line crops.
- **Captures between 250 and 735 px.** 63 generated pages and 60 blocks cut at random out of the real screenshot,
  short side 250 to 735 px: the padding changes single characters in either direction. Generated pages went from
  1.11 % to 0.78 % mean CER; of the real blocks, 12 kept more of their lines word for word, 10 fewer, 38 the same.
- **Large images are untouched.** Five images of 736 px or more on both sides, one of them a real full-screen
  capture, gave the same RapidOCRLite record and the same merged text before and after.
- **Time.** RapidOCRLite's own share went from a median of 9 ms to 20 ms on these crops; it runs while Apple Vision
  (about 50 ms) reads the same image, so the capture does not take longer.
