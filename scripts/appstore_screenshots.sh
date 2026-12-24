#!/usr/bin/env bash
set -euo pipefail

CALLER_DIR="$PWD"
source "$(dirname "${BASH_SOURCE[0]}")/check.sh"

usage() {
    echo "Usage: scripts/appstore_screenshots.sh" >&2
    echo "Composes the six 6.9-inch App Store screenshots (1320x2868 RGB) from" >&2
    echo "ScreenshotUITests/testCaptureV2 into HANZI_APPSTORE_SHOTS." >&2
    echo "Env: HANZI_SCREENSHOT_PRO_MAX (dedicated simulator name or UDID;" >&2
    echo "       default '<worktree>-iPhone-18-Pro-Max')," >&2
    echo "     HANZI_APPSTORE_SHOTS (output dir; default build/appstore-screenshots/)" >&2
}

if [[ $# -gt 0 ]]; then
    case "$1" in
        -h|--help) usage; exit 0 ;;
        *) usage; exit 2 ;;
    esac
fi

select_pro_max() {
    local selector="$1" devices
    devices="$(timeout -k 5s 30s xcrun simctl list devices available -j)"
    /usr/bin/python3 -c '
import json
import re
import sys

selector = sys.argv[1]
device_type = "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro-Max"
all_ios = [
    device
    for runtime, entries in json.load(sys.stdin)["devices"].items()
    if ".iOS-" in runtime
    for device in entries
]
matches = [device for device in all_ios if selector in (device["name"], device["udid"])]
if len(matches) > 1:
    sys.exit(f"Multiple iOS simulators match {selector!r}; pass a UDID in HANZI_SCREENSHOT_PRO_MAX")
if matches:
    device = matches[0]
    name, udid, state = device["name"], device["udid"], device["state"]
    if device["deviceTypeIdentifier"] != device_type:
        sys.exit(f"{name} ({udid}) is not an iPhone 18 Pro Max")
    if state != "Shutdown":
        sys.exit(
            f"{name} ({udid}) is already in use ({state}); shut it down or pass a dedicated "
            "iPhone 18 Pro Max in HANZI_SCREENSHOT_PRO_MAX"
        )
    print(udid)
elif re.fullmatch(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}", selector):
    sys.exit(f"No available iPhone 18 Pro Max simulator with UDID {selector}")
' "$selector" <<< "$devices"
}

disable_hardware_keyboard() {
    local udid="$1"
    # testCaptureV2 types an answer, so it needs the on-screen software keyboard.
    # Scope the override to this capture device's DevicePreferences entry only.
    /usr/bin/python3 - "$udid" <<'PY'
import pathlib
import plistlib
import subprocess
import sys
import xml.etree.ElementTree as ET

udid = sys.argv[1]
exported = subprocess.run(
    ["defaults", "export", "com.apple.iphonesimulator", "-"],
    check=False,
    capture_output=True,
)
prefs = plistlib.loads(exported.stdout) if exported.returncode == 0 and exported.stdout else {}
device_prefs = prefs.get("DevicePreferences")
existing = device_prefs.get(udid) if isinstance(device_prefs, dict) else None
entry = dict(existing) if isinstance(existing, dict) else {}
entry["ConnectHardwareKeyboard"] = False
root = ET.fromstring(plistlib.dumps(entry, fmt=plistlib.FMT_XML))
entry_xml = ET.tostring(root[0], encoding="unicode")
subprocess.run(
    [
        "defaults",
        "write",
        "com.apple.iphonesimulator",
        "DevicePreferences",
        "-dict-add",
        udid,
        entry_xml,
    ],
    check=True,
)

# Keep iOS from minimizing the software keyboard off-screen when a virtual
# hardware keyboard has been seen on this simulator.
sim_prefs = pathlib.Path.home() / "Library/Developer/CoreSimulator/Devices" / udid / "data/Library/Preferences"
if sim_prefs.is_dir():
    for filename, updates in (
        (
            "com.apple.keyboard.preferences.plist",
            {"AutomaticMinimizationEnabled": False, "HardwareKeyboardLastSeen": False},
        ),
        (
            "com.apple.Preferences.plist",
            {"AutomaticMinimizationEnabled": False, "DidShowContinuousPathIntroduction": True},
        ),
    ):
        path = sim_prefs / filename
        data = plistlib.loads(path.read_bytes()) if path.is_file() else {}
        data.update(updates)
        path.write_bytes(plistlib.dumps(data, fmt=plistlib.FMT_BINARY))
PY
}

configure_booted_keyboard() {
    local udid="$1"
    timeout -k 5s 30s xcrun simctl spawn "$udid" defaults write com.apple.keyboard.preferences AutomaticMinimizationEnabled -bool false
    timeout -k 5s 30s xcrun simctl spawn "$udid" defaults write com.apple.keyboard.preferences HardwareKeyboardLastSeen -bool false
    timeout -k 5s 30s xcrun simctl spawn "$udid" defaults write com.apple.Preferences AutomaticMinimizationEnabled -bool false
    timeout -k 5s 30s xcrun simctl spawn "$udid" defaults write com.apple.Preferences DidShowContinuousPathIntroduction -bool true
}

if [[ -n "${HANZI_APPSTORE_SHOTS:-}" ]]; then
    if [[ "$HANZI_APPSTORE_SHOTS" = /* ]]; then
        OUTPUT_DIR="$HANZI_APPSTORE_SHOTS"
    else
        OUTPUT_DIR="$CALLER_DIR/$HANZI_APPSTORE_SHOTS"
    fi
else
    OUTPUT_DIR="$ROOT_DIR/build/appstore-screenshots"
fi
CAPTIONS="$ROOT_DIR/docs/appstore/screenshots/captions.txt"

DEFAULT_SELECTOR="$(basename "$ROOT_DIR")-iPhone-18-Pro-Max"
SELECTOR="${HANZI_SCREENSHOT_PRO_MAX:-$DEFAULT_SELECTOR}"
PRO_MAX="$(select_pro_max "$SELECTOR")"
if [[ -z "$PRO_MAX" ]]; then
    echo "appstore_screenshots: create $SELECTOR (iPhone 18 Pro Max)"
    PRO_MAX="$(timeout -k 5s 30s xcrun simctl create "$SELECTOR" "iPhone 18 Pro Max")"
fi

disable_hardware_keyboard "$PRO_MAX"

cleanup() {
    timeout -k 5s 30s xcrun simctl status_bar "$PRO_MAX" clear >/dev/null 2>&1 || true
    timeout -k 5s 30s xcrun simctl shutdown "$PRO_MAX" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "appstore_screenshots: boot $SELECTOR ($PRO_MAX)"
timeout -k 5s 30s xcrun simctl boot "$PRO_MAX"
timeout -k 5s 120s xcrun simctl bootstatus "$PRO_MAX"

configure_booted_keyboard "$PRO_MAX"
timeout -k 5s 30s xcrun simctl ui "$PRO_MAX" appearance light
timeout -k 5s 30s xcrun simctl ui "$PRO_MAX" content_size large
timeout -k 5s 30s xcrun simctl status_bar "$PRO_MAX" override \
    --time '9:41' --dataNetwork wifi --wifiMode active --wifiBars 3 \
    --cellularMode active --cellularBars 4 --batteryState discharging --batteryLevel 100

echo "appstore_screenshots: generate Xcode project"
timeout -k 5s 60s xcodegen generate
mkdir -p "$ROOT_DIR/build"
RESULTS="$(mktemp -d "$ROOT_DIR/build/appstore-screenshot-results.XXXXXX")"
ATTACHMENTS="$RESULTS/attachments"

SIMULATOR_ID="$PRO_MAX"
status=0
run_simulator_tests -only-testing:HanziUITests/ScreenshotUITests/testCaptureV2 \
    -resultBundlePath "$RESULTS/run.xcresult" || status=$?
if [[ "$status" -ne 0 ]]; then
    echo "appstore_screenshots: capture failed (exit $status)" >&2
    exit "$status"
fi

echo "appstore_screenshots: export attachments"
timeout -k 5s 60s xcrun xcresulttool export attachments \
    --path "$RESULTS/run.xcresult" --output-path "$ATTACHMENTS"

echo "appstore_screenshots: compose into $OUTPUT_DIR"
(cd "$ROOT_DIR/tools" && uv run python -m hanzi_tools.store_shots \
    --attachments "$ATTACHMENTS" \
    --captions "$CAPTIONS" \
    --output "$OUTPUT_DIR")

echo "appstore_screenshots: wrote 6 screenshots and manifest.sha256 to $OUTPUT_DIR"
