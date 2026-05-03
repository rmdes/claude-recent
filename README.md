# claude-recent

Cross-WSL session tracker for Claude Code. Survives WSL crashes so you can find
where you were working and resume long-running sessions.

## The problem

You run Claude Code in two WSL distros that share `/mnt/wsl/dev/`. WSL crashes
(or you close the wrong terminal), and you lose track of:

- which directory each session was running from
- the session ID needed for `claude --resume`
- which of the last N sessions was the one you actually care about

## How it works

A tiny hook fires on `SessionStart`, `UserPromptSubmit`, and `Stop`, appending
one JSON line per event to a shared index on `/mnt/wsl/dev/`. Both WSLs write
to the same file (with `flock` for safety). A query CLI aggregates the events
and prints recent sessions with a copy-pasteable resume command.

## Layout

```
/mnt/wsl/dev/mycode/claude-recent/    # this repo (code)
├── log-event.sh                       # hook handler
├── claude-recent                      # query CLI (Python)
├── install.sh                         # idempotent installer
├── README.md
└── CLAUDE.md                          # install instructions for an AI agent

/mnt/wsl/dev/.claude-sessions/         # runtime data (separate, gitignored)
├── index.jsonl
└── .lock
```

The data dir is overridable with `$CLAUDE_SESSIONS_DIR`.

## Install

In each WSL distro you want to track:

```bash
bash /mnt/wsl/dev/mycode/claude-recent/install.sh
```

The installer:

1. Creates the data dir
2. Marks the scripts executable
3. Backs up `~/.claude/settings.json` and merges the three hooks (de-duping any
   prior `log-event.sh` entries)
4. Symlinks `claude-recent` into `~/.local/bin/`
5. Smoke-tests the hook end-to-end and removes the test record

It's idempotent — re-run any time.

## Usage

```bash
claude-recent              # last 20 sessions
claude-recent 50           # last 50
claude-recent --here       # only sessions whose cwd is under $PWD
claude-recent --distro Ubuntu
claude-recent --raw        # JSON, one session per line
```

Output:

```
   3m ago  [Ubuntu  ]  3f5b37e7  ( 12 ev)  fix the helm chart for tyk-cleanup prd
  cd /mnt/wsl/dev/openshift-central/tyk && claude --resume 3f5b37e7-...
```

The second line is copy-pasteable.

## What gets logged

Per event: `ts, distro, host, user, ppid, event, session_id, cwd, source,
transcript, prompt(first 200 chars)`. Prompts longer than 200 chars are
truncated. Only the **first** prompt of a session becomes the displayed title.

## Limitations

- **No friendly rename.** Core Claude Code has no persistent "session title"
  feature, so titles come from the first user prompt. If you find one, point
  this tool at it.
- **Per-WSL hooks.** You must run `install.sh` in each distro. The data is
  shared; the hook config is not.
- **Append-only log.** No automatic rotation. The file is small (~200 bytes
  per event) but truncate it manually if it ever bothers you.

## Uninstall

```bash
# Remove hooks (manual)
$EDITOR ~/.claude/settings.json   # delete the three log-event.sh blocks
rm ~/.local/bin/claude-recent
# Optionally:
rm -rf /mnt/wsl/dev/.claude-sessions
```

## Troubleshooting

- **Empty list after starting a session**: the current shell session is logged
  only after its next `SessionStart`/prompt. Hooks don't fire retroactively.
- **`No session index yet`**: hook hasn't fired. Run `install.sh` again and
  start a fresh `claude` session.
- **Two WSLs writing simultaneously**: handled with `flock`. If you see
  garbled lines, check `flock` is on `$PATH` (`util-linux`).
