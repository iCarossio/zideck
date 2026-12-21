# Release

Ship a TestFlight build of Hanzi for the Escape Technologies team `RV5QWCVRL2`, bundle id `tech.escape.hanzi`. Signing is automatic. `scripts/testflight.sh` is the only entry point. This document describes the commands. The signed archive, the upload, and distribution belong to `testflight-upload` and run only after H1 and H2 exist.

## What the owner provides

H1 and H2 in `PLAN.md` are deferred. Both hold back `testflight-upload`.

H1 is an App Store Connect API key for the Escape team, role App Manager: the key id, the issuer id, and the `.p8` file. Save the file as `~/.appstoreconnect/private_keys/AuthKey_<KEYID>.p8`. Export `ASC_KEY_ID` and `ASC_ISSUER_ID` in the shell that runs the script. The script reads the key from that path and passes the path to Apple's tools. It does not copy the key, echo it, or write it into a log.

H2 is the bundle id on the Escape team, then the app record, then the owner's App Store Connect address. H2 is done (D-46). `tech.escape.hanzi` is registered in Certificates, Identifiers & Profiles. The app record exists with Apple ID 6848185216 and that bundle id. Every release uses this record. Do not create another app record. Set `ASC_OWNER_EMAIL` to Antoine's App Store Connect user. The script uses the address only to find that one user. It never prints, logs, or commits the address.

Every release uses the existing app record, Apple ID 6848185216. Use the key (H1) with that record.

## App name

The owner approved **Zideck** as the app's public name. The build shows Zideck on the Home Screen (`CFBundleDisplayName` in `project.yml`), in reminders, and in the in-app text. The suggested backup filename is `Zideck Progress.json`. Import accepts any valid backup whatever its filename, including `Hanzi Progress.json` from earlier builds.

The rename keeps everything that identifies the app and its data. The bundle id stays `tech.escape.hanzi` and the app record stays Apple ID 6848185216. The scheme, product name, module and on-disk paths stay `Hanzi`, so an update keeps the learner's progress and earlier backups.

The existing app record (Apple ID 6848185216, bundle id `tech.escape.hanzi`) still has the store name "Hanzi – Learn Chinese". The approved listing name is Zideck. A public search of the App Store does not show whether Zideck is available as a listing name. The release owner checks that availability in this record's App Information on App Store Connect, then changes its name to Zideck. Do not create a new app record for the rename. Nothing in this repository writes to App Store Connect to rename the app.

## Can the API create an app record?

No. Apple's App Store Connect API page for Apps says: "Don't use this API to create new apps; instead, create new apps on the App Store Connect website."

https://developer.apple.com/documentation/appstoreconnectapi/apps

No app record needs to be created. The release uses the existing record, Apple ID 6848185216, bundle id `tech.escape.hanzi`.

## Version and build number

`VERSION` is the marketing version. It defaults to `0.1.0`. `BUILD_NUMBER` is the build number. For `archive`, it defaults to `git rev-list --count HEAD` when the environment has not set it. `project.yml` keeps a project default of `1` so ordinary `xcodegen generate` builds stay stable. The archive passes `VERSION`, `BUILD_NUMBER`, `MARKETING_VERSION`, and `CURRENT_PROJECT_VERSION` to `xcodebuild`. `scripts/ExportOptions.plist` sets `manageAppVersionAndBuildNumber` to false, so App Store Connect does not replace those numbers.

## Commands

`scripts/testflight.sh archive --dry-run`

Builds audio with `scripts/build_audio.sh`, runs `xcodegen generate`, and archives with `xcodebuild archive -scheme Hanzi -destination generic/platform=iOS` into `build/Hanzi.xcarchive`. The configuration is Release. `CODE_SIGNING_ALLOWED` is `NO`. The dry-run does not look up `ASC_KEY_ID`, `ASC_ISSUER_ID`, or `ASC_OWNER_EMAIL`. It does not pass `-allowProvisioningUpdates` or an authentication key. It does not export an IPA and it does not call App Store Connect. It then checks the archived `.app`: Audio holds real files, the bundled `sources` folder matches `Content/sources` byte for byte, and the bundle contains no Jun Da file, no SUBTLEX-CH file, no private key, no `.p8`, and no `tools/.cache` content. A `Content/sources` file with `shipped: true` and `non_commercial: true` fails the check. The command prints the measured size.

`scripts/testflight.sh archive`

Same archive, signed by team `RV5QWCVRL2`. Requires `ASC_KEY_ID` and `ASC_ISSUER_ID`. The key path is an argument to `xcodebuild` only. After the archive, the script copies `scripts/ExportOptions.plist`, sets `destination` to `export` on that copy, and runs `xcodebuild -exportArchive` into `build/export`. It checks that the IPA team is `RV5QWCVRL2`, that the bundle id matches `project.yml`, and that a provisioning profile is present. It writes `build/release.json` with `bundleId`, `version`, and `buildNumber` read from the archived app. Do not run this until H1 is in place. This ticket did not run it.

`scripts/testflight.sh upload`

Requires `build/release.json` from the signed archive. Exports that archive again with the committed plist (`method` `app-store-connect`, `destination` `upload`, `signingStyle` `automatic`, team `RV5QWCVRL2`) and uploads that exact build. It does not upload "the latest" build.

`scripts/testflight.sh auth`

Read-only. Lists the team's apps. Reports whether `tech.escape.hanzi` is registered as a bundle id and whether an app record exists. Resolves exactly one user from `ASC_OWNER_EMAIL` and checks that the user can be an internal tester and can see the app. Internal-tester roles accepted by the check are `ACCOUNT_HOLDER`, `ADMIN`, `APP_MANAGER`, `DEVELOPER`, and `MARKETING`. `allAppsVisible` counts as access to this app. The command changes nothing.

`scripts/testflight.sh distribute`

Uses the build named in `build/release.json`. Finds the internal group named Owner, or creates it. Resolves the owner's beta tester with `GET /v1/betaTesters?filter[email]` for `ASC_OWNER_EMAIL` ([Beta Testers](https://developer.apple.com/documentation/appstoreconnectapi/beta-testers)). That address is not printed. When no beta tester exists, the script creates one with `POST /v1/betaTesters`, using the first and last name on the App Store Connect user, and assigns only the Owner group. A beta tester must be assigned to a group, a build, or an app when created. Membership checks and the group relationship use that beta tester id. They do not use the id from `/v1/users`. The script adds the tester when that id is not already in the group, then reads the membership back. It assigns that exact build when it is not already assigned. A `409` on the group, the tester, the membership, or the assignment is treated as already present, then the script reads the current record back. The build must be in processing state `VALID`.

`scripts/testflight.sh status`

Prints the processing state of the build in `build/release.json`. It matches `CFBundleVersion` and the marketing version. It does not report the latest build on the app. `status --wait` polls for up to 60 minutes.

## Credentials and writes

There is no `set -x`. A signed token stays in memory and is never printed. API errors print only `HTTP` and the status code, after the email, key id, issuer id, and key path are redacted.

Every Apple write is appended, redacted, to `build/release-mutations.log`. The script refuses any write other than these:

- signing resources for this bundle id
- the Hanzi upload
- the internal group Owner
- the owner's beta tester, created only for the address in `ASC_OWNER_EMAIL` and only in the Owner group
- the owner's membership in that group
- the assignment of the `build/release.json` build to that group

## Bundle size

Measured on the unsigned dry-run archive. That run recorded marketing version `0.1.0` and build `78` (`git rev-list --count HEAD` at the time). The build number changes when the commit count changes. `testflight-upload` (ANT-2545) measures the signed archive. Audio bytes count every bundled `.mp3` and `.m4a` file. A word key in `generated`, or any word key whose `entries` source is not `audio-cmn`, counts as a generated word. Other `word/` files count as recorded words.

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

The planning estimate was 125 to 135 MB. This archive is 143825196 bytes, under the 200 MiB over-the-air warning line, so the script did not estimate a lower bitrate.

An app without on-demand resources can be uploaded up to 4 GiB (4294967296 bytes). The measured app is under that limit. Apple's build page warns at 200 MB for over-the-air install: https://developer.apple.com/help/app-store-connect/manage-builds/view-builds-and-metadata. The script compares the uncompressed app with 200 MiB (209715200 bytes) and printed `under`. The on-demand resources size page is https://developer.apple.com/help/app-store-connect/reference/on-demand-resources-size-limits. The compressed download is smaller than the uncompressed `.app`.
