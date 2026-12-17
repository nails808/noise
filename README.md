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
  sample rate/mono, pattern rename. Originals untouched.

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
- Tempo-synced preview and transpose on preview
- Exact duplicate detection by content hash
- Drag samples straight into your DAW

## Install

noise is US$29 per platform on Gumroad, with a free 7-day trial
(full features; the app stops working after 7 days unless you buy a
serial). Your licence key arrives by email. One serial per computer —
deactivate in Settings to move it.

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

The licence-verification worker is not in this repo (it holds
deployment configuration); the app talks to the hosted worker.

## Licence

noise is a commercial app. Source is published for transparency;
buying a licence key is how you support development.
