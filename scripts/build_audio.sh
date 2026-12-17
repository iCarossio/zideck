#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root/tools"
if [[ "${1:-}" == --print-audio-root ]]; then
    exec uv run python -m hanzi_tools.audio_fetch "$@"
fi
exec uv run --group tts python -m hanzi_tools.audio_build "$@"
