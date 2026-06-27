#!/usr/bin/env bash
# Claude Code session logger — best-effort, never blocks the parent.
# Reads hook JSON on stdin, appends a record to the shared index.
#
# Configuration: edit `.env` next to this script (or export
# $CLAUDE_SESSIONS_DIR before invocation).

source "$(dirname "${BASH_SOURCE[0]}")/_loadenv.sh" 2>/dev/null

INDEX_DIR="${CLAUDE_SESSIONS_DIR:-/mnt/wsl/dev/.claude-sessions}"
INDEX_FILE="$INDEX_DIR/index.jsonl"
LOCK_FILE="$INDEX_DIR/.lock"

mkdir -p "$INDEX_DIR" 2>/dev/null || exit 0

INPUT=$(cat)
[ -z "$INPUT" ] && exit 0

LINE=$(printf '%s' "$INPUT" | jq -c \
  --arg distro "${WSL_DISTRO_NAME:-$(hostname 2>/dev/null)}" \
  --arg host "$(hostname 2>/dev/null)" \
  --arg user "${USER:-unknown}" \
  --arg ts "$(date -u +%Y-%m-%dT%H:%M:%S.%3NZ)" \
  --arg ppid "$PPID" \
  '{
    ts: $ts,
    distro: $distro,
    host: $host,
    user: $user,
    ppid: ($ppid | tonumber? // null),
    event: (.hook_event_name // "unknown"),
    session_id: (.session_id // null),
    cwd: (.cwd // null),
    source: (.source // null),
    transcript: (.transcript_path // null),
    prompt: (if .prompt then (.prompt | tostring | .[0:200]) else null end)
  }' 2>/dev/null) || exit 0

[ -z "$LINE" ] && exit 0

(
  flock -x -w 2 9 || exit 0
  printf '%s\n' "$LINE" >> "$INDEX_FILE"
) 9> "$LOCK_FILE" 2>/dev/null

exit 0
