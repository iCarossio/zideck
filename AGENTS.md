# Hanzi

Hanzi is a native iOS (Swift, SwiftUI) flashcard app for learning the 3,800 most frequent simplified Chinese characters and 9,500 most frequent words.
Cards are typed-answer flashcards (pinyin and meaning) scheduled with FSRS-6 spaced repetition, displaying ruby pinyin above characters with real bundled audio.
Everything runs fully offline using local SQLite stores with no account or network API, distributed to the owner's iPhone via TestFlight.

## Repository layout

```
hanzi/
  project.yml            XcodeGen definition of the app project (the .xcodeproj is generated, not committed)
  App/                   SwiftUI app target: one folder per feature under App/Features/
  UITests/               XCUITest target
  HanziKit/              Swift package with all logic, tested with `swift test`
    Sources/HanziKit/    Models, Content, Progress, Scheduler, Matching, Session, Audio
  tools/                 Python data build, run with uv: rankings, readings, variants, glosses, audio, verification
  Content/               content.sqlite and gloss data (committed); audio is built into a cache, not committed
  scripts/               check.sh (fast / full / offline), build_audio.sh, testflight.sh, appstore.py
  docs/                  release runbook, App Store listing, coverage report, notes per ticket, attributions
```

## Building and testing

Use Xcode 27.2, XcodeGen 2.49.1, and `uv` with Python 3.12. Run `xcodegen generate` from the repository root, open `Hanzi.xcodeproj`, and run the `Hanzi` scheme on an iPhone simulator. Build the audio cache before testing bundled playback.

Run checks from the repository root through `scripts/check.sh`.

- `scripts/check.sh tools` — run the Python data-build test suite (`cd tools && uv run pytest -q`).
- `scripts/check.sh kit` — run `swift test --package-path HanziKit` (skipped until `HanziKit/Package.swift` exists).
- `scripts/check.sh fast` — run both `tools` and `kit`.
- KPI modes: `scripts/check.sh kpi-content`, `kpi-coverage`, `kpi-gloss`, `kpi-audio`, `kpi-categories`, `kpi-fsrs`, `kpi-matching`, `kpi-variants`. Each exits 1 while its target is missing, when a Swift filter executes zero tests, or when required sample counts (`kpi-fsrs`: >= 50 sequences, `kpi-matching`: == 200 pairs) are not reported and satisfied.
- `scripts/check.sh full` runs the fast checks, generates the project, and builds and tests the app on a simulator. Set `HANZI_SIMULATOR_ID` to an already booted simulator to select it. In parallel ticket runs, the coordinator queues the full UI suite. For a focused UI check, use `xcodebuild test -scheme Hanzi -destination "platform=iOS Simulator,id=$HANZI_SIMULATOR_ID" -parallel-testing-enabled NO -only-testing:HanziUITests/TestClass CODE_SIGNING_ALLOWED=NO`, replacing `TestClass` with the XCTest class name.
  The `xcodebuild test` limit defaults to 90 minutes. Set `HANZI_UI_TEST_TIMEOUT` to a positive `timeout` duration such as `120m` to override it. The kill grace period is 10 seconds.
- `scripts/check.sh offline` scans app and package sources for network APIs and tracked files for private keys.
- `scripts/screenshots.sh` runs the screenshot tests at default and XXL text sizes in light and dark on iPhone 18 Pro and iPhone 17e. It uses existing, shut-down devices, runs one at a time, and exports PNGs under `build/screenshots/` by device, appearance, and test. Set `HANZI_SCREENSHOT_18_PRO` or `HANZI_SCREENSHOT_17E` to a device name or UUID to select different devices of those models. See [UI testing and screenshots](docs/notes/ANT-2521.md).

## Rebuilding content

`Content/content.sqlite` is the committed app database. Review changes to generated gloss and category inputs before merging. Rebuild the base database and apply the reviewed translations, sentences, and categories in order.

```sh
cd tools
uv run python -m hanzi_tools.verify_gloss
uv run python -m hanzi_tools.merge_gloss --rebuild
uv run python -m hanzi_tools.merge_categories
uv run python -m hanzi_tools.tokens
uv run python -m hanzi_tools.lexicon
cd ..
scripts/check.sh kpi-content
scripts/check.sh kpi-coverage
scripts/check.sh kpi-gloss
scripts/check.sh kpi-categories
```

Use `--build-date YYYY-MM-DD` on `merge_gloss --rebuild` to reproduce a dated base build. The tools check downloaded sources against the pins in `Content/sources/`. The tools cache defaults to `tools/.cache/` and can be set with `HANZI_CACHE`. Jun Da measures written coverage, and SUBTLEX-CH informs the ranking and spoken coverage. The raw corpora stay out of the bundle. See the [schema](docs/schema.md), [gloss guide](docs/gloss-guide.md), [category guide](docs/category-guide.md), and [lexicon build](docs/lexicon.md).

## Rebuilding audio

Run `scripts/build_audio.sh` after rebuilding content. The script uses the current database to find playback keys, prefers pinned human recordings, and generates the gaps with local Kokoro and speech recognition. It writes `Content/audio_manifest.json` and stores audio under `~/Library/Caches/hanzi-audio/`. Xcode copies the cached audio into the bundle via `scripts/link_audio.sh`. Keep the audio files out of git.

`scripts/build_audio.sh --print-audio-root` locates the cache for the current pins. Run `scripts/check.sh kpi-audio` to verify the built bundle and report the speech recognition results. See [recorded audio](docs/notes/ANT-2517.md) and [generated audio](docs/notes/ANT-2538.md).

## Releases

Develop and release Zideck from this repository only. It is public: keep App Store Connect IDs, personal e-mail addresses, and phone numbers out of it, along with the key. Keep the key out of repositories, worktrees, app bundles, and logs. The key stays in `~/.appstoreconnect/private_keys/` on the release Mac. The other private values are in `release.env` of the private repository `iCarossio/zideck-private`, and the scripts read them from there.

`scripts/testflight.sh archive --dry-run` builds and checks an unsigned archive locally. To ship a TestFlight build, use `scripts/testflight.sh archive --manual`, `upload`, `status --wait`, and `distribute`. The app uses bundle ID `tech.escape.hanzi` and team `RV5QWCVRL2`. The version is `VERSION` in `project.yml`, and the build number is 200 plus the commit count. Set `VERSION` or `BUILD_NUMBER` in the shell to override them. The archive records the exact build in `build/release.json`.

`scripts/appstore.py` ships the App Store version from `docs/appstore/`. See [the release runbook](docs/release.md) for every deployment variable and the steps.

## Notes for other tickets

Notes for other tickets go to `docs/notes/<ISSUE>.md`. Never write cross-ticket notes in shared docs.
