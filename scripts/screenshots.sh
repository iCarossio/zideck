#!/usr/bin/env bash
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/check.sh"

export_screenshots() {
    local result="$1" destination="$2" attachments="${1%.xcresult}-attachments"
    timeout -k 5s 60s xcrun xcresulttool export attachments \
        --path "$result" --output-path "$attachments" || return "$?"
    /usr/bin/python3 - "$attachments" "$destination" "$CAPTURE_SET" <<'PY'
import json
from pathlib import Path
import re
import shutil
import sys

attachments, destination = map(Path, sys.argv[1:3])
capture_set = sys.argv[3]
manifest = json.loads((attachments / "manifest.json").read_text())
screenshots = {}
for test in manifest:
    scope = Path(*(re.sub(r"[^\w-]+", "-", component).strip("-")
                   for component in test["testIdentifier"].split("/")))
    for attachment in test["attachments"]:
        source = attachments / attachment["exportedFileName"]
        suffix = source.suffix.lower()
        if suffix not in (".png", ".txt") or attachment["isAssociatedWithFailure"]:
            continue
        name = Path(attachment["suggestedHumanReadableName"]).stem
        # Xcode appends an occurrence index and may append a UUID.
        name = re.sub(r"_\d+(?:_[0-9a-fA-F-]{36})?$", "", name)
        name = re.sub(r"[^\w-]+", "-", name).strip("-")
        path = scope / f"{name}{suffix}"
        if not name or path in screenshots:
            sys.exit(f"Screenshot names must be distinct within a test: {path}")
        screenshots[path] = source

image_names = {path.stem for path in screenshots if path.suffix == ".png"}
if not image_names:
    sys.exit(f"No screenshots exported from {attachments}")
if capture_set == "v2":
    required = {
        "today", "today-words-at-zero", "characters", "words", "settings", "card-front-typing",
        "word-back-closed", "word-back-open", "flip-front", "flip-back",
        "character-popover", "flip-back-expanded", "character-retry-front", "character-retry-back",
        "character-detail-common-words", "common-word-details", "next-ready-after-again-on-retry",
        "flip-only-retry-pending", "flip-only-retry-answer", "flip-retry-complete",
        "word-flip-front", "word-flip-back",
        "settings-page-2", "layout-closed-1", "layout-open-1", "layout-languages",
        "layout-attributions", "export", "import-confirmation", "voice-none", "voice-on",
        "voice-speakers", "voice-off",
    }
    missing = required - image_names
    if missing:
        sys.exit(f"Missing v2 screenshots from {attachments}: {', '.join(sorted(missing))}")
destination.mkdir(parents=True, exist_ok=True)
for suffix in ("*.png", "*.txt"):
    for path in destination.rglob(suffix):
        path.unlink()
for path, source in screenshots.items():
    target = destination / path
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source, target)
PY
}

capture() {
    local device="$1" appearance="$2" size="$3"
    local name="${device// /-}-$appearance"
    local content_size=large
    if [[ "$size" == xxl ]]; then
        name="$name-xxl"
        content_size=extra-extra-large
    fi
    local result="$RESULTS/$name.xcresult"
    local status=0
    echo "screenshots: capture $name"
    timeout -k 5s 30s xcrun simctl ui "$SIMULATOR_ID" appearance "$appearance" || return "$?"
    timeout -k 5s 30s xcrun simctl ui "$SIMULATOR_ID" content_size "$content_size" || return "$?"
    run_simulator_tests "${CAPTURE_TESTS[@]}" -resultBundlePath "$result" || status=$?
    if [[ "$CAPTURE_SET" == v2 && "$status" -ne 0 ]]; then
        return "$status"
    fi
    export_screenshots "$result" "$SCREENSHOTS/$name" || return "$?"
    return "$status"
}

select_simulator() {
    local device="$1" selector="$2" devices
    devices="$(timeout -k 5s 30s xcrun simctl list devices available -j)"
    /usr/bin/python3 -c '
import json
import sys

selector, model, worktree = sys.argv[1:]
device_type = "com.apple.CoreSimulator.SimDeviceType." + model.replace(" ", "-")
devices = [device for runtime, entries in json.load(sys.stdin)["devices"].items()
           if ".iOS-" in runtime for device in entries
           if device["deviceTypeIdentifier"] == device_type]
if not selector:
    # Prefer a dedicated worktree capture device when one has been provisioned.
    dedicated = worktree + "-" + model.replace(" ", "-")
    selector = dedicated if any(device["name"] == dedicated for device in devices) else model
matches = [device for device in devices if selector in (device["name"], device["udid"])]
if len(matches) != 1:
    sys.exit(f"Expected one existing {model} simulator matching {selector!r}; found {len(matches)}")
device = matches[0]
name, udid = device["name"], device["udid"]
if device["state"] != "Shutdown":
    sys.exit(f"{name} ({udid}) must be shut down before capture")
print(udid)
' "$selector" "$device" "$(basename "$ROOT_DIR")" <<< "$devices"
}

capture_device() (
    local device="$1" SIMULATOR_ID="$2" appearance size status=0
    echo "screenshots: boot $device ($SIMULATOR_ID)"
    timeout -k 5s 30s xcrun simctl boot "$SIMULATOR_ID" || exit "$?"
    trap 'timeout -k 5s 30s xcrun simctl status_bar "$SIMULATOR_ID" clear >/dev/null 2>&1 || true
          timeout -k 5s 30s xcrun simctl shutdown "$SIMULATOR_ID" || exit "$?"' EXIT
    timeout -k 5s 120s xcrun simctl bootstatus "$SIMULATOR_ID" || exit "$?"
    timeout -k 5s 30s xcrun simctl status_bar "$SIMULATOR_ID" override \
        --time '9:41' --dataNetwork wifi --wifiMode active --wifiBars 3 \
        --cellularMode active --cellularBars 4 --batteryState discharging --batteryLevel 100 || exit "$?"
    for size in default xxl; do
        [[ -z "$CAPTURE_SIZE" || "$size" == "$CAPTURE_SIZE" ]] || continue
        for appearance in light dark; do
            [[ -z "$CAPTURE_APPEARANCE" || "$appearance" == "$CAPTURE_APPEARANCE" ]] || continue
            capture "$device" "$appearance" "$size" || status=$?
        done
    done
    exit "$status"
)

usage() {
    echo "Usage: scripts/screenshots.sh [--set v2|legacy] [--device 'iPhone 18 Pro'|'iPhone 17e'] [--appearance light|dark] [--size default|xxl]" >&2
    echo "For v2, turn off Simulator > I/O > Keyboard > Connect Hardware Keyboard on each selected capture device." >&2
}

CAPTURE_SET=v2
CAPTURE_DEVICE=
CAPTURE_APPEARANCE=
CAPTURE_SIZE=
while [[ $# -gt 0 ]]; do
    case "${1}:${2:-}" in
        --set:v2|--set:legacy) CAPTURE_SET="$2" ;;
        --device:'iPhone 18 Pro'|--device:'iPhone 17e') CAPTURE_DEVICE="$2" ;;
        --appearance:light|--appearance:dark) CAPTURE_APPEARANCE="$2" ;;
        --size:default|--size:xxl) CAPTURE_SIZE="$2" ;;
        *) usage; exit 2 ;;
    esac
    shift 2
done

CAPTURE_TESTS=(
    -only-testing:HanziUITests/SmokeUITests/testTabsShowBundledCounts
    -only-testing:HanziUITests/TodayUITests/testResumesWordRetryBeforeItIsDue
    -only-testing:HanziUITests/SessionUITests/testEmptyWordSession
    -only-testing:HanziUITests/CharactersUITests/testSeededGridAndSearch
    -only-testing:HanziUITests/WordsUITests/testSeededWordLayoutsAndSession
    -only-testing:HanziUITests/FinalQAUITests/testCompletesUnlockedWordSession
    -only-testing:HanziUITests/WordsUITests/testSevenCharacterWordAndSentenceInThreeLanguages
    -only-testing:HanziUITests/VariantsUITests/testCharacterBackAndIntroduction
    -only-testing:HanziUITests/CategoriesUITests/testDailyLimitDisablesCategoryStudy
    -only-testing:HanziUITests/AudioBundleUITests/testRecordedAndUnresolvedSyllables
)

SCREENSHOTS=build/screenshots
if [[ "$CAPTURE_SET" == v2 ]]; then
    echo "screenshots: v2 requires the on-screen software keyboard. Turn off Simulator > I/O > Keyboard > Connect Hardware Keyboard on the selected capture devices."
    CAPTURE_TESTS=(
        -only-testing:HanziUITests/ScreenshotUITests
        -only-testing:HanziUITests/SettingsUITests/testCaptureSettingsLayout
        -only-testing:HanziUITests/SettingsUITests/testCaptureImportConfirmation
        -only-testing:HanziUITests/SettingsUITests/testReminderShowsTimePickerOrDenialGuidance
        -only-testing:HanziUITests/AudioBundleUITests/testCaptureVoiceSettings
    )
    # Xcode passes TEST_RUNNER_ variables to the test runner without the prefix.
    export TEST_RUNNER_HANZI_CAPTURE_SETTINGS=1
    SCREENSHOTS="$SCREENSHOTS/v2"
fi

PRO_SIMULATOR=
IPHONE_17E_SIMULATOR=
if [[ "$CAPTURE_DEVICE" != "iPhone 17e" ]]; then
    PRO_SIMULATOR="$(select_simulator "iPhone 18 Pro" "${HANZI_SCREENSHOT_18_PRO:-}")"
fi
if [[ "$CAPTURE_DEVICE" != "iPhone 18 Pro" ]]; then
    IPHONE_17E_SIMULATOR="$(select_simulator "iPhone 17e" "${HANZI_SCREENSHOT_17E:-}")"
fi

echo "screenshots: generate Xcode project"
timeout -k 5s 60s xcodegen generate
mkdir -p "$ROOT_DIR/build"
RESULTS="$(mktemp -d "$ROOT_DIR/build/screenshot-results.XXXXXX")"
echo "screenshots: result bundles in $RESULTS"
status=0
if [[ -n "$PRO_SIMULATOR" ]]; then
    capture_device "iPhone 18 Pro" "$PRO_SIMULATOR" || status=$?
fi
if [[ -n "$IPHONE_17E_SIMULATOR" ]]; then
    if [[ -n "$PRO_SIMULATOR" ]]; then
        select_simulator "iPhone 18 Pro" "$PRO_SIMULATOR" >/dev/null
    fi
    capture_device "iPhone 17e" "$IPHONE_17E_SIMULATOR" || status=$?
fi
exit "$status"
