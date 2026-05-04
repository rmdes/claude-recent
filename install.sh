#!/usr/bin/env bash
# Idempotent installer for claude-recent.
# Wires the hook into ~/.claude/settings.json and creates a PATH symlink.
#
# Re-running is safe: existing log-event.sh hook entries (any path) are removed
# and replaced with the canonical one from this repo.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Seed .env from .env.example if missing, then load it (env vars win).
if [ ! -f "$REPO_DIR/.env" ] && [ -f "$REPO_DIR/.env.example" ]; then
    cp "$REPO_DIR/.env.example" "$REPO_DIR/.env"
fi
source "$REPO_DIR/_loadenv.sh" 2>/dev/null

HOOK_CMD="$REPO_DIR/log-event.sh"
QUERY_CMD="$REPO_DIR/claude-recent"
DATA_DIR="${CLAUDE_SESSIONS_DIR:-/mnt/wsl/dev/.claude-sessions}"
SETTINGS="$HOME/.claude/settings.json"
USERBIN="$HOME/.local/bin"

say() { printf '  \033[32m%s\033[0m %s\n' "$1" "$2"; }
warn() { printf '  \033[33m%s\033[0m %s\n' "$1" "$2"; }
fail() { printf '  \033[31m%s\033[0m %s\n' "$1" "$2" >&2; exit 1; }

echo "claude-recent installer"
echo "  repo:     $REPO_DIR"
echo "  data:     $DATA_DIR"
echo "  settings: $SETTINGS"
echo

# 1. Prereqs
command -v jq >/dev/null 2>&1 || fail "✗" "jq not found (apt install jq)"
command -v python3 >/dev/null 2>&1 || fail "✗" "python3 not found"
[ -f "$HOOK_CMD" ] || fail "✗" "missing $HOOK_CMD"
[ -f "$QUERY_CMD" ] || fail "✗" "missing $QUERY_CMD"

# 2. Data dir
mkdir -p "$DATA_DIR"
say "✓" "data dir ready: $DATA_DIR"

# 3. Exec bits
chmod +x "$HOOK_CMD" "$QUERY_CMD"
say "✓" "scripts marked executable"

# 4. Ensure ~/.claude/ exists
mkdir -p "$(dirname "$SETTINGS")"
[ -f "$SETTINGS" ] || echo '{}' > "$SETTINGS"

# 5. Backup
BACKUP="$SETTINGS.bak.$(date +%s)"
cp "$SETTINGS" "$BACKUP"
say "✓" "settings backup: $BACKUP"

# 6. Merge hook config (idempotent: drop any existing log-event.sh entries first)
TMP=$(mktemp)
jq --arg cmd "$HOOK_CMD" '
  .hooks //= {}
  | reduce ("SessionStart", "UserPromptSubmit", "Stop") as $ev (.;
      .hooks[$ev] //= []
      | .hooks[$ev] |= map(select(
          (any((.hooks // [])[]; .command | test("log-event\\.sh$"))) | not
        ))
      | .hooks[$ev] += [{"hooks":[{"type":"command","command":$cmd}]}])
' "$SETTINGS" > "$TMP"

# Validate
python3 -c "import json,sys; json.load(open('$TMP'))" || fail "✗" "merged settings.json is invalid"
mv "$TMP" "$SETTINGS"
say "✓" "hooks merged into $SETTINGS"

# 7. PATH symlink
mkdir -p "$USERBIN"
ln -sf "$QUERY_CMD" "$USERBIN/claude-recent"
say "✓" "symlink: $USERBIN/claude-recent"

# Warn if userbin not on PATH
case ":$PATH:" in
  *":$USERBIN:"*) ;;
  *) warn "!" "$USERBIN is not in \$PATH — add it to your shell rc";;
esac

# 8. Smoke test (and cleanup the test record)
TEST_SID="_install_test_$$"
echo "{\"hook_event_name\":\"SessionStart\",\"session_id\":\"$TEST_SID\",\"cwd\":\"$PWD\",\"source\":\"install\"}" \
  | "$HOOK_CMD"
if grep -q "$TEST_SID" "$DATA_DIR/index.jsonl" 2>/dev/null; then
  grep -v "$TEST_SID" "$DATA_DIR/index.jsonl" > "$DATA_DIR/index.jsonl.tmp" \
    && mv "$DATA_DIR/index.jsonl.tmp" "$DATA_DIR/index.jsonl"
  say "✓" "hook smoke test passed"
else
  fail "✗" "hook smoke test failed — check $DATA_DIR/index.jsonl"
fi

echo
echo "Installed. Your next Claude Code session will be logged."
echo "Try:  claude-recent"
