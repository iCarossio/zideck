# Hanzi

Hanzi is an offline iPhone flashcard app for learning the 3,800 most frequent simplified Chinese characters and 9,500 ranked words. Type pinyin and a meaning, then review the card with pinyin above the characters, audio, and translations. FSRS-6 schedules reviews. Content and progress live in local SQLite databases.

## Run locally

Install Xcode 27.2, XcodeGen 2.49.1, and `uv` with Python 3.12. Run these commands from the repository root.

```sh
scripts/build_audio.sh
xcodegen generate
open Hanzi.xcodeproj
```

Choose an iPhone simulator in Xcode and run the `Hanzi` scheme. The repository includes the content database. See [AGENTS.md](AGENTS.md) for checks, rebuilds, and TestFlight.

## Licences and attribution

The source code is released under the [MIT License](LICENSE). The bundled data is not: each source keeps its own licence, listed below and in `Content/sources/`. Derived data files, such as `Content/content.sqlite`, carry the share-alike terms of the CC BY-SA sources they include. The test fixture `tools/tests/fixtures/coverage/junda_mo.html` is a 50-row excerpt of Jun Da's character frequency list, which is for research and teaching only and is not covered by the MIT License.

CC-CEDICT and wordfreq data use CC BY-SA 4.0. Recordings use the CC BY-SA 4.0 and 3.0 US terms listed for audio-cmn and Shtooka. CFDICT uses CC BY-SA 3.0 Unported. The Kokoro model uses Apache 2.0. Jun Da is used for coverage analysis, and SUBTLEX-CH informs the ranking. The raw corpora stay out of the app bundle. Full source terms and credits are in Settings → Attributions and the [source records](Content/sources/).
