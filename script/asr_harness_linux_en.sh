#!/usr/bin/env bash
set -euo pipefail

# Linux reproduction/verification harness for the "English selected, Hebrew
# pasted" bug (see docs/language-auto-detect-research.md and
# https://github.com/shafnir/Risper/issues/1).
#
# This mirrors script/asr_harness.sh but:
#   - runs on Linux (whisper.cpp CPU backend; no macOS `say`, uses
#     `espeak-ng` + `ffmpeg` instead)
#   - drives English audio with `language=en` against the same Ivrit.ai
#     Hebrew model the app bundles
#   - FAILS if the response contains Hebrew script, which is the bug
#
# It talks to whisper-server exactly the way ASRClient.swift does
# (same fields, same /inference endpoint), so a pass/fail here reflects the
# HTTP-layer behavior the app depends on, without needing the macOS app,
# AppKit, or a Swift toolchain.
#
# Requirements (Debian/Ubuntu): cmake, build-essential, espeak-ng, ffmpeg,
# curl, jq, lsof, git.
#
# Usage:
#   script/asr_harness_linux_en.sh
#
# Env overrides: same as script/asr_harness.sh, plus PHRASES (see below).

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# A handful of short/plain English phrases. Short, low-energy utterances are
# where the Hebrew-biased model has been reported to drift; keep phrases
# varied in length rather than relying on a single clip.
PHRASES=(
  "Hello, this is a short test."
  "Okay."
  "Please call me back later."
  "Turn on the lights."
  "Thank you very much."
)

RISPER_ASR_HOST="${RISPER_ASR_HOST:-127.0.0.1}"
RISPER_ASR_PORT="${RISPER_ASR_PORT:-8178}"
RISPER_MODEL_PATH="${RISPER_MODEL_PATH:-$HOME/Library/Application Support/Risper/Models/ivrit-large-v3-turbo/ggml-model.bin}"
RISPER_WHISPER_SERVER="${RISPER_WHISPER_SERVER:-$ROOT_DIR/third_party/whisper.cpp/build/bin/whisper-server}"
RISPER_KEEP_SERVER="${RISPER_KEEP_SERVER:-0}"
# How many times to repeat each phrase, to surface intermittent drift.
REPEATS="${REPEATS:-5}"

RECORDINGS_DIR="$ROOT_DIR/recordings/asr-harness-linux-en"
LOG_DIR="$ROOT_DIR/logs"
SERVER_LOG="$LOG_DIR/asr-harness-linux-en-whisper-server.log"
BASE_URL="http://$RISPER_ASR_HOST:$RISPER_ASR_PORT"
SERVER_PID=""
STARTED_SERVER=0
FAILURES=0
TOTAL=0

fail_hard() {
  echo "asr_harness_linux_en: $*" >&2
  exit 1
}

cleanup() {
  if [[ "$STARTED_SERVER" == "1" && -n "$SERVER_PID" && "$RISPER_KEEP_SERVER" != "1" ]]; then
    if kill -0 "$SERVER_PID" >/dev/null 2>&1; then
      kill "$SERVER_PID" >/dev/null 2>&1 || true
      wait "$SERVER_PID" >/dev/null 2>&1 || true
    fi
  fi
}

trap cleanup EXIT
trap 'trap - EXIT; cleanup; exit 130' INT
trap 'trap - EXIT; cleanup; exit 143' TERM

require_command() {
  local command_name="$1"
  command -v "$command_name" >/dev/null 2>&1 || fail_hard "missing required command: $command_name (see script header for the apt package list)"
}

server_is_healthy() {
  local health_response
  health_response="$(curl --silent --show-error --max-time 2 "$BASE_URL/health" 2>/dev/null || true)"
  [[ "$(printf '%s' "$health_response" | jq -r '.status // empty' 2>/dev/null)" == "ok" ]]
}

port_has_listener() {
  lsof -nP -iTCP:"$RISPER_ASR_PORT" -sTCP:LISTEN -t >/dev/null 2>&1
}

wait_for_server() {
  local attempt
  for attempt in $(seq 1 120); do
    if server_is_healthy; then
      return 0
    fi

    if [[ "$STARTED_SERVER" == "1" && -n "$SERVER_PID" ]] && ! kill -0 "$SERVER_PID" >/dev/null 2>&1; then
      echo "asr_harness_linux_en: whisper-server exited before becoming healthy" >&2
      tail -n 80 "$SERVER_LOG" >&2 || true
      return 1
    fi

    sleep 1
  done

  echo "asr_harness_linux_en: timed out waiting for $BASE_URL/health" >&2
  tail -n 80 "$SERVER_LOG" >&2 || true
  return 1
}

# Generates a 16 kHz mono WAV for $1 (phrase) at $2 (output path) using
# espeak-ng (a formant synth, not a natural voice) piped through ffmpeg.
generate_wav() {
  local phrase="$1"
  local wav_path="$2"
  espeak-ng -v en-us "$phrase" --stdout | ffmpeg -hide_banner -loglevel error -y -i - -ar 16000 -ac 1 -c:a pcm_s16le "$wav_path"
}

start_server_if_needed() {
  if server_is_healthy; then
    echo "asr_harness_linux_en: using existing healthy server at $BASE_URL"
    return 0
  fi

  if port_has_listener; then
    fail_hard "port $RISPER_ASR_PORT has a listener, but $BASE_URL/health is not healthy"
  fi

  mkdir -p "$LOG_DIR"
  : > "$SERVER_LOG"

  # Startup default is "auto" here to match the app's own default
  # (ASRServerManager); every /inference request below still pins
  # language=en explicitly, exactly like ASRClient.swift.
  echo "asr_harness_linux_en: starting whisper-server at $BASE_URL"
  "$RISPER_WHISPER_SERVER" \
    --host "$RISPER_ASR_HOST" \
    --port "$RISPER_ASR_PORT" \
    --model "$RISPER_MODEL_PATH" \
    --language auto \
    > "$SERVER_LOG" 2>&1 &

  SERVER_PID="$!"
  STARTED_SERVER=1

  wait_for_server || fail_hard "whisper-server did not become healthy"
}

# Posts $1 (wav path) with language=en, using the same fields ASRClient sends
# for a non-auto language (temperature=0, temperature_inc=0 — see
# Sources/Risper/Transcription/ASRClient.swift). Prints the transcript.
transcribe_english() {
  local wav_path="$1"
  local response_file="$2"
  local http_status

  http_status="$(
    curl --silent --show-error \
      --max-time 180 \
      --output "$response_file" \
      --write-out "%{http_code}" \
      --form "file=@$wav_path" \
      --form "language=en" \
      --form "translate=false" \
      --form "no_timestamps=true" \
      --form "temperature=0.0" \
      --form "temperature_inc=0.0" \
      --form "response_format=json" \
      "$BASE_URL/inference"
  )"

  if [[ "$http_status" != "200" ]]; then
    echo "asr_harness_linux_en: response body:" >&2
    cat "$response_file" >&2 || true
    fail_hard "unexpected HTTP status from /inference: $http_status"
  fi
}

# Returns 0 (true) if the transcript contains any Hebrew-block character
# (U+0590-U+05FF) — the exact signal Sources/Risper/Transcription/
# TranscriptCleaner.swift's containsHebrew() checks for.
transcript_contains_hebrew() {
  local transcript="$1"
  [[ "$transcript" =~ [א-ת] ]]
}

run_case() {
  local phrase="$1"
  local index="$2"
  local wav_path="$RECORDINGS_DIR/en-$index.wav"
  local response_file="$RECORDINGS_DIR/en-$index-response.json"
  local transcript

  generate_wav "$phrase" "$wav_path"
  transcribe_english "$wav_path" "$response_file"

  jq empty "$response_file" >/dev/null || fail_hard "invalid JSON response in $response_file"
  transcript="$(jq -r '.text // empty' "$response_file" | tr '\n' ' ' | sed -E 's/[[:space:]]+/ /g; s/^ //; s/ $//')"

  TOTAL=$((TOTAL + 1))
  if transcript_contains_hebrew "$transcript"; then
    FAILURES=$((FAILURES + 1))
    echo "asr_harness_linux_en: FAIL (\"$phrase\" #$index) -> Hebrew script in output: $transcript" >&2
  else
    echo "asr_harness_linux_en: ok (\"$phrase\" #$index) -> $transcript"
  fi
}

main() {
  require_command espeak-ng
  require_command ffmpeg
  require_command curl
  require_command jq
  require_command lsof

  [[ -x "$RISPER_WHISPER_SERVER" ]] || fail_hard "whisper-server is missing or not executable: $RISPER_WHISPER_SERVER"
  [[ -f "$RISPER_MODEL_PATH" ]] || fail_hard "model file is missing: $RISPER_MODEL_PATH"

  mkdir -p "$RECORDINGS_DIR"
  start_server_if_needed

  local index=0
  local repeat
  local phrase
  for phrase in "${PHRASES[@]}"; do
    for repeat in $(seq 1 "$REPEATS"); do
      index=$((index + 1))
      run_case "$phrase" "$index"
    done
  done

  echo "asr_harness_linux_en: $((TOTAL - FAILURES))/$TOTAL clips returned non-Hebrew output"

  if (( FAILURES > 0 )); then
    fail_hard "$FAILURES/$TOTAL English clips returned Hebrew script — bug reproduced (see shafnir/Risper#1)"
  fi

  echo "asr_harness_linux_en: PASS"
}

main "$@"
