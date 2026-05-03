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
├── log-event.sh                       # hook handler (writes to index)
├── claude-recent                      # query CLI / fzf picker
├── preview-session.sh                 # fzf preview pane (used by --pick)
├── backfill.py                        # one-shot historical seeder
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
python3 /mnt/wsl/dev/mycode/claude-recent/backfill.py    # optional but recommended
```

The installer:

1. Creates the data dir
2. Marks the scripts executable
3. Backs up `~/.claude/settings.json` and merges the three hooks (de-duping any
   prior `log-event.sh` entries)
4. Symlinks `claude-recent` into `~/.local/bin/`
5. Smoke-tests the hook end-to-end and removes the test record

`backfill.py` seeds the index with **sessions that pre-date the hook**,
reading three sources in order:

1. `~/.claude/projects/*/sessions-index.json` — when present, has the
   friendly auto-generated **summary** Claude writes per session
   ("Rybbit deployment: Docker migration, ..."), the first prompt, and the
   canonical cwd. Only a fraction of projects have one.
2. `~/.claude/projects/*/<sessionId>.jsonl` — the raw transcripts. Walked
   directly to extract cwd and the first non-sidechain, non-meta user prompt.
   This is where the bulk of history actually lives.
3. `~/.claude/sessions.db` — fallback for old sessions whose JSONL is no
   longer on disk (e.g. from a prior WSL install). Yields cwd +
   last_activity + model, but no title.

It filters out sub-agent transcripts (`<project>/<sessionId>/subagents/agent-*.jsonl`),
sidechain entries, and sessions whose "first prompt" is actually a system
meta-prompt template (`<command-name>`, `<system-reminder>`,
`<local-command-caveat>`, summarizer wrappers, etc.).

Idempotent: re-running only adds session IDs that aren't already in the index.

Both scripts are idempotent — re-run either any time.

## Usage

```bash
claude-recent              # last 20 sessions, sorted by recency
claude-recent 50           # last 50
claude-recent --pick       # interactive picker (fzf)
claude-recent --here       # only sessions whose cwd is under $PWD
claude-recent --distro Ubuntu
claude-recent --days 7     # only sessions active in the last 7 days
claude-recent --raw        # JSON, one session per line (for scripting)
```

### Plain list

```
   3m ago  [Ubuntu  ]  3f5b37e7  ( 12 ev)  fix the helm chart for tyk-cleanup prd
  cd /mnt/wsl/dev/openshift-central/tyk && claude --resume 3f5b37e7-...
```

The second line is copy-pasteable.

### Interactive picker

```bash
eval "$(claude-recent --pick)"
```

Opens an `fzf` picker. Type to filter (matches title or cwd), arrow keys to
navigate, **Enter** to print the resume command, **Esc** to cancel. The right
pane previews session details (summary, first prompt, model, event timeline,
resume command).

If you don't want to `eval`, just run `claude-recent --pick` and copy the
printed command yourself.

Requires `fzf` (`apt install fzf`).

## What gets logged

**Hook (live)** records per event:
`ts, distro, host, user, ppid, event, session_id, cwd, source, transcript,
prompt(first 200 chars)`. Prompts are truncated; only the first prompt of a
session becomes the displayed title.

**Backfill** records add: `summary` (when sourced from `sessions-index.json`),
`model`, `message_count`. The query CLI prefers `summary` over `prompt` when
showing a title, so freshly-logged sessions get nicer names later when Claude
writes a summary and you re-run `backfill.py`.

## Limitations

- **Friendly titles come from `sessions-index.json`** (Claude auto-generates a
  summary per session, e.g. "Rybbit deployment: Docker migration, ..."). Live
  sessions logged via the hook only show the first user prompt — the summary
  is added by Claude after-the-fact. Re-running `backfill.py` later picks up
  summaries for past sessions.
- **Per-WSL hooks and history.** You must run `install.sh` AND `backfill.py`
  in each distro. The shared index is unified, but each WSL's `~/.claude/` is
  separate.
- **Append-only log.** No automatic rotation. The file is small (~200 bytes
  per event) but truncate it manually if it ever bothers you.
- **DB sessions without local JSONL** (e.g. from a prior WSL install) get
  backfilled with cwd + last_activity but no title.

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
