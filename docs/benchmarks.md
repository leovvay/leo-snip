# Leo Snip: measurements

How the numbers in the [README](../README.md) were measured, and what they do not cover:
[speed](#speed) · [background footprint](#background-footprint) · [accuracy](#accuracy) ·
[adaptive contrast and bidirectional merging](#adaptive-contrast-and-bidirectional-merging) ·
[local screen-text profile](#local-screen-text-profile).

## Speed

The original speed and footprint measurements predate adaptive contrast and bidirectional merging.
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
  AppKit, Carbon, Vision, ServiceManagement, CoreGraphics, ImageIO, CryptoKit, os) and 1,148 lines of Python in two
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
  now get a different RapidOCRLite reading. The helper also gives letter-spaced text Apple Vision's reading before
  the merge ([Letter-spaced text](#letter-spaced-text)), which the benchmark's tools did not do either; a benchmark
  image with such a line would now get a different merged text. The same limitation applies to
  [adaptive contrast and bidirectional merging](#adaptive-contrast-and-bidirectional-merging).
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

### Letter-spaced text

A title set with wide letter spacing is another case outside the benchmark. RapidOCRLite reads it one letter at a time
and loses or doubles letters: the "HΛLF-LIFE 3" title of a bug report came out as "H X L I F - L FE3". Apple Vision
reads such a line as words, and the merge keeps RapidOCRLite's spacing whichever reading it prefers. The helper now
gives such a unit Vision's text before the merge (`refine_layout()` in `ocr_helper.py`). A unit qualifies when
RapidOCRLite prints four or more one-character tokens that make up at least half of its tokens, most of them letters,
and Vision reads the same place in at most half as many pieces, without being much shorter and without being too
different to be the same text. The units are the ones the merge itself forms. This was checked once, on the M5 Max
used for the timings above, with throwaway scripts that are not part of this repository; it is not a benchmark, and
the thresholds were chosen on the images below.

| | Before | With the step |
| --- | --- | --- |
| 28 crops of the image from the bug report: title read as Apple Vision reads it | 1 | 24 |
| 42 generated letter-spaced lines: read exactly | 18 | 39 |
| 6 generated pages of real single characters: pages changed | | 0 |
| 108 real screenshots: lines changed | | 3, on 2 screenshots |

- **Bug report crops.** Seven regions of the 1280×720 image (the title alone, with the logo, with the line under it,
  the whole image) at 1, 1.5, 2 and 3 times its size. "As Apple Vision reads it" is not "correctly": Vision gave
  "HALF - LIFE 3", "HALF - LIFE3" or "HALF-LIFE", and it dropped the raised 3 in 4 of the 24. In the other 4 crops,
  all enlarged two or three times, Vision misread the title itself ("HAL LIFE") or spelled it out, and RapidOCRLite's
  reading stayed.
- **Generated lines.** Seven lines drawn letter by letter with Pillow, in SF, Helvetica and Menlo, dark on light and
  light on dark: English, Russian, one in lower case, one with a year, 18 to 64 px. Apple Vision alone reads 41 of the
  42 exactly. The 3 still wrong after the step are lines RapidOCRLite split in one place only ("SETTIN GS"), which is
  not what the step looks for.
- **Real single characters.** Six generated pages with key caps, spreadsheet column letters, page numbers, weekday
  initials, a formula and answer letters, same fonts and themes: every merged text is the same with and without the
  step. A first version changed "x + y = z; a < b" to Vision's "x+y=z; a <b"; hence the requirement that four fifths
  of the single characters are letters or digits.
- **Real screenshots.** 108 screenshots found on one Mac, full screens and phone screens. Of 2,791 units read by both
  engines, RapidOCRLite printed 15 mostly as single characters; 5 qualified, all letter-spaced labels of one app's
  paywall ("T E R M S" to "TERMS", "W E E K L Y" to "WEEKLY"), and the other 10 (a keyboard shortcut, toolbar icons
  read as letters, a map legend) stayed as they were. Nothing else in the 108 merged texts changed.
- **Time.** The step took a median of 0.09 ms and at most 1.5 ms on the 108 screenshots.
- **Not checked.** The benchmark corpus, letter-spaced text in other scripts, vertical text.

### Adaptive contrast and bidirectional merging

The helper looks for faint strokes on a flat background in 32 × 32 pixel tiles. It estimates foreground and
background brightness with Otsu's method. A common background gets one contrast curve across the image,
so letters crossing tile boundaries stay intact. On mixed backgrounds it adjusts only the affected tiles.
Above two megapixels it samples one pixel in four and only retries on a common background. The retry always
uses the original resolution and is skipped above 8,388,608 pixels including padding.

The first RapidOCRLite reading stays available. A retry must agree sufficiently with Apple Vision and preserve
the first pass's reliable text regions. When Vision misses whole lines, the helper also considers how much of
both readings the retry covers and whether RapidOCRLite's own confidence improves. The original engines' local
agreements take precedence over a conflicting retry. Vision still runs just once.

The helper keeps Rapid-only text and fills gaps in its layout with Vision-only boxes. Both missing rows and missing
cells within a row qualify. Each candidate needs at least two alphanumeric characters, Vision confidence of 0.9 or
higher and space clear of existing boxes. This deliberately skips some isolated characters to limit false insertions.
The helper checks the resulting text against the box order before handing it to the unchanged `hybrid_B.py`.

#### Before and after

These are separate local measurements on an Apple M5 Max running macOS 27.2.1. The baseline was the working
tree before this change, including the small-capture padding and letter-spacing repair. Both releases ran in file
mode with the same pinned packages. The images were synthetic Pango renders of English, Russian and Ukrainian
text with known source strings. Each image has equal weight. For scoring, runs of whitespace collapse to one
space and leading and trailing whitespace is removed. An exact match uses the same normalization.

| Set | Images | Mean CER before | Mean CER after | Exact before → after |
| --- | ---: | ---: | ---: | ---: |
| UI, chats, code, identifiers and tables | 24 | 0.24% | 0.24% | 20 → 20 |
| Ten screens rendered at six contrast levels | 60 | 4.44% | 0.32% | 29 → 49 |
| Four large layouts at three contrast levels | 12 | 5.19% | 0.02% | 3 → 10 |
| Additional large screens, seven with faint text | 10 | 12.13% | 0.09% | 3 → 6 |
| Final check with six small and six large images | 12 | 3.55% | 0.62% | 3 → 9 |
| **All synthetic renders** | **118** | **4.22%** | **0.28%** | **58 → 94** |

- **Scope.** The set deliberately overrepresents faint text and repeats some layouts. The two large-screen sets
  informed tuning. The ten additional large screens initially scored 3.07% after the change. One document exposed a
  retry rejection when Vision missed many lines. The final twelve images were rendered after that adjustment.
  A subsequent refinement to tile sampling for sparse labels left their outputs unchanged. The improvement on this
  collection does not predict the error rate on typical desktops or replace the original 119-image benchmark.
- **Regressions.** Character errors fell on 44 images, stayed level on 73 and rose on one very dim terminal image.
  A command-line dash and quote were misread even though an underscore was recovered. Preserving internal
  whitespace during comparison gave 33 → 53 exact matches. Indentation and table formatting remain limitations.
- **Feature contributions.** With only gap recovery enabled, mean CER fell to 3.71% and seven images improved.
  Adaptive preprocessing alone reached 0.28%. In the combined run the helper retried 63 images, selected 46
  retries and needed no additional Vision boxes. All its outputs matched the preprocessing-only run, so these gains
  overlap. A separate three-column example with the retry disabled recovered all three missing middle cells.
- **Timing.** Four passes per build over all 118 images, with record dumps disabled and both engines warm, gave
  472 observations per build. Median recognition time was 64.05 ms before and 62.91 ms after, with p90 of
  147.63 and 147.26 ms. Treat that as similar overall latency. The median RapidOCRLite round trip increased from
  21.40 to 40.41 ms. Vision runs concurrently and often takes longer, but individual retries can increase latency.
  One large, dim page went from roughly 58 to 125 ms without improving. These times exclude selection, worker
  startup and clipboard delivery.

## Local screen-text profile

The [training recipe](../training/README.md) fine-tunes the Indra OCR weights used by RapidOCRLite 5.0.0a17.
The profile measured here has manifest SHA-256
`ef6fa993fe9711c8da526f3fc7b204840222cf7c0acafdcac8038913063b8b7a`.
The comparison used release builds on an Apple M5 Max, macOS 27.2.1, with identical Vision settings, contrast
selection and frozen merge file. The trained helper also protects confident, isolated shortcut boxes when
Vision gives a conflicting reading in the same position.

**First pass** means the helper’s RapidOCRLite text after padding and row assembly, before retries and Vision.
**Final** includes contrast selection, layout repair and merging with Apple Vision. The two CER columns and
the exact count compare the stock and trained builds in that order. Lower CER is better.

| Synthetic regions | Images | First pass CER | Final CER | Final exact | Better / tied / worse |
|---|---:|---:|---:|---:|---:|
| Earlier benchmark with repeated faint layouts | 166 | 5.209% → 0.343% | 0.332% → 0.110% | 130 → 144 | 25 / 137 / 4 |
| Additional macOS text, code and identifiers | 120 | 1.099% → 0.431% | 0.564% → 0.333% | 96 → 105 | 14 / 103 / 3 |
| Additional macOS panels including 16 menus | 104 | 2.109% → 1.278% | 1.916% → 1.051% | 70 → 77 | 20 / 81 / 3 |
| Unseen menus with keyboard shortcuts | 48 | 15.322% → 5.256% | 15.768% → 7.060% | 0 → 2 | 43 / 4 / 1 |
| Unseen controls without shortcuts | 48 | 1.692% → 1.149% | 1.548% → 1.212% | 37 → 34 | 5 / 39 / 4 |
| **Combined** | **486** | **4.182% → 1.130%** | **2.373% → 1.162%** | **333 → 362** | **107 / 364 / 15** |

Mean CER is the unweighted average of the per-image Unicode Levenshtein distance divided by reference length.
Trim both ends and collapse each run of whitespace to one space. Preserve case, punctuation and script.
Exact counts use the same normalization. The first-pass edit count fell from 3,697 to 452. Final edits fell
from 740 to 341. On the 422 non-menu images, final CER fell from 0.561% to 0.363%.

**How independent are the results?** The first 166 images helped select checkpoints. The signs of improvement
on the first 120 fresh regions were followed by a mixed-script training pass. The 104 panels then exposed
missing keyboard symbols. Only the last 96 images were held out throughout development of the final profile.
On those 96, mean final CER fell from 8.658% to 4.136%, with 37 → 36 normalized exact matches. Half were menus,
an unusually difficult mix. These synthetic images do not estimate the error rate of everyday desktop captures.
Real screenshots and indentation fidelity were not scored.

**What still fails.** On the 48 unseen menus the trained first pass recovered 32 of 96 distinct shortcut
strings exactly as whitespace-delimited tokens. The final merge retained 26. Stock recovered none. The
trained build inserted no keyboard symbols on the 48 controls. On the 30 Russian images in the 120-region
group, final CER rose from 0.452% to 0.698%, with 25 exact in both. Cyrillic and Latin look-alikes remain
ambiguous in names and codes. The 26 Russian images in the 104-panel group improved from 2.117% to 1.357%.

**Timing.** With diagnostics off, four warm file-mode passes in stock, trained, trained, stock order
gave 972 captures per build. All 1,944 results used both engines and matched the scored text. Median total
recognition was 64.32 → 65.14 ms, p90 was 88.42 → 92.94 ms, and median helper time was 36.52 → 36.22 ms.
One trained run took 606 ms on a capture where Vision alone took 606 ms. Startup, region selection and
clipboard delivery are excluded. The profile adds about 17 MiB to the app bundle.
