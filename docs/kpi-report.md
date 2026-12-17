# Hanzi final QA

Measured on 2026-12-16 with Xcode 27.3 and iOS 27.0. The coordinator ran the full check chain on `78559d5`, which includes variants, daily reminders, words, categories, and the exact-gloss fix for one-letter answers. The individual KPI commands and offline scan were repeated locally. The full suite predates the focused screenshot changes.

| KPI | Command | Exit code | Result | Measurement |
| --- | --- | ---: | --- | --- |
| K1 | `scripts/check.sh kpi-content` | 0 | Pass | 3,800 characters, 9,500 ranked words, 7,639 word cards. The verifier reported 151 characters with fewer than three available example words and 0 unresolved gloss references. |
| K2 | `scripts/check.sh kpi-coverage` | 0 | Pass | 99.58% of written characters (Jun Da) and 95.25% of spoken word tokens (SUBTLEX-CH), computed from the shipped database. |
| K3 | `scripts/check.sh kpi-fsrs` | 0 | Pass | 60 reference sequences, 12 tests, 0 failures. |
| K4 | `scripts/check.sh kpi-matching` | 0 | Pass | 200 labelled pairs with the shipped lexicon and embeddings disabled. Accuracy 90.50%, false rejects 2.00% (2/100), false accepts 1.67% (1/60), held-out accuracy 88.00% (44/50). |
| K5 | `scripts/check.sh full` | 0 | Pass | `EndToEndUITests.testCharacterDaySurvivesRelaunch` introduced, quizzed, and graded 10 characters and found all 10 in Learning after relaunch. The coordinator's current full run, `Test-Hanzi-2026.12.16_19-34-55-+0100.xcresult`, recorded 35 passed, 7 skipped, and 0 failed across the app and UI targets. |
| K6 | `scripts/check.sh offline` | 0 | Pass | 0 forbidden API files, 0 tracked `.p8` files, 0 tracked private key files. |
| K7 | `scripts/check.sh kpi-audio` | 0 | Fail on bundled coverage | The app contains all 11,266 expected files after omissions. Standard playback falls back to on-device synthesis for 169 keys. Another 87 keys have ASR-failed variant exceptions. The verifier counts 5,644/5,644 toneless passes (100.00%) among shipped generated clips in its aggregate. |
| K8 | `scripts/check.sh kpi-gloss` | 0 | Pass | 5,935 records across 13 shards, 0 failures and 0 warnings. The database has French and Spanish glosses and synonyms for all 3,800 characters and all 2,135 in-scope word cards, with 2,135 example sentences. |
| K9 | `scripts/check.sh kpi-variants` | 0 | Pass | 5 tests, 0 failures. |

This checkout includes the output of `tts-generate` (`eb8d010`). The aggregate excludes neutral syllables. Tone-level recognition passed on 4,979/5,644 counted generated clips (88.22%). The [failed audio key list](notes/ANT-2538.md#asr-failed-keys) covers all 249 rejected clips. The [audio manifest](../Content/audio_manifest.json) records each attempt and transcript.

| Generated audio category | Toneless recognition | Tone-level recognition | Rejected clips |
| --- | ---: | ---: | ---: |
| Syllables | 0/0 | 0/0 | 40, including 20 neutral keys |
| Neutral syllables | 17/17 | 17/17 | 20, already counted above |
| Words | 3,118/3,118 | 2,661/3,118 | 154 |
| Variants | 392/392 | 200/392 | 54 |
| Sentences | 2,134/2,134 | 2,118/2,134 | 1 |

Word omissions were 154/3,272 (4.71%), within the verifier's 5% allowance. The verifier also reports 2,504 documented southern word variants that the app omits from playback. The human recording audit passed 24/40 syllables and 39/40 words. Failed human-audit keys were `syl/ca4`, `syl/cao4`, `syl/ci3`, `syl/cu3`, `syl/du1`, `syl/fang3`, `syl/ge3`, `syl/gua4`, `syl/hao4`, `syl/huo2`, `syl/jiao4`, `syl/liu2`, `syl/nei3`, `syl/pa1`, `syl/ran2`, `syl/sheng3`, and `word/奶奶`.

| Categories KPI | Command | Exit code | Result | Measurement |
| --- | --- | ---: | --- | --- |
| categories-K1 | `scripts/check.sh kpi-categories` | 0 | Pass | 7,639/7,639 word cards assigned to one of 24 categories. Smallest category 54 cards. Ideas 373/7,639 (4.88%). |
| categories-K2 | `scripts/check.sh kpi-categories` | 0 | Pass | 629/700 first-pass blind labels agreed (89.86%). |
| categories-K3 | `scripts/check.sh full` | 0 | Pass | All 5 `CategoriesUITests` passed with 0 failures and 0 skips in the coordinator's current full run, `Test-Hanzi-2026.12.16_19-34-55-+0100.xcresult`. The suite verified all 24 categories, category-only study, relaunch persistence, translated names, and the daily limit. |

Both `FinalQAUITests` passed in the coordinator’s full run. The tests completed an unlocked word session and verified that “I already know this”, “I was right”, and “Flag this card” persisted across relaunches.

## Production gloss replay

Ran `bash docs/notes/ANT-2544/replay-production-glosses.sh` on macOS with `78559d5` (exit 0). The script uses the production `SessionEngine` answer path, the shipped lexicon, and every gloss on each matching item in `Content/content.sqlite`. It keeps each pair's original three-way label and uses the app's language detection. It prints each skipped pair and each disagreement.

| Matcher | Pairs found | Different verdicts |
| --- | ---: | ---: |
| Embeddings disabled | 189/200 | 32/189 (16.93%) |
| System embeddings enabled | 189/200 | 32/189 (16.93%) |

The same 32 pairs differed in both runs. The 11 pairs skipped refer to 冰冷 (six pairs) and 铅笔 (five pairs), which are absent from the shipped deck.

## Keyboard pass and defects

Completed a manual study day on iPhone 18 Pro in light appearance. Set the character allotment to one, studied 的, then raised it to three to study 我 and 是. Used Return to start, advance, focus the answer fields, submit, and dismiss the session. Used 4 to grade Easy. After Characters, opened the unlocked 是的 word session from Today, closed its quiz with Escape, resumed with Return, and completed it with `shi4 de5` and `yes`. Today showed zero due reviews and zero new cards in both decks, a one-day streak, and “Done for today”.

- Character card back → study 我 → enter `wo3` and `I` → press Return. The worktree graded the primary English gloss `I` wrong. The screenshot candidate includes `16bddec`, and its one-letter exact-gloss regression test passed. [Simulator capture](notes/ANT-2544/iPhone-18-Pro-light-manual-wo-verdict.png)
- Today → complete the character allotment → grade the final new word Good → close on its retry prompt. The coordinator reported “Done for today” with no way to resume the pending word from that screen. The regression test now verifies that Start remains available with both word counts at zero.
- Settings → open the study settings on the worktree build. The daily reminder controls were absent. The screenshot candidate includes the reminder changes from ANT-2542.
- Today → cold-launch with daily reminders disabled. In the previous candidate, the screen stayed on “Loading Today…” while the main thread waited for `UNUserNotificationCenter.removePendingNotificationRequests(withIdentifiers:)`. The current scheduler removes requests off the main actor. The current build rendered the Today summary in all eight capture configurations.

See the [owner screenshot set](screenshots/index.md) for the recorded device and appearance matrix.
