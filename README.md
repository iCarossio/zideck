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

CC-CEDICT and wordfreq data use CC BY-SA 4.0. Recordings use the CC BY-SA 4.0 and 3.0 US terms listed for audio-cmn and Shtooka. CFDICT uses CC BY-SA 3.0 Unported. The Kokoro model uses Apache 2.0. Character breakdowns in `Content/parts.sqlite` come from [Make Me a Hanzi](https://github.com/skishore/makemeahanzi) by Shaunak Kishore (LGPL-3.0-or-later), with fallback decompositions from [CJKVI IDS](https://github.com/cjkvi/cjkvi-ids), based on the CHISE IDS Database (GPL-2.0, CHISE IDS terms), so that file carries those terms. Parts of speech come from the [jieba](https://github.com/fxsjy/jieba) dictionary by Sun Junyi (MIT). Jun Da is used for coverage analysis, and SUBTLEX-CH informs the ranking. The raw corpora stay out of the app bundle. Full source terms and credits are in Settings → Attributions and the [source records](Content/sources/).

### Audio recordings

The repository contains no audio. `scripts/build_audio.sh` downloads the pinned recordings from their upstream sources into a local cache, and Xcode copies them into the app bundle. The MIT License does not cover them.

- Human recordings come from [Audio-CMN](https://github.com/hugolpz/audio-cmn) (CC BY-SA 4.0, 2015) by Chen Wang, Yue Tan, Nicolas Vion and Hugo Pierre Lopez. The original Mandarin word recordings come from the Shtooka project and the University of Caen, copyright 2009 Yue Tan ([CC BY-SA 3.0 US](https://creativecommons.org/licenses/by-sa/3.0/us/)).
- If you redistribute these recordings, in an app build or otherwise, credit their authors as above, link the licence, say whether you changed them (the build copies them unchanged as MP3, under new file names), and share them, with any changes, under the same CC BY-SA licence. The app does this in Settings → Attributions.
- Words without a recording get generated audio from [Kokoro-82M v1.1-zh](https://huggingface.co/hexgrad/Kokoro-82M-v1.1-zh) by hexgrad, with Mandarin training data from LongMaoData (Apache 2.0). The model weights are not included, and the generated clips are built locally like the recordings.

