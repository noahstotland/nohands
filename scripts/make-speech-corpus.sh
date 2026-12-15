#!/bin/bash
# Generates the speech benchmark corpus: every phrase in scripts/speech-corpus.json spoken by the macOS `say` command
# (16 kHz 16-bit mono WAV) in several voices, at three speaking rates, clean and with seeded pink noise at 20, 10 and
# 5 dB, plus manifest.json for `nohands-cli speech-bench`. The audio is generated, never committed.
# Usage: scripts/make-speech-corpus.sh [outdir] [--copies N]   (default .build/speech-corpus, which git ignores)
# Then:  .build/debug/nohands-cli speech-bench .build/speech-corpus
set -euo pipefail
cd "$(dirname "$0")/.."

out=".build/speech-corpus"
if [ $# -gt 0 ] && [ "${1#--}" = "$1" ]; then
    out="$1"
    shift
fi

if [ ! -x /usr/bin/say ]; then
    echo "make-speech-corpus: needs the macOS say command" >&2
    exit 1
fi
# --disable-keychain: SwiftPM otherwise may ask the keychain for github.com credentials and hang.
swift build --disable-keychain --product nohands-cli >/dev/null
.build/debug/nohands-cli make-speech-corpus "$out" "$@"
