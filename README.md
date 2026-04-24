# Bash Agent (Anthropic + Unix CLI)

This project demonstrates an agent loop similar to https://ampcode.com/notes/how-to-build-an-agent using:
- `bash` for orchestration
- `curl` for HTTP
- `jq` for JSON
- standard Unix tools for file operations

Implemented tools:
- `read_file(path)`
- `list_files(path)`
- `edit_file(path, old_str, new_str)` with replace-all behavior

## Requirements
- Bash 4+
- `curl`
- `jq`
- Anthropic API key

## Run

Interactive mode:

```bash
export ANTHROPIC_API_KEY="your_key"
./agent.sh
```

One-shot mode:

```bash
export ANTHROPIC_API_KEY="your_key"
./agent.sh "List files in the current directory"
```

Optional environment variables:
- `ANTHROPIC_MODEL` (default: `claude-sonnet-4-5`)
- `ANTHROPIC_API_URL` (default: `https://api.anthropic.com/v1/messages`)
- `WORKSPACE_ROOT` (default: current working directory)
- `MAX_TURNS` (default: `20`)
- `TOOLS_SCHEMA_FILE` (default: `./tools-schema.json`)

## Notes
- Tool paths are restricted to `WORKSPACE_ROOT`.
- The tool loop follows Anthropic's `tool_use` -> `tool_result` pattern.
- `edit_file` will replace every occurrence of `old_str` and report replacement count.
- Tool definitions are loaded from `tools-schema.json`.
