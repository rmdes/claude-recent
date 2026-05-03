# Instructions for the Claude agent running install

You're being asked to install `claude-recent` in this WSL distro. Read this
file end-to-end, then perform the steps. Do not improvise — the installer is
idempotent and handles edge cases.

## What this is

A logger that records every Claude Code session (start, each user prompt,
stop) to a shared index file at `/mnt/wsl/dev/.claude-sessions/index.jsonl`.
Two WSL distros share the same `/mnt/wsl/dev/` mount, so this gives the user a
unified, crash-resistant list of recent sessions across both.

The repo lives at `/mnt/wsl/dev/mycode/claude-recent/` (already on the shared
drive — no clone needed).

## Steps

### 1. Sanity-check the environment

```bash
ls /mnt/wsl/dev/mycode/claude-recent/   # repo files present?
echo "$WSL_DISTRO_NAME"                  # which distro you are
which jq python3 flock                   # all three required
which fzf                                # optional — needed for `--pick` TUI
```

If any of the required tools are missing: `sudo apt install jq util-linux`
(python3 is almost always present already). `fzf` is optional but recommended
for the interactive picker: `sudo apt install fzf`.

### 2. Run the installer

```bash
bash /mnt/wsl/dev/mycode/claude-recent/install.sh
```

The installer:
- creates `/mnt/wsl/dev/.claude-sessions/` (data dir)
- backs up `~/.claude/settings.json` to `~/.claude/settings.json.bak.<ts>`
- merges three hooks (`SessionStart`, `UserPromptSubmit`, `Stop`) — removing
  any stale `log-event.sh` entries first, so re-running is safe
- symlinks `~/.local/bin/claude-recent` → the query script
- runs a smoke-test event and cleans it up

Expect output ending with `Installed. Your next Claude Code session will be
logged.` and `✓ hook smoke test passed`.

### 2b. Backfill historical sessions

```bash
python3 /mnt/wsl/dev/mycode/claude-recent/backfill.py
```

Seeds the shared index with sessions that pre-date the hook. Reads three
sources:

1. `~/.claude/projects/*/sessions-index.json` — has Claude's
   auto-generated friendly summaries (when present)
2. `~/.claude/projects/*/<sessionId>.jsonl` — raw transcripts; this is
   where most of the history actually lives
3. `~/.claude/sessions.db` — fallback for old sessions whose JSONL is no
   longer on disk

Filters out sub-agent transcripts, sidechain entries, and meta-prompt
templates. Idempotent — skips IDs already present.

Expected output:
```
backfill: N from sessions-index.json, M from raw JSONL, P from sessions.db,
K sub-agents/internal skipped, X already present
```

### 3. Verify

```bash
# Confirm hook is in settings.json (should show 3 events, each with the repo path)
jq '.hooks' ~/.claude/settings.json

# Confirm CLI is on PATH
which claude-recent && claude-recent --help | head -5

# Confirm backfill landed (should show several past sessions)
claude-recent 5

# Optional — try the interactive picker (requires fzf)
claude-recent --pick   # Esc to exit, no need to actually resume
```

### 4. Report back to the user

Tell them:
- Which WSL distro you installed in (use `$WSL_DISTRO_NAME`)
- The backfill summary line (how many sessions were seeded from each source)
- That hooks fire from the **next** `claude` session onward (not the current
  one — hooks don't apply retroactively)
- That `claude-recent` will now show sessions from both WSLs once each has
  been installed; the `--pick` TUI is the friendliest way to browse

## Don't do these things

- Don't edit the scripts in `/mnt/wsl/dev/mycode/claude-recent/`. They are
  shared with the other WSL — changes affect both.
- Don't commit anything. The user manages git on this repo.
- Don't add yourself to the hook list a second time — `install.sh` is already
  idempotent, just re-run it.
- Don't delete `~/.claude/settings.json.bak.*` files unless the user asks.

## If something fails

- **`jq` not found**: `sudo apt install jq` and re-run.
- **`merged settings.json is invalid`**: the installer aborts before
  overwriting. The original file is intact. Show the user the `*.bak.*` path
  and the failure output.
- **Smoke test failed**: run the hook manually and inspect:
  ```bash
  echo '{"hook_event_name":"SessionStart","session_id":"x","cwd":"/tmp"}' \
    | bash /mnt/wsl/dev/mycode/claude-recent/log-event.sh
  cat /mnt/wsl/dev/.claude-sessions/index.jsonl
  ```

That's it. Keep the report under five sentences unless the user asks for more.
