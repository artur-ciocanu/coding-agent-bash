#!/usr/bin/env bash
set -euo pipefail

resolve_in_workspace() {
  local input_path="$1"
  local workspace_root="$2"

  local abs_root abs_target
  abs_root="$(cd "$workspace_root" && pwd -P)"

  # Resolve target path by entering its directory and printing canonical path.
  local dir base
  dir="$(dirname "$input_path")"
  base="$(basename "$input_path")"

  if ! abs_target="$(cd "$abs_root/$dir" 2>/dev/null && pwd -P)/$base"; then
    printf '%s\n' "ERROR: cannot resolve path '$input_path'"
    return 1
  fi

  case "$abs_target" in
    "$abs_root"|"$abs_root"/*)
      printf '%s\n' "$abs_target"
      ;;
    *)
      printf '%s\n' "ERROR: path '$input_path' is outside workspace"
      return 1
      ;;
  esac
}

run_read_file() {
  local input_json="$1"
  local workspace_root="$2"
  local rel_path abs_path

  rel_path="$(jq -r '.path // empty' <<<"$input_json")"
  if [[ -z "$rel_path" ]]; then
    printf '%s\n' "ERROR: read_file requires 'path'"
    return 0
  fi

  if ! abs_path="$(resolve_in_workspace "$rel_path" "$workspace_root")"; then
    printf '%s\n' "$abs_path"
    return 0
  fi

  if [[ ! -f "$abs_path" ]]; then
    printf '%s\n' "ERROR: file does not exist: $rel_path"
    return 0
  fi

  cat -- "$abs_path"
}

run_list_files() {
  local input_json="$1"
  local workspace_root="$2"
  local rel_path abs_path

  rel_path="$(jq -r '.path // "."' <<<"$input_json")"
  if ! abs_path="$(resolve_in_workspace "$rel_path" "$workspace_root")"; then
    printf '%s\n' "$abs_path"
    return 0
  fi

  if [[ ! -d "$abs_path" ]]; then
    printf '%s\n' "ERROR: directory does not exist: $rel_path"
    return 0
  fi

  (cd "$abs_path" && find . -mindepth 1 | sed 's|^./||' | LC_ALL=C sort)
}

run_edit_file() {
  local input_json="$1"
  local workspace_root="$2"

  local rel_path old_str new_str abs_path
  rel_path="$(jq -r '.path // empty' <<<"$input_json")"
  old_str="$(jq -r '.old_str // empty' <<<"$input_json")"
  new_str="$(jq -r '.new_str // empty' <<<"$input_json")"

  if [[ -z "$rel_path" ]]; then
    printf '%s\n' "ERROR: edit_file requires 'path'"
    return 0
  fi
  if [[ -z "$old_str" ]]; then
    printf '%s\n' "ERROR: edit_file requires non-empty 'old_str'"
    return 0
  fi

  if ! abs_path="$(resolve_in_workspace "$rel_path" "$workspace_root")"; then
    printf '%s\n' "$abs_path"
    return 0
  fi

  if [[ ! -f "$abs_path" ]]; then
    printf '%s\n' "ERROR: file does not exist: $rel_path"
    return 0
  fi

  local tmp
  tmp="$(mktemp)"

  awk -v old="$old_str" -v new="$new_str" '
    {
      line = $0
      while ((idx = index(line, old)) > 0) {
        line = substr(line, 1, idx - 1) new substr(line, idx + length(old))
        count++
      }
      print line
    }
    END {
      printf("%d\n", count + 0) > "/dev/stderr"
    }
  ' "$abs_path" > "$tmp" 2>"$tmp.count"

  local replacement_count
  replacement_count="$(cat "$tmp.count")"
  rm -f "$tmp.count"

  mv "$tmp" "$abs_path"
  printf 'OK: replaced %s occurrence(s) in %s\n' "$replacement_count" "$rel_path"
}

run_tool() {
  local tool_name="$1"
  local input_json="$2"
  local workspace_root="$3"

  case "$tool_name" in
    read_file)
      run_read_file "$input_json" "$workspace_root"
      ;;
    list_files)
      run_list_files "$input_json" "$workspace_root"
      ;;
    edit_file)
      run_edit_file "$input_json" "$workspace_root"
      ;;
    *)
      printf 'ERROR: unknown tool: %s\n' "$tool_name"
      ;;
  esac
}
