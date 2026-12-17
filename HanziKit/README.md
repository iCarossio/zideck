# HanziKit

Core domain library for the Hanzi iOS app. Built in Swift 6 language mode with strict concurrency and tested on macOS via `swift test`.

## Targets

- `HanziKit`: library target depending on `GRDB.swift` (`7.12.1`).
  - `Models.swift`: shared contract types (`ItemKind`, `ItemID`, `Variety`, `Pronunciation`, `Lang`, `Gloss`, `ExampleWord`, `Sentence`, `Item`, `Rating`, `CardStatus`, `CardState`, `FieldVerdict`, `AnswerVerdict`, `UserSettings`, `learnedStabilityDays`, `Clock`, `SystemClock`, `TestClock`).
- `HanziKitTests`: unit test target with bundled `Fixtures/` resources.

## Commands

```bash
swift build --package-path HanziKit
swift test --package-path HanziKit
```
