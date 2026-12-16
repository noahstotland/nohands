#!/usr/bin/env bash
# Sets up Ollama and a local model for NoHands natural-language commands.
# Usage: scripts/setup-local-model.sh [--check] [model]
#   --check  install nothing; exit 0 only if Ollama is running and already has the model.
set -euo pipefail

URL="http://127.0.0.1:11434"

CHECK=0
if [ "${1:-}" = "--check" ]; then
  CHECK=1
  shift
fi

if [ $# -ge 1 ] && [ -n "$1" ]; then
  MODEL="$1"
else
  MEM_BYTES="$(sysctl -n hw.memsize)"
  # Same default as AppConfig.defaultLocalModel: Qwen3.5 9B at >= 24 GB (the MLX build, 11 GB loaded), its
  # llama.cpp build at >= 12 GB (4.8 GB loaded), else Qwen2.5 3B.
  if [ "$MEM_BYTES" -ge $((24 * 1024 * 1024 * 1024)) ]; then
    MODEL="qwen3.5:9b"
  elif [ "$MEM_BYTES" -ge $((12 * 1024 * 1024 * 1024)) ]; then
    MODEL="qwen3.5:9b-q4_K_M"
  else
    MODEL="qwen2.5:3b-instruct"
  fi
fi

if [ "$CHECK" -eq 1 ]; then
  TAGS="$(curl -sf --max-time 2 "$URL/api/tags" 2>/dev/null)" || exit 1
  case "$MODEL" in *:*) WANTED="$MODEL" ;; *) WANTED="$MODEL:latest" ;; esac
  case "$TAGS" in *"\"name\":\"$WANTED\""*) exit 0 ;; *) exit 1 ;; esac
fi

INSTALLED_BY_BREW=0
if ! command -v ollama >/dev/null 2>&1; then
  if command -v brew >/dev/null 2>&1; then
    echo "Installing Ollama with Homebrew..."
    brew install ollama
    INSTALLED_BY_BREW=1
  else
    echo "Install Ollama from https://ollama.com/download, then re-run this script."
    exit 1
  fi
elif command -v brew >/dev/null 2>&1 && brew list --formula ollama >/dev/null 2>&1; then
  INSTALLED_BY_BREW=1
fi

if ! curl -sf "$URL/api/tags" >/dev/null 2>&1; then
  echo "Starting Ollama..."
  if [ "$INSTALLED_BY_BREW" -eq 1 ]; then
    brew services start ollama
  else
    open -a Ollama
  fi
  for _ in $(seq 1 30); do
    if curl -sf "$URL/api/tags" >/dev/null 2>&1; then
      break
    fi
    sleep 1
  done
  if ! curl -sf "$URL/api/tags" >/dev/null 2>&1; then
    echo "Ollama did not start within 30 seconds." >&2
    exit 1
  fi
fi

echo "Pulling $MODEL (this can take a while)..."
ollama pull "$MODEL"

echo "Running a smoke test..."
curl -sf "$URL/api/chat" -d '{"model":"'"$MODEL"'","messages":[{"role":"user","content":"Reply with OK"}],"stream":false,"think":false}' >/dev/null

echo "Ready. NoHands will use $MODEL when no anthropicAPIKey is set (or set \"intentBackend\": \"local\")."
