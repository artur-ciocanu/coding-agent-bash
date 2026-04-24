#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tools.sh
source "$SCRIPT_DIR/tools.sh"

ANTHROPIC_MODEL="${ANTHROPIC_MODEL:-claude-sonnet-4-5}"
ANTHROPIC_API_URL="${ANTHROPIC_API_URL:-https://api.anthropic.com/v1/messages}"
ANTHROPIC_VERSION="${ANTHROPIC_VERSION:-2023-06-01}"
WORKSPACE_ROOT="${WORKSPACE_ROOT:-$(pwd)}"
MAX_TURNS="${MAX_TURNS:-20}"
TOOLS_SCHEMA_FILE="${TOOLS_SCHEMA_FILE:-$SCRIPT_DIR/tools-schema.json}"
TMP_MESSAGES_FILE=""
TMP_RESPONSE_FILE=""

usage() {
  cat <<USAGE
Usage:
  ANTHROPIC_API_KEY=... ./agent.sh            # interactive mode
  ANTHROPIC_API_KEY=... ./agent.sh "prompt"   # one-shot prompt

Optional env vars:
  ANTHROPIC_MODEL   (default: claude-sonnet-4-5)
  ANTHROPIC_API_URL (default: https://api.anthropic.com/v1/messages)
  WORKSPACE_ROOT    (default: current working directory)
  MAX_TURNS         (default: 20)
USAGE
}

require_env() {
  if [[ -z "${ANTHROPIC_API_KEY:-}" ]]; then
    echo "Error: ANTHROPIC_API_KEY is required." >&2
    usage >&2
    exit 1
  fi
  if ! command -v jq >/dev/null 2>&1; then
    echo "Error: jq is required but was not found in PATH." >&2
    exit 1
  fi
  if ! command -v curl >/dev/null 2>&1; then
    echo "Error: curl is required but was not found in PATH." >&2
    exit 1
  fi
  if [[ ! -f "$TOOLS_SCHEMA_FILE" ]]; then
    echo "Error: tools schema file not found: $TOOLS_SCHEMA_FILE" >&2
    exit 1
  fi
  if ! jq -e 'type == "array"' "$TOOLS_SCHEMA_FILE" >/dev/null 2>&1; then
    echo "Error: tools schema must be a JSON array: $TOOLS_SCHEMA_FILE" >&2
    exit 1
  fi
}

build_tools_json() {
  cat -- "$TOOLS_SCHEMA_FILE"
}

api_call() {
  local messages_file="$1"
  local tools_json
  tools_json="$(build_tools_json)"

  jq -n \
    --arg model "$ANTHROPIC_MODEL" \
    --argjson messages "$(cat "$messages_file")" \
    --argjson tools "$tools_json" \
    '{
      model: $model,
      max_tokens: 2048,
      messages: $messages,
      tools: $tools
    }' | curl -sS "$ANTHROPIC_API_URL" \
      -H "x-api-key: $ANTHROPIC_API_KEY" \
      -H "anthropic-version: $ANTHROPIC_VERSION" \
      -H "content-type: application/json" \
      --data @-
}

append_user_text_message() {
  local messages_file="$1"
  local user_text="$2"
  local tmp
  tmp="$(mktemp)"

  jq --arg text "$user_text" '
    . + [
      {
        role: "user",
        content: [
          {
            type: "text",
            text: $text
          }
        ]
      }
    ]' "$messages_file" > "$tmp"

  mv "$tmp" "$messages_file"
}

append_assistant_content_message() {
  local messages_file="$1"
  local assistant_content_json="$2"
  local tmp
  tmp="$(mktemp)"

  jq --argjson content "$assistant_content_json" '
    . + [
      {
        role: "assistant",
        content: $content
      }
    ]' "$messages_file" > "$tmp"

  mv "$tmp" "$messages_file"
}

append_user_tool_results_message() {
  local messages_file="$1"
  local tool_results_json="$2"
  local tmp
  tmp="$(mktemp)"

  jq --argjson results "$tool_results_json" '
    . + [
      {
        role: "user",
        content: $results
      }
    ]' "$messages_file" > "$tmp"

  mv "$tmp" "$messages_file"
}

extract_text_response() {
  local response_file="$1"
  jq -r '
    [.content[] | select(.type == "text") | .text] | join("\n")
  ' "$response_file"
}

has_tool_use() {
  local response_file="$1"
  jq -e '.content | any(.type == "tool_use")' "$response_file" >/dev/null
}

build_tool_results() {
  local response_file="$1"
  local tool_use_lines
  tool_use_lines="$(jq -c '.content[] | select(.type == "tool_use") | {id, name, input}' "$response_file")"

  if [[ -z "$tool_use_lines" ]]; then
    jq -n '[]'
    return
  fi

  local results='[]'
  while IFS= read -r tool_call; do
    [[ -z "$tool_call" ]] && continue

    local tool_id tool_name tool_input tool_output
    tool_id="$(jq -r '.id' <<<"$tool_call")"
    tool_name="$(jq -r '.name' <<<"$tool_call")"
    tool_input="$(jq -c '.input' <<<"$tool_call")"

    tool_output="$(run_tool "$tool_name" "$tool_input" "$WORKSPACE_ROOT")"

    results="$(jq \
      --arg id "$tool_id" \
      --arg out "$tool_output" \
      '. + [{type: "tool_result", tool_use_id: $id, content: $out}]' \
      <<<"$results")"
  done <<< "$tool_use_lines"

  printf '%s\n' "$results"
}

chat_turn() {
  local messages_file="$1"
  local response_file="$2"
  local turns=0

  while (( turns < MAX_TURNS )); do
    if ! api_call "$messages_file" > "$response_file"; then
      echo "API request failed (network, TLS, or endpoint error)." >&2
      return 1
    fi

    if jq -e '.error' "$response_file" >/dev/null 2>&1; then
      echo "API error:" >&2
      jq -r '.error | if type == "object" then (.type + ": " + .message) else tostring end' "$response_file" >&2
      return 1
    fi

    local assistant_content stop_reason
    assistant_content="$(jq -c '.content' "$response_file")"
    stop_reason="$(jq -r '.stop_reason // ""' "$response_file")"
    append_assistant_content_message "$messages_file" "$assistant_content"

    if [[ "$stop_reason" == "tool_use" ]] && has_tool_use "$response_file"; then
      local tool_results
      tool_results="$(build_tool_results "$response_file")"
      append_user_tool_results_message "$messages_file" "$tool_results"
      ((turns += 1))
      continue
    fi

    extract_text_response "$response_file"
    return 0
  done

  echo "Reached MAX_TURNS=$MAX_TURNS while handling tool loop." >&2
  return 1
}

main() {
  require_env

  local messages_file response_file
  messages_file="$(mktemp)"
  response_file="$(mktemp)"
  TMP_MESSAGES_FILE="$messages_file"
  TMP_RESPONSE_FILE="$response_file"
  trap cleanup EXIT

  jq -n '[]' > "$messages_file"

  if [[ $# -gt 0 ]]; then
    local prompt="$*"
    append_user_text_message "$messages_file" "$prompt"
    chat_turn "$messages_file" "$response_file"
    exit $?
  fi

  echo "Anthropic Bash Agent (type 'exit' to quit)"
  while true; do
    printf "> "
    IFS= read -r input || break
    if [[ "$input" == "exit" ]]; then
      break
    fi
    if [[ -z "$input" ]]; then
      continue
    fi

    append_user_text_message "$messages_file" "$input"
    if ! chat_turn "$messages_file" "$response_file"; then
      return 1
    fi
  done
}

cleanup() {
  if [[ -n "${TMP_MESSAGES_FILE:-}" ]]; then
    rm -f "$TMP_MESSAGES_FILE"
  fi
  if [[ -n "${TMP_RESPONSE_FILE:-}" ]]; then
    rm -f "$TMP_RESPONSE_FILE"
  fi
}

main "$@"
