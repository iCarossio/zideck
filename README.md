<p align="center"><img src="docs/images/icon.png" width="128" height="128" alt="Zideck app icon"></p>

<h1 align="center">Zideck</h1>

<p align="center"><b>Open-source Chinese flashcards for iPhone.</b><br>
Free forever. No ads, no tracking, no account, no in-app purchases. Works fully offline.</p>

<p align="center"><a href="https://apps.apple.com/app/id6848185216">App Store</a> (in App Review) · <a href="https://icarossio.github.io/zideck/privacy/">Privacy Policy</a> · <a href="https://icarossio.github.io/zideck/support/">Support</a> · <a href="LICENSE">MIT licence</a></p>

<p align="center">
<img src="docs/images/screen-1.jpg" width="250" alt="Today screen">
<img src="docs/images/screen-2.jpg" width="250" alt="Typing pinyin and meaning from memory">
<img src="docs/images/screen-3.jpg" width="250" alt="Card back with meaning, audio and common words">
</p>
<p align="center">
<img src="docs/images/screen-4.jpg" width="250" alt="Tapping a word in an example sentence">
<img src="docs/images/screen-5.jpg" width="250" alt="Character progress grid">
<img src="docs/images/screen-6.jpg" width="250" alt="Words by topic">
</p>

## What is in the deck

- **3,800 simplified characters** ranked by blended written and spoken frequency, all with English, French, and Spanish glosses.
- **9,500 ranked words**, yielding **7,639 separate multi-character word cards** (the other 1,861 are single characters already in the character deck; 11,439 cards total offline) organized into 24 topical categories.
- **2,135 word cards** (word rank up to 3,000) include French and Spanish translations and an example sentence; word cards ranked 3,001–9,500 ship with English glosses and audio.
- **Typed or flip-to-grade study** with ruby pinyin above characters, bundled offline audio (human recordings first, Kokoro-generated audio for the rest), optional regional pronunciation variants, and character breakdowns.
- **Spaced repetition**: adaptive calendar-day scheduling sets review due dates (first passes at 1, 3, and 7 local days for Hard, Good, and Easy, adapting per card on later reviews; missed cards stay pending in the session), while FSRS-6 tracks memory stability statistics. Content and progress live in local SQLite databases.

## Run locally

Install Xcode 27.2 or later, XcodeGen 2.49.1, and `uv` with Python 3.12. Run these commands from the repository root.

```sh
scripts/build_audio.sh
xcodegen generate
open Hanzi.xcodeproj
```

Choose an iPhone simulator in Xcode and run the `Hanzi` scheme (the internal project, scheme, and bundle identifier remain `Hanzi` / `tech.escape.hanzi`; the app display name is `Zideck`). The repository includes the content databases. See [AGENTS.md](AGENTS.md) for checks, rebuilds, and TestFlight.

## Licence

The app source code is released under the [MIT licence](LICENSE). The bundled data keeps its own licences, listed below.

## Data licences and attribution

CC-CEDICT and wordfreq data use CC BY-SA 4.0. Recordings use the CC BY-SA 4.0 and 3.0 US terms listed for audio-cmn and Shtooka. CFDICT uses CC BY-SA 3.0 Unported. The Kokoro model uses Apache 2.0. Character breakdowns and parts of speech use Make Me a Hanzi (LGPL-3.0-or-later), CJKVI IDS (GPL-2.0), Unihan (Unicode License V3), and jieba (MIT); the offline matching lexicon uses Open English WordNet and Open Multilingual Wordnet sources; SQLite access uses GRDB.swift (MIT). Jun Da is used for coverage analysis only, and SUBTLEX-CH (freely available data by Cai & Brysbaert, 2010) informs the ranking; the raw corpora stay out of the app bundle. Full source terms and credits are in Settings → Attributions and the [source records](Content/sources/).
