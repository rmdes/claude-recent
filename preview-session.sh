#!/usr/bin/env bash
# Print details for a session, given its session_id. Used by `claude-recent --pick`
# as the fzf preview command. Reads from the shared index.

source "$(dirname "${BASH_SOURCE[0]}")/_loadenv.sh" 2>/dev/null

SID="$1"
INDEX_DIR="${CLAUDE_SESSIONS_DIR:-/mnt/wsl/dev/.claude-sessions}"
INDEX="$INDEX_DIR/index.jsonl"

[ -z "$SID" ] && exit 0
[ -f "$INDEX" ] || { echo "(no index)"; exit 0; }

# Aggregate everything we know about this session: latest event timestamps,
# the title (first prompt), the auto-generated summary, the cwd, and a list
# of recent events for context.
jq -r --arg sid "$SID" '
  select(.session_id == $sid)
' "$INDEX" | jq -s -r '
  if length == 0 then
    "(no records for this session)"
  else
    sort_by(.ts) as $records
    | ($records | last) as $latest
    | ($records | map(select(.cwd))[-1] // {}) as $with_cwd
    | ($records | map(select(.summary))[-1] // {}) as $with_summary
    | ($records | map(select(.prompt))[0] // {}) as $with_prompt
    | "session_id: \($latest.session_id)
distro:     \($latest.distro // "?")
cwd:        \($with_cwd.cwd // "?")
last_seen:  \($latest.ts // "?")
events:     \(length)
model:      \([.[] | select(.model)][0].model // "?")
messages:   \([.[] | select(.message_count)][0].message_count // "?")

summary:
  \($with_summary.summary // "(none — Claude has not auto-summarized this session)")

first prompt:
  \($with_prompt.prompt // "(no user prompt captured)")

resume:
  cd \($with_cwd.cwd // "?") && claude --resume \($latest.session_id)

events (most recent last):
" + ($records | map("  \(.ts // "?") [\(.event // "?")] \((.source // ""))") | join("\n"))
  end
'
