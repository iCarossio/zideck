#!/usr/bin/env bash
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/check.sh"

export_screenshots() {
    local result="$1" destination="$2" attachments="${1%.xcresult}-attachments"
    timeout -k 5s 60s xcrun xcresulttool export attachments \
        --path "$result" --output-path "$attachments" --filter '*.png'
    /usr/bin/python3 - "$attachments" "$destination" <<'PY'
import json
from pathlib import Path
import re
import shutil
import sys

attachments, destination = map(Path, sys.argv[1:])
manifest = json.loads((attachments / "manifest.json").read_text())
screenshots = {}
for test in manifest:
    scope = Path(*(re.sub(r"[^\w-]+", "-", component).strip("-")
                   for component in test["testIdentifier"].split("/")))
    for attachment in test["attachments"]:
        source = attachments / attachment["exportedFileName"]
        if source.suffix.lower() != ".png" or attachment["isAssociatedWithFailure"]:
            continue
        name = Path(attachment["suggestedHumanReadableName"]).stem
        # Xcode appends an occurrence index and may append a UUID.
        name = re.sub(r"_\d+(?:_[0-9a-fA-F-]{36})?$", "", name)
        name = re.sub(r"[^\w-]+", "-", name).strip("-")
        path = scope / f"{name}.png"
        if not name or path in screenshots:
            sys.exit(f"Screenshot names must be distinct within a test: {path}")
        screenshots[path] = source

if not screenshots:
    sys.exit(f"No screenshots exported from {attachments}")
destination.mkdir(parents=True, exist_ok=True)
for path in destination.rglob("*.png"):
    path.unlink()
for path, source in screenshots.items():
    target = destination / path
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source, target)
PY
}

capture() {
    local device="$1" appearance="$2" size="$3" suffix="${4:-}"
    local name="${device// /-}-$appearance$suffix"
    local result="$RESULTS/$name.xcresult"
    local status=0
    echo "screenshots: capture $name"
    timeout -k 5s 30s xcrun simctl ui "$SIMULATOR_ID" appearance "$appearance"
    timeout -k 5s 30s xcrun simctl ui "$SIMULATOR_ID" content_size "$size"
    run_simulator_tests "${CAPTURE_TESTS[@]}" -resultBundlePath "$result" || status=$?
    export_screenshots "$result" "build/screenshots/$name"
    return "$status"
}

capture_device() (
    local device="$1" selector="$2" devices
    devices="$(timeout -k 5s 30s xcrun simctl list devices available -j)"
    SIMULATOR_ID="$(/usr/bin/python3 -c '
import json
import sys

selector, model = sys.argv[1:]
device_type = "com.apple.CoreSimulator.SimDeviceType." + model.replace(" ", "-")
matches = [device for runtime, entries in json.load(sys.stdin)["devices"].items()
           if ".iOS-" in runtime for device in entries
           if selector in (device["name"], device["udid"])
           and device["deviceTypeIdentifier"] == device_type]
if len(matches) != 1:
    sys.exit(f"Expected one existing {model} simulator matching {selector!r}; found {len(matches)}")
device = matches[0]
name, udid = device["name"], device["udid"]
if device["state"] != "Shutdown":
    sys.exit(f"{name} ({udid}) must be shut down before capture")
print(udid)
' "$selector" "$device" <<< "$devices")"
    echo "screenshots: boot $device ($SIMULATOR_ID)"
    timeout -k 5s 30s xcrun simctl boot "$SIMULATOR_ID"
    trap 'timeout -k 5s 30s xcrun simctl status_bar "$SIMULATOR_ID" clear >/dev/null 2>&1 || true
          timeout -k 5s 30s xcrun simctl shutdown "$SIMULATOR_ID"' EXIT
    timeout -k 5s 120s xcrun simctl bootstatus "$SIMULATOR_ID"
    timeout -k 5s 30s xcrun simctl status_bar "$SIMULATOR_ID" override \
        --time '9:41' --dataNetwork wifi --wifiMode active --wifiBars 3 \
        --cellularMode active --cellularBars 4 --batteryState discharging --batteryLevel 100
    capture "$device" light large
    capture "$device" dark large
    capture "$device" light extra-extra-large -xxl
    capture "$device" dark extra-extra-large -xxl
)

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

echo "screenshots: generate Xcode project"
timeout -k 5s 60s xcodegen generate
RESULTS="$(mktemp -d "$ROOT_DIR/build/screenshot-results.XXXXXX")"
echo "screenshots: result bundles in $RESULTS"
capture_device "iPhone 18 Pro" "${HANZI_SCREENSHOT_18_PRO:-iPhone 18 Pro}"
capture_device "iPhone 17e" "${HANZI_SCREENSHOT_17E:-iPhone 17e}"
