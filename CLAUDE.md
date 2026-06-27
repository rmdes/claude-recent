# Instructions for the Claude agent running install

You're being asked to install `claude-recent` on this host (typically a WSL
distro, but it works for any host that shares a writable directory with the
others — NFS mount, sshfs, container volume, etc.). Read this file
end-to-end, then perform the steps. Do not improvise — the installer is
idempotent and handles edge cases.

## What this is

A logger that records every Claude Code session (start, each user prompt,
stop) to a shared JSONL index. Multiple hosts can append to the same index
with `flock`, giving the user a unified, crash-resistant list of recent
sessions across machines.

The default shared path is `/mnt/wsl/dev/.claude-sessions/` (the WSL case).
If the user is using a different shared dir, they will set
`$CLAUDE_SESSIONS_DIR` before running the installer; otherwise the default
applies.

**Single-host setups are fully supported.** "Shared" is the original WSL use
case, not a requirement — a user on one ordinary machine (no WSL, no second
host) just points `$CLAUDE_SESSIONS_DIR` at a local directory like
`/home/<user>/.claude-recent` and gets a persistent, searchable log of their
own sessions. The `flock`-based locking is simply a harmless no-op with a
single writer. In the index, the origin column comes from `$WSL_DISTRO_NAME`,
falling back to the machine's hostname — so non-WSL hosts show their hostname
(e.g. `fedora`), not a blank or `unknown`.

Note on the shared filesystem when multiple hosts *are* involved: a real local
block device (e.g. an ext4 disk mounted into several WSL2 distros, which share
one kernel) gives reliable `flock`. Network filesystems (NFS, sshfs) and the
`\\wsl$` / 9p mounts can have unreliable advisory locks — prefer a genuine
shared block device.

The repo is wherever the user told you it lives — typically already on the
shared drive (no clone needed). Examples below assume
`/mnt/wsl/dev/mycode/claude-recent/`; substitute the actual path the user
gave you.

## Steps

### 1. Sanity-check the environment

```bash
ls /mnt/wsl/dev/mycode/claude-recent/        # repo files present?
echo "${WSL_DISTRO_NAME:-$(hostname)}"        # how you'll appear in the index
which jq python3 flock                        # all three required
which fzf                                     # optional — needed for `--pick`
test -w "${CLAUDE_SESSIONS_DIR:-/mnt/wsl/dev/.claude-sessions}" \
  || echo "Note: shared dir doesn't exist yet (installer will create it)"
```

If any of the required tools are missing: `sudo apt install jq util-linux`
(python3 is almost always present already). `fzf` is optional but recommended
for the interactive picker: `sudo apt install fzf`.

### 2. Run the installer

```bash
bash /mnt/wsl/dev/mycode/claude-recent/install.sh
```

The installer:
- creates `.env` from `.env.example` if missing (the user can edit it later
  to change `CLAUDE_SESSIONS_DIR`; env vars still win over `.env`)
- creates the data dir
- backs up `~/.claude/settings.json` to `~/.claude/settings.json.bak.<ts>`
- merges three hooks (`SessionStart`, `UserPromptSubmit`, `Stop`) — removing
  any stale `log-event.sh` entries first, so re-running is safe
- symlinks `~/.local/bin/claude-recent` → the query script
- runs a smoke-test event and cleans it up

Expect output ending with `Installed. Your next Claude Code session will be
logged.` and `✓ hook smoke test passed`.

If the user wants the data dir somewhere other than the default, they should
edit `.env` (or set `CLAUDE_SESSIONS_DIR`) before re-running the installer.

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
- Which host you installed on (`$WSL_DISTRO_NAME` if set, otherwise
  `$(hostname)`)
- The backfill summary line (how many sessions were seeded from each source)
- That hooks fire from the **next** `claude` session onward (not the current
  one — hooks don't apply retroactively)
- That `claude-recent` will now show sessions from every host that has been
  installed; the `--pick` TUI is the friendliest way to browse

## Don't do these things

- Don't edit the scripts in the repo. The repo is shared with other hosts —
  changes affect everyone using it.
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
