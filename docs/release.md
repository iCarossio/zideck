# Release

Zideck is built and released from this repository, for the Escape Technologies team `RV5QWCVRL2`. The bundle id is `tech.escape.hanzi` and the app record is Apple ID 6848185216. Every release uses that record.

- `scripts/testflight.sh` ships TestFlight builds.
- `scripts/appstore.py` ships the App Store version.

## Deployment variables

This repository is public. Settings that anyone may see are kept in it. The App Store Connect key, its IDs, personal e-mail addresses, and phone numbers are not. The key stays on the release Mac. The other private values are in `release.env` of the private repository `iCarossio/zideck-private`, called the private repository below. Both scripts read that file with `gh` each time they run, so a change there applies to the next run. A value set in the shell wins. Never commit the private values here, and never print or log them.

| Variable | Where it is set | What it is for |
| --- | --- | --- |
| `VERSION` | `project.yml` | Marketing version of the next build. Apple refuses a version that is not higher than the last one approved for the App Store. |
| `BUILD_NUMBER` | Computed by `scripts/testflight.sh` | 200 plus the commit count. Builds up to 1.0.1 (204) were numbered in an earlier repository, so this count starts above them. |
| Bundle id, team, signing profile | `project.yml` | App identity and signing. |
| `APP_ID`, `VERSION_STRING` | `scripts/appstore.py` | The app record and the App Store version that the listing commands may change. |
| Price, countries, categories, age rating | `docs/appstore/app.json` | App Store listing. |
| Store texts, notes for App Review | `docs/appstore/en-US/` | App Store listing. |
| `ASC_KEY_ID`, `ASC_ISSUER_ID` | Private repository | Every command that talks to Apple. |
| `ASC_OWNER_EMAIL` | Private repository | `testflight.sh auth` and `--bootstrap-owner`. |
| `ASC_REVIEW_FIRST_NAME`, `ASC_REVIEW_LAST_NAME`, `ASC_REVIEW_PHONE`, `ASC_REVIEW_EMAIL` | Private repository | The contact given to App Review. |
| `ASC_EXTRA_TESTER_EMAILS` | Private repository | `testflight.sh --bootstrap-owner` only. Addresses are separated by commas. |
| API key, role App Manager | `~/.appstoreconnect/private_keys/AuthKey_<ASC_KEY_ID>.p8` | Signs the requests to Apple. |

`release.env` holds one `NAME=value` per line. Without access to the private repository, the scripts say so and use `hanzi.env` and `hanzi-testers.env` in `~/.appstoreconnect/` instead. Set `ZIDECK_PRIVATE_REPO` to read from another repository.

To release from another Mac, log in with `gh auth login`, copy the key file to the path above, and install what `archive --manual` signs with: the Apple Distribution certificate with its private key, and the `tech.escape.hanzi App Store` profile.

## Version and build number

`project.yml` keeps a default of `1` for `BUILD_NUMBER`, so ordinary `xcodegen generate` builds stay stable. The archive passes `VERSION`, `BUILD_NUMBER`, `MARKETING_VERSION`, and `CURRENT_PROJECT_VERSION` to `xcodebuild`. `scripts/ExportOptions.plist` sets `manageAppVersionAndBuildNumber` to false, so App Store Connect does not replace those numbers.

When you raise `VERSION`, also raise the version that `testAboutShowsFreeForeverLinksAndVersion` expects in `UITests/SettingsUITests.swift`. In a shallow clone the commit count is too low, so set `BUILD_NUMBER` by hand there.

## Ship a TestFlight build

Commit first, because the build number comes from the commit count. Then run:

```sh
scripts/testflight.sh archive --manual
scripts/testflight.sh upload
scripts/testflight.sh status --wait
scripts/testflight.sh distribute
scripts/testflight.sh status
```

`archive --dry-run` checks the same build without signing it. It builds audio with `scripts/build_audio.sh`, runs `xcodegen generate`, and archives with `xcodebuild archive -scheme Hanzi -destination generic/platform=iOS` into `build/Hanzi.xcarchive`. The configuration is Release and `CODE_SIGNING_ALLOWED` is `NO`. It reads no private variable, exports no IPA, and does not call App Store Connect. It then checks the archived `.app`: Audio holds real files, the bundled `sources` folder matches `Content/sources` byte for byte, and the bundle contains no Jun Da file, no SUBTLEX-CH file, no private key, no `.p8`, and no `tools/.cache` content. A `Content/sources` file with `shipped: true` and `non_commercial: true` fails the check. The command prints the measured size. It deletes `build/release.json`.

`archive --manual` makes the same archive, signed with the installed profile `tech.escape.hanzi App Store` and the Apple Distribution identity in the keychain. It does not contact Apple. `archive` without an option lets Xcode create or download signing assets with the API key, and uses the installed identity if Apple refuses. Both export an IPA into `build/export`, check its team, bundle id, and profile, and write `build/release.json` with `bundleId`, `version`, and `buildNumber` read from the archived app.

`upload` sends that exact build. It does not upload "the latest" build.

`status` reports the build in `build/release.json`: its processing state, whether it is assigned to Owner and to Friends & Family, and its beta review state. It exits 1 until the build is processed and assigned to both. `status --wait` only waits for processing, for up to 60 minutes. To look up another build, put its `bundleId`, `version`, and `buildNumber` in `build/release.json`.

`distribute` needs a build in processing state `VALID`. It sets the export compliance answer if it is missing, assigns the build to the existing groups Owner and Friends & Family, and submits it for TestFlight beta review if Apple requires one. Owner is an internal group and does not wait for that review. If another build is in review, the submission stays pending: run `distribute` again once that review ends. The command never creates a group and never adds a tester.

`distribute --bootstrap-owner` sets up internal testing. It finds or creates the internal group Owner, adds the testers in `ASC_OWNER_EMAIL` and `ASC_EXTRA_TESTER_EMAILS` to it, and assigns the build. `status --bootstrap-owner` checks the result.

`auth` is read-only. It lists the team's apps, reports whether the bundle id and the app record exist, and checks that the user in `ASC_OWNER_EMAIL` can be an internal tester and can see the app.

## Credentials and writes

`scripts/testflight.sh` never uses `set -x`. A signed token stays in memory and is never printed. API errors print only `HTTP` and the status code, after the addresses, key id, issuer id, and key path are redacted.

Every Apple write is appended, redacted, to `build/release-mutations.log`. The script refuses any write other than these:

- signing resources for this bundle id
- the upload
- the export compliance answer of the `build/release.json` build
- the assignment of that build to Owner and Friends & Family
- the TestFlight beta review submission of that build
- with `--bootstrap-owner`: the internal group Owner, and testers from the two address variables in that group

## App name and app record

The app's public name is **Zideck**. The build shows it on the Home Screen (`CFBundleDisplayName` in `project.yml`), in reminders, and in the in-app text. The App Store and TestFlight show "Zideck - Chinese Flashcards". The suggested backup filename is `Zideck Progress.json`. Import accepts any valid backup whatever its filename, including `Hanzi Progress.json` from earlier builds.

The scheme, product name, module, and on-disk paths stay `Hanzi`, and the bundle id stays `tech.escape.hanzi`, so an update keeps the learner's progress and earlier backups.

Do not create another app record. Apple's API cannot create one either: "Don't use this API to create new apps; instead, create new apps on the App Store Connect website." (https://developer.apple.com/documentation/appstoreconnectapi/apps)

## Ship an App Store version

`scripts/appstore.py` is the App Store Connect client for the listing at https://apps.apple.com/app/id6848185216. It uses the standard library only and signs its token with `openssl`, as `scripts/testflight.sh` does. The token goes only to `api.appstoreconnect.apple.com`. Screenshot uploads use the headers Apple returns and never the token.

It never prints, logs, or writes the key, the token, request bodies, signed upload URLs, or the `ASC_REVIEW_*` values. Errors print the operation name, HTTP status, and Apple error codes only. Writes are refused unless they target the app or a resource found under it. Every write appends the operation name, resource IDs, and HTTP status to `build/appstore-mutations.log`.

| Command | What it does |
| --- | --- |
| `check` | Read-only. Compares the listing with `docs/appstore`, the approved screenshots, and `build/release.json`. Prints one line per difference and exits 1 when there is any. |
| `status` | Read-only. Prints the state of the version, its review submissions, and any country that is missing, unexpected, or restricted. Exits 0 only when the version is live everywhere it should be. |
| `push` | Creates or updates the version, texts, categories, content rights, age rating, and review contact. The version is released automatically after approval. |
| `push-distribution` | Sets the Free price and the countries: every App Store country, minus `excluded_territories`, and minus the 27 EU countries while `eu_trader_verified` is false. |
| `shots <dir>` | Checks the six 6.9-inch screenshots against `<dir>/manifest.sha256`, uploads them, sets their order, then deletes the old ones. |
| `attach` | Attaches the build in `build/release.json` to the version. |
| `submit` | Checks everything again, then submits the version for App Review. This cannot be undone. |

`scripts/appstore_screenshots.sh` makes the screenshots. The approved set is read from `HANZI_SCREENSHOT_DIR`, or from `.maxxfactory/artifacts/appstore-screenshots`, which is not in git.

### Before the next version

The App Store commands were written for 1.0.0 and need two changes before they can ship an update:

- `VERSION_STRING` in `scripts/appstore.py` is `1.0.0`, and creating any other version is refused. Change it, with the tests in `tools/tests/test_appstore_*.py`.
- `push` does not send release notes. Apple requires them for an update. Write them in `docs/appstore/en-US/release_notes.txt` and send them as `whatsNew`.

Then ship the build to TestFlight as above, and run `push`, `push-distribution`, `shots` if the screens changed, `attach`, `check`, and `submit`. Follow it with `status`.

### Only on the App Store Connect website

- **App Privacy**: the answer is "Data Not Collected". Apple has no API for it. If the app ever collects data or uses a new required-reason API, update `App/PrivacyInfo.xcprivacy` before archiving, then these answers.
- **Business, Agreements, Compliance**: the EU trader status must stay Active while `eu_trader_verified` is true in `docs/appstore/app.json`.
- **Pricing and Availability**: availability on Apple silicon Mac and Apple Vision Pro.

The privacy and support pages linked from the listing and the app are `docs/privacy.md` and `docs/support.md`. GitHub Pages publishes them from `main`. App Review needs both to stay online.

### Resources and fields

Confirmed on 2026-12-21 against the real record with read-only calls, and against the App Store Connect API reference ([documentation](https://developer.apple.com/documentation/appstoreconnectapi)). Paths are under `https://api.appstoreconnect.apple.com`.

| Item | Call | Fields used |
| --- | --- | --- |
| Version | `GET /v1/apps/{app}/appStoreVersions?filter[versionString]={version}&filter[platform]=IOS` | `versionString`, `platform`, `appVersionState` (not the deprecated `appStoreState`), `copyright`, `releaseType` |
| Version text | `GET /v1/appStoreVersions/{id}/appStoreVersionLocalizations` | `locale`, `description`, `keywords`, `promotionalText`, `supportUrl`, `marketingUrl` |
| Name, subtitle, privacy URL | `GET /v1/apps/{app}/appInfos`, then `GET /v1/appInfos/{id}/appInfoLocalizations` | `locale`, `name`, `subtitle`, `privacyPolicyUrl` |
| Categories | `GET /v1/appInfos/{id}?include=primaryCategory,secondaryCategory` | relationships `primaryCategory`, `secondaryCategory` (IDs such as `EDUCATION`) |
| Content rights | `GET /v1/apps/{app}` | `contentRightsDeclaration` |
| Age rating | `GET /v1/appInfos/{id}/ageRatingDeclaration` | the declaration attributes, such as `gambling` and `profanityOrCrudeHumor` |
| Price | `GET /v1/apps/{app}/appPriceSchedule`, then `GET /v1/appPriceSchedules/{id}/manualPrices?include=appPricePoint` | `appPricePoints.customerPrice` (`0.0` is Free). HTTP 404 on manual prices means no price is set |
| Territories | `GET /v1/territories`, `GET /v1/apps/{app}/appAvailabilityV2`, then `GET /v2/appAvailabilities/{id}/territoryAvailabilities?include=territory` | `available`, `contentStatuses`, relationship `territory` (ID is the alpha-3 code). HTTP 404 on `appAvailabilityV2` means none is set |
| Review contact and notes | `GET /v1/appStoreVersions/{id}/appStoreReviewDetail` | `contactFirstName`, `contactLastName`, `contactPhone`, `contactEmail`, `notes`. Contact values are checked for presence and never printed |
| Screenshots | `GET /v1/appStoreVersionLocalizations/{id}/appScreenshotSets?filter[screenshotDisplayType]=APP_IPHONE_67`, then `GET /v1/appScreenshotSets/{id}/appScreenshots` | `fileName`, `fileSize`, `assetDeliveryState.state` (`COMPLETE`). Apple returns no SHA-256 |
| Attached build | `GET /v1/appStoreVersions/{id}/build` | `version` (the build number in `build/release.json`) |
| Review submission | `GET /v1/apps/{app}/reviewSubmissions` | `state` |

## Bundle size

Measured on the unsigned dry-run archive. That run recorded marketing version `0.1.0` and build `78` (`git rev-list --count HEAD` at the time). The build number changes when the commit count changes. Audio bytes count every bundled `.mp3` and `.m4a` file. A word key in `generated`, or any word key whose `entries` source is not `audio-cmn`, counts as a generated word. Other `word/` files count as recorded words.

| Part | Bytes | Files |
| --- | ---: | ---: |
| App (sum of file sizes) | 143825196 | 11289 |
| Audio (`.mp3` and `.m4a`) | 112825489 | 11266 |
| Database (`content.sqlite` and `lexicon.sqlite`) | 26857472 | 2 |
| Syllables | 12330913 | 1255 |
| Recorded words (source `audio-cmn`) | 48422773 | 4367 |
| Generated words | 23560897 | 3118 |
| Sentences | 25597530 | 2134 |
| Variants | 2913376 | 392 |

`entries` coverage was 5605/5605. Those keys are the human `.mp3` files. `generated` coverage was 5661/5661. Those keys are the Kokoro `.m4a` files: 17 syllables, 3118 words, 2134 sentences, and 392 variants. The manifest lists 249 `asr_failed` clips, and those files are not in the bundle. Nothing was removed.

This archive is 143825196 bytes, under the 200 MiB over-the-air warning line, so the script did not estimate a lower bitrate.

An app without on-demand resources can be uploaded up to 4 GiB (4294967296 bytes). The measured app is under that limit. Apple's build page warns at 200 MB for over-the-air install: https://developer.apple.com/help/app-store-connect/manage-builds/view-builds-and-metadata. The script compares the uncompressed app with 200 MiB (209715200 bytes) and printed `under`. The on-demand resources size page is https://developer.apple.com/help/app-store-connect/reference/on-demand-resources-size-limits. The compressed download is smaller than the uncompressed `.app`.
