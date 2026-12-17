#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

usage() {
    cat >&2 <<'EOF'
Usage: scripts/check.sh <mode>

Modes:
  tools           Run Python tools tests (cd tools && uv run pytest -q)
  kit             Run HanziKit Swift tests (skipped until HanziKit/Package.swift exists)
  fast            Run tools and kit
  full            Run fast and the Hanzi simulator tests (optional HANZI_SIMULATOR_ID)
  kpi-content     Run K1 content verification (hanzi_tools.verify_content)
  kpi-coverage    Run K2 coverage verification (hanzi_tools.coverage)
  kpi-gloss       Run K8 gloss verification (hanzi_tools.verify_gloss)
  kpi-audio       Build Hanzi for the simulator and verify K7 audio
  kpi-categories  Run categories verification (hanzi_tools.verify_categories)
  kpi-fsrs        Run K3 FSRS Swift tests (--filter FSRS)
  kpi-matching    Run K4 matching Swift tests (--filter Matching)
  kpi-variants    Run K9 variant Swift tests (--filter Variant)
  offline         Fail if app code uses a network API, or git tracks a .p8 or private key
EOF
}

run_python_kpi() {
    local kpi_name="$1"
    local module_name="$2"
    if (cd "$ROOT_DIR/tools" && uv run python -m "$module_name"); then
        echo "KPI ${kpi_name}: PASS"
        return 0
    else
        echo "KPI ${kpi_name}: FAIL"
        return 1
    fi
}

run_swift_kpi() {
    local kpi_name="$1"
    local filter_name="$2"
    local count_unit="${3:-}"
    local count_op="${4:-}"
    local count_target="${5:-}"

    if [[ ! -f "$ROOT_DIR/HanziKit/Package.swift" ]]; then
        echo "HanziKit/Package.swift does not exist yet." >&2
        echo "KPI ${kpi_name}: FAIL"
        return 1
    fi

    local output=""
    local status=0
    set +e
    output="$(swift test --package-path "$ROOT_DIR/HanziKit" --filter "$filter_name" 2>&1)"
    status=$?
    set -e

    printf '%s\n' "$output"

    if [[ "$status" -ne 0 ]]; then
        echo "KPI ${kpi_name}: FAIL"
        return 1
    fi

    local clean_output=""
    clean_output="$(printf '%s\n' "$output" | tr -d '\r')"

    if printf '%s\n' "$clean_output" | grep -Eq '(Executed [0-9]+ tests?, with [1-9][0-9]* failures?|Test run with [0-9]+ tests?( in [0-9]+ suites?)? failed)'; then
        echo "Swift test filter '${filter_name}' reported test failures." >&2
        echo "KPI ${kpi_name}: FAIL"
        return 1
    fi

    if ! printf '%s\n' "$clean_output" | grep -Eq '(Executed [1-9][0-9]* tests?, with 0 failures?|Test run with [1-9][0-9]* tests?( in [0-9]+ suites?)? passed)'; then
        echo "Swift test filter '${filter_name}' executed zero tests." >&2
        echo "KPI ${kpi_name}: FAIL"
        return 1
    fi

    if [[ -n "$count_unit" ]]; then
        local count_lines=""
        count_lines="$(printf '%s\n' "$clean_output" | grep -E "^KPI_COUNT ${kpi_name} ${count_unit}=[0-9]+$" || true)"
        if [[ -z "$count_lines" ]]; then
            echo "KPI '${kpi_name}' did not report required count ('KPI_COUNT ${kpi_name} ${count_unit}=<N>')." >&2
            echo "KPI ${kpi_name}: FAIL"
            return 1
        fi

        local line_count=0
        line_count="$(printf '%s\n' "$count_lines" | wc -l | tr -d ' ')"
        if [[ "$line_count" -ne 1 ]]; then
            echo "KPI '${kpi_name}' reported ${line_count} '${count_unit}' count lines; expected exactly 1." >&2
            echo "KPI ${kpi_name}: FAIL"
            return 1
        fi

        local actual_count="${count_lines##*=}"
        local actual_num=$((10#$actual_count))
        local target_num=$((10#$count_target))
        case "$count_op" in
            ge)
                if [[ "$actual_num" -lt "$target_num" ]]; then
                    echo "KPI '${kpi_name}' executed ${actual_num} ${count_unit}; expected >= ${target_num}." >&2
                    echo "KPI ${kpi_name}: FAIL"
                    return 1
                fi
                ;;
            eq)
                if [[ "$actual_num" -ne "$target_num" ]]; then
                    echo "KPI '${kpi_name}' executed ${actual_num} ${count_unit}; expected == ${target_num}." >&2
                    echo "KPI ${kpi_name}: FAIL"
                    return 1
                fi
                ;;
            *)
                echo "Invalid count operator '${count_op}' for KPI '${kpi_name}'." >&2
                echo "KPI ${kpi_name}: FAIL"
                return 1
                ;;
        esac
    fi

    echo "KPI ${kpi_name}: PASS"
    return 0
}

mode_tools() {
    (cd "$ROOT_DIR/tools" && uv run pytest -q)
}

mode_kit() {
    if [[ ! -f "$ROOT_DIR/HanziKit/Package.swift" ]]; then
        echo "kit: skipped (HanziKit/Package.swift does not exist yet)"
        return 0
    fi
    swift test --package-path "$ROOT_DIR/HanziKit"
}

mode_fast() {
    mode_tools
    mode_kit
}

boot_simulator() {
    local name="$1" model="$2" devices match state
    devices="$(timeout -k 5s 30s xcrun simctl list devices available -j)"
    match="$(/usr/bin/python3 -c '
import json
import sys

name = sys.argv[1]
devices = [device for runtime, entries in json.load(sys.stdin)["devices"].items()
           if ".iOS-" in runtime for device in entries if device["name"] == name]
if len(devices) > 1:
    sys.exit(f"Multiple available simulators named {name}")
if devices:
    expected_type = "com.apple.CoreSimulator.SimDeviceType." + sys.argv[2].replace(" ", "-")
    if devices[0]["deviceTypeIdentifier"] != expected_type:
        sys.exit(f"{name} is not a {sys.argv[2]}")
    print(devices[0]["udid"], devices[0]["state"])
' "$name" "$model" <<< "$devices")"

    if [[ -z "$match" ]]; then
        SIMULATOR_ID="$(timeout -k 5s 30s xcrun simctl create "$name" "$model")"
        state=Shutdown
    else
        read -r SIMULATOR_ID state <<< "$match"
    fi

    if [[ "$state" == Shutdown ]]; then
        trap 'timeout -k 5s 30s xcrun simctl shutdown "$SIMULATOR_ID" >/dev/null 2>&1 || true' EXIT
    fi
    timeout -k 5s 120s xcrun simctl bootstatus "$SIMULATOR_ID" -b
}

run_simulator_tests() {
    local -a statuses
    # The whole UI suite runs past 20 minutes once every feature has its tests, more under load.
    timeout -k 10s 40m xcodebuild test -scheme Hanzi \
        -destination "platform=iOS Simulator,id=$SIMULATOR_ID" \
        -derivedDataPath build/DerivedData -parallel-testing-enabled NO \
        CODE_SIGNING_ALLOWED=NO "$@" 2>&1 | awk '
        /[Ee]rror:|[Ff]ail|Test [Ss]uite|Test [Rr]un|Executed [0-9]+|\*\* TEST/ { print; fflush() }
    ' || {
        statuses=("${PIPESTATUS[@]}")
        if [[ "${statuses[0]}" -ne 0 ]]; then
            return "${statuses[0]}"
        fi
        return "${statuses[1]}"
    }
}

mode_full() {
    echo "full: fast checks"
    timeout -k 10s 20m "$ROOT_DIR/scripts/check.sh" fast
    echo "full: generate Xcode project"
    timeout -k 5s 60s xcodegen generate
    if [[ -n "${HANZI_SIMULATOR_ID:-}" ]]; then
        SIMULATOR_ID="$HANZI_SIMULATOR_ID"
        echo "full: use $SIMULATOR_ID"
        timeout -k 5s 120s xcrun simctl bootstatus "$SIMULATOR_ID"
    else
        local name="hanzi-$(basename "$PWD")"
        echo "full: boot $name"
        boot_simulator "$name" "iPhone 18 Pro"
    fi
    echo "full: build and test Hanzi"
    run_simulator_tests
}

mode_kpi_content() {
    run_python_kpi "content" "hanzi_tools.verify_content"
}

mode_kpi_coverage() {
    run_python_kpi "coverage" "hanzi_tools.coverage"
}

mode_kpi_gloss() {
    run_python_kpi "gloss" "hanzi_tools.verify_gloss"
}

mode_kpi_audio() {
    local derived_data="$ROOT_DIR/build/AudioDerivedData"
    if timeout -k 5s 60s xcodegen generate &&
        timeout -k 10s 20m xcodebuild build -scheme Hanzi -configuration Debug \
            -destination 'generic/platform=iOS Simulator' -derivedDataPath "$derived_data" \
            -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO &&
        (cd "$ROOT_DIR/tools" && uv run python -m hanzi_tools.verify_audio \
            --app "$derived_data/Build/Products/Debug-iphonesimulator/Hanzi.app"); then
        echo "KPI audio: PASS"
        return 0
    fi
    echo "KPI audio: FAIL"
    return 1
}

mode_kpi_categories() {
    run_python_kpi "categories" "hanzi_tools.verify_categories"
}

mode_kpi_fsrs() {
    run_swift_kpi "fsrs" "FSRS" "sequences" "ge" "50"
}

mode_kpi_matching() {
    run_swift_kpi "matching" "Matching" "pairs" "eq" "200"
}

mode_kpi_variants() {
    run_swift_kpi "variants" "Variant"
}

# Assembled from fragments so this file does not contain the banner it scans for.
private_key_marker() {
    local begin="BEGIN" middle=" PRIVATE " end="KEY"
    printf '%s' "${begin}${middle}${end}"
}

scan_forbidden_apis() {
    local pattern='URLSession|URLRequest|NWConnection|NSURLConnection|CFNetwork|WKWebView'
    local list_file count=0 path status
    mkdir -p "$ROOT_DIR/.tmp"
    list_file="$(mktemp "$ROOT_DIR/.tmp/offline-api.XXXXXX")"
    if ! find App HanziKit/Sources -type f -print0 >"$list_file"; then
        rm -f "$list_file"
        echo "offline: API scan failed" >&2
        return 1
    fi
    while IFS= read -r -d '' path; do
        [[ -z "$path" || -L "$path" ]] && continue
        set +e
        grep -a -E -q -e "$pattern" -- "$path" 2>/dev/null
        status=$?
        set -e
        if [[ "$status" -eq 0 ]]; then
            count=$((count + 1))
        elif [[ "$status" -ne 1 ]]; then
            rm -f "$list_file"
            echo "offline: API scan failed" >&2
            return 1
        fi
    done <"$list_file"
    rm -f "$list_file"
    printf '%s\n' "$count"
}

# Prints "<p8 count> <private-key count>" for regular tracked files.
# Symlinks are not followed. A read or git error fails the scan.
scan_tracked_secrets() {
    local marker list_file path status p8_count=0 key_count=0
    marker="$(private_key_marker)"
    mkdir -p "$ROOT_DIR/.tmp"
    list_file="$(mktemp "$ROOT_DIR/.tmp/offline-files.XXXXXX")"
    if ! git ls-files -z >"$list_file"; then
        rm -f "$list_file"
        echo "offline: git ls-files failed" >&2
        return 1
    fi
    while IFS= read -r -d '' path; do
        [[ -z "$path" ]] && continue
        case "$path" in
            *.p8) p8_count=$((p8_count + 1)) ;;
        esac
        if [[ -L "$path" || ! -f "$path" ]]; then
            continue
        fi
        set +e
        grep -a -F -q -e "$marker" -- "$path" 2>/dev/null
        status=$?
        set -e
        if [[ "$status" -eq 0 ]]; then
            key_count=$((key_count + 1))
        elif [[ "$status" -ne 1 ]]; then
            rm -f "$list_file"
            echo "offline: key scan failed" >&2
            return 1
        fi
    done <"$list_file"
    rm -f "$list_file"
    printf '%s %s\n' "$p8_count" "$key_count"
}

mode_offline() {
    local api_count secrets p8_count key_count
    api_count="$(scan_forbidden_apis)" || return 1
    secrets="$(scan_tracked_secrets)" || return 1
    read -r p8_count key_count <<<"$secrets"
    echo "offline: forbidden API files: ${api_count}"
    echo "offline: p8 files: ${p8_count}"
    echo "offline: private key files: ${key_count}"
    if [[ "$api_count" -ne 0 || "$p8_count" -ne 0 || "$key_count" -ne 0 ]]; then
        return 1
    fi
}

main() {
    if [[ $# -ne 1 ]]; then
        usage
        exit 1
    fi

    case "$1" in
        tools)          mode_tools ;;
        kit)            mode_kit ;;
        fast)           mode_fast ;;
        full)           mode_full ;;
        kpi-content)    mode_kpi_content ;;
        kpi-coverage)   mode_kpi_coverage ;;
        kpi-gloss)      mode_kpi_gloss ;;
        kpi-audio)      mode_kpi_audio ;;
        kpi-categories) mode_kpi_categories ;;
        kpi-fsrs)       mode_kpi_fsrs ;;
        kpi-matching)   mode_kpi_matching ;;
        kpi-variants)   mode_kpi_variants ;;
        offline)        mode_offline ;;
        -h|--help)      usage; exit 0 ;;
        *)
            echo "Unknown check mode: $1" >&2
            usage
            exit 1
            ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
