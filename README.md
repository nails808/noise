# noise

**The sample manager that knows what you own.**

noise is a paid, offline-first sample manager for electronic music
producers on Windows and macOS. One-time purchase, no subscription,
no store, no account. Your library never leaves your computer.

![noise](assets/mockup-library.png)

## Why noise

Most sample managers help you find sounds. noise also answers the
questions that matter when you release music:

- **Licence ledger** — record each pack's source store, licence type,
  purchase date, terms and receipt. Bulk-assign by pack, see an
  "unknown licence" view so gaps are visible.
- **Usage tracking + proof dossier** — mark samples used in a
  project/release and export a licence proof dossier (HTML/CSV) for
  distributors and Content ID disputes.
- **Library health** — move or rename folders and relink by content
  hash without losing tags, collections or licence records. Safe
  duplicate review (nothing is ever auto-deleted), backup/restore,
  portable JSON/CSV export, pack inventory.
- **Batch tools** — trim silence, loudness/peak normalise, convert
  sample rate/mono, pattern rename, and convert between WAV, MP3,
  FLAC, AIFF and M4A (or keep the original format). Originals
  untouched — output always goes to a folder you choose, and a name
  clash with a source file gets a suffix instead of overwriting it.

## Browsing

- Waveform audition with loop playback and loudness-matched preview
- Search with filters (type, BPM range, key) and natural-language-ish
  terms ("dark driving loop")
- BPM + key detection, editable, with half/double-time correction —
  corrections stick
- Auto-tags from filename/path rules + audio analysis (honest scope:
  rule-based, not ML classification)
- Loop / one-shot classification, favourites, ratings, tags,
  collections and smart collections
- Similarity search ("similar sounds") and a visual sound map
- Tempo-synced preview and transpose on preview (playback-rate
  based, so pitch and tempo move together — for every format)
- Exact duplicate detection by content hash
- Drag samples straight into your DAW

## Formats

WAV, MP3, FLAC, AIFF, AIF and M4A are fully supported
(case-insensitive extensions); OGG and AAC files are also recognised
and analysed. Waveform, duration, BPM, key, loop/one-shot,
auto-tags, similarity features and loudness populate for every
format.

| Format | Analysis | Batch in | Batch out | Preview |
|---|---|---|---|---|
| WAV | ✓ pure Dart | ✓ | ✓ 16-bit | ✓ |
| AIFF / AIF | ✓ pure Dart | ✓ | ✓ 16-bit | ✓* |
| MP3 | ✓ FFmpeg | ✓ | ✓ 320 kbps | ✓ |
| FLAC | ✓ FFmpeg | ✓ | ✓ lossless | ✓* |
| M4A | ✓ FFmpeg | ✓ | ✓ AAC 256 kbps | ✓ |
| OGG / AAC | ✓ FFmpeg | ✓ | keep-original only | platform-dependent |

\* Preview plays through the operating system's audio stack
(Media Foundation on Windows, AVFoundation on macOS), so a format
the OS codec set lacks (e.g. AIFF on some Windows installs, FLAC on
older Windows) may not preview even though analysis and batch work.

Batch output carries metadata where the format supports it: title
from the sample name, comment with tags/BPM/key. WAV and AIFF/AIF
decode/encode are pure Dart (AIFF includes AIFC `sowt`
little-endian and float32/64); MP3/FLAC/M4A/OGG/AAC use the bundled
FFmpeg sidecar described below. If that sidecar is ever missing,
WAV/AIFF keep working and other formats fall back to filename
heuristics instead of crashing.

## Install

noise is US$29 on Gumroad — one combined licence page for both
platforms: https://nails808.gumroad.com/l/noise-windows — with a
free 7-day trial (full features; the app stops working after 7 days
unless you buy a serial). Your licence key arrives by email. One
serial per computer — deactivate in Settings to move it.

- **Windows:** unzip, run `noise.exe`. SmartScreen may warn because
  the build is unsigned: choose **More info → Run anyway**.
- **macOS:** unzip, drag `noise.app` to Applications. First launch:
  **right-click → Open** (ad-hoc signed, not notarised).

Activate with your licence key on first launch. After activation the
app works offline, with a 7-day grace period between licence checks.

## Build from source

Flutter (stable), Windows + macOS desktop enabled:

```sh
flutter pub get
flutter analyze
flutter test
flutter build windows --release   # on Windows
flutter build macos --release     # on macOS
```

GitHub Actions builds both platforms on every push to `main` and
publishes them as the rolling **latest** release.

For MP3/FLAC/M4A support in a local build, either put `ffmpeg` on
your PATH, set `NOISE_FFMPEG` to its path, or copy the binary beside
the app executable (Windows: `ffmpeg.exe` next to `noise.exe`;
macOS: `noise.app/Contents/Resources/ffmpeg`). CI downloads and
bundles it automatically (below), and the format tests use it via
`NOISE_FFMPEG` when present, skipping gracefully when it is not.

The licence-verification worker is not in this repo (it holds
deployment configuration); the app talks to the hosted worker.

## Licence

noise is a commercial app. Source is published for transparency;
buying a licence key is how you support development.

### FFmpeg attribution

Release packages bundle an unmodified FFmpeg binary, run as a
separate sidecar process for MP3/FLAC/M4A/OGG/AAC decoding and
encoding. FFmpeg is © the FFmpeg developers and is licensed under
the GNU Lesser General Public License (LGPL) version 2.1 or later,
with some builds/components under the GNU General Public License
(GPL) version 3 — the macOS build in particular is a GPL build.
Builds used:

- **Windows:** BtbN FFmpeg-Builds, LGPL static variant —
  https://github.com/BtbN/FFmpeg-Builds
- **macOS:** Martin Riedl static builds (arm64 + Intel, combined
  universal) — https://ffmpeg.martin-riedl.de/

FFmpeg source code is available from https://ffmpeg.org/releases/
and https://github.com/FFmpeg/FFmpeg; the build scripts for the
Windows binary are at the BtbN link above. LAME (MP3 encoding) is
© The LAME Project, licensed under the LGPL. This attribution does
not imply endorsement by the FFmpeg or LAME projects.
