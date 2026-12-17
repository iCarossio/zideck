#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
audio_root="$(cd "$repo_root/tools" && /usr/bin/python3 -B -m hanzi_tools.audio_fetch --print-audio-root)"
bundle_audio="${TARGET_BUILD_DIR:?}/${UNLOCALIZED_RESOURCES_FOLDER_PATH:?}/Audio"

if [[ -L "$bundle_audio" ]]; then
    rm "$bundle_audio"
fi
mkdir -p "$bundle_audio"

if [[ ! -d "$audio_root" ]]; then
    find "$bundle_audio" -mindepth 1 -delete
    printf 'warning: audio cache missing at %s. Run scripts/build_audio.sh to populate it.\n' "$audio_root" >&2
    exit 0
fi

rsync -a --copy-links --delete --checksum "$audio_root/" "$bundle_audio/"
