#!/usr/bin/env bash
# Builds a release NoHands.app into build/. Set CODESIGN_IDENTITY to a stable identity to keep
# macOS permission grants across rebuilds (default: ad-hoc "-").
# Usage: scripts/bundle.sh [--local-model | --no-local-model]
# On first install it asks whether to set up Ollama and the local model (default yes) and runs
# scripts/setup-local-model.sh after the build. It asks once per Mac, only from a terminal, and not
# when the model is already there; the flags answer without asking.
set -euo pipefail
cd "$(dirname "$0")/.."

LOCAL_MODEL=ask
for arg in "$@"; do
    case "$arg" in
        --local-model) LOCAL_MODEL=yes ;;
        --no-local-model) LOCAL_MODEL=no ;;
        *) echo "usage: scripts/bundle.sh [--local-model | --no-local-model]" >&2; exit 2 ;;
    esac
done

# Remembers the answer so later rebuilds do not ask again. The config directory is private (700).
OFFERED_MARKER="$HOME/.config/nohands/local-model-offered"
remember_local_model_answer() {
    (umask 077 && mkdir -p "$HOME/.config/nohands" && echo "$1" > "$OFFERED_MARKER") || true
}

if [ "$LOCAL_MODEL" = ask ]; then
    LOCAL_MODEL=no
    if [ -t 0 ] && [ ! -e "$OFFERED_MARKER" ] && ! scripts/setup-local-model.sh --check >/dev/null 2>&1; then
        echo "NoHands can answer natural-language commands with a local model (Ollama), so nothing leaves the Mac." >&2
        printf "Set up Ollama and the local model after the build? It downloads 2-5 GB. [Y/n] " >&2
        answer=""
        read -r answer || answer=n
        case "$answer" in
            [nN]*)
                remember_local_model_answer no
                echo "Skipped. Run scripts/setup-local-model.sh any time, or set a Claude API key from the menu." >&2
                ;;
            *) LOCAL_MODEL=yes ;;
        esac
    fi
fi

# Best effort: warn (stderr only) when this checkout is behind origin/main, so a build never silently
# lacks merged features. Every command is guarded so `set -e` cannot stop the build.
if git rev-parse --git-dir >/dev/null 2>&1; then
    GIT_TERMINAL_PROMPT=0 git fetch --quiet origin main >/dev/null 2>&1 || true
    if git rev-parse --verify --quiet origin/main >/dev/null 2>&1 \
        && ! git merge-base --is-ancestor origin/main HEAD >/dev/null 2>&1; then
        behind="$(git rev-list --count HEAD..origin/main 2>/dev/null || echo '?')"
        branch="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')"
        echo "warning: building ${branch}, ${behind} commits behind origin/main. Features merged since then will be missing." >&2
    fi
fi

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

APP="build/NoHands.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/NoHands" "$APP/Contents/MacOS/NoHands"
# The command-line tool ships beside the app, so people who download NoHands can write and check packs (NH-256).
cp "$BIN_DIR/nohands-cli" "$APP/Contents/MacOS/nohands-cli"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/MenuBarIcon.png Resources/MenuBarIcon@2x.png "$APP/Contents/Resources/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
for b in "$BIN_DIR"/*.bundle; do
    [ -e "$b" ] && cp -R "$b" "$APP/Contents/Resources/"
done

codesign --force --deep --sign "${CODESIGN_IDENTITY:--}" "$APP"

# The app is built either way: a failed setup only warns, and the next run asks again.
if [ "$LOCAL_MODEL" = yes ]; then
    if scripts/setup-local-model.sh >&2; then
        remember_local_model_answer yes
    else
        echo "warning: local model setup failed; NoHands is built. Retry with scripts/setup-local-model.sh." >&2
    fi
fi

echo "$(pwd)/$APP"
