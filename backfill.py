#!/usr/bin/env python3
"""Backfill claude-recent index from local Claude Code history.

Sources, in order:
  1. ~/.claude/projects/*/sessions-index.json — has firstPrompt + summary
     (the "nice name" Claude generates per session) + canonical cwd
  2. ~/.claude/projects/*/*.jsonl — raw transcripts (most authoritative source
     of cwd, first user prompt, and recency from file mtime)
  3. ~/.claude/sessions.db — for sessions whose JSONL is no longer local

Safe to re-run: skips session_ids already present in the index.
Run once per WSL distro (each has its own ~/.claude/).
"""
import json
import os
import re
import sqlite3
import sys
from datetime import datetime, timezone
from pathlib import Path


def _load_dotenv(path: Path):
    """Populate os.environ from a .env file. Existing env vars win."""
    if not path.exists():
        return
    for raw in path.read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, _, val = line.partition("=")
        key = key.strip()
        val = val.strip()
        if (val.startswith('"') and val.endswith('"')) or (val.startswith("'") and val.endswith("'")):
            val = val[1:-1]
        os.environ.setdefault(key, val)


_load_dotenv(Path(__file__).resolve().parent / ".env")

UUID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")

HOME = Path(os.environ.get("HOME", "/root"))
SESSIONS_DB = HOME / ".claude" / "sessions.db"
PROJECTS = HOME / ".claude" / "projects"
DATA_DIR = Path(os.environ.get("CLAUDE_SESSIONS_DIR", "/mnt/wsl/dev/.claude-sessions"))
INDEX = DATA_DIR / "index.jsonl"
DISTRO = os.environ.get("WSL_DISTRO_NAME", "unknown")
USER = os.environ.get("USER", "unknown")
HOST = os.uname().nodename


def existing_session_ids():
    ids = set()
    if not INDEX.exists():
        return ids
    with INDEX.open() as f:
        for line in f:
            try:
                r = json.loads(line)
            except Exception:
                continue
            sid = r.get("session_id")
            if sid:
                ids.add(sid)
    return ids


def normalize_cwd(p):
    if not p:
        return None
    p = str(p)
    if not p.startswith("/"):
        p = "/" + p
    return p


def normalize_ts(ts):
    """Various Claude formats → ISO with Z."""
    if not ts:
        return None
    s = str(ts)
    # millis epoch
    if s.isdigit() and len(s) >= 10:
        try:
            return datetime.fromtimestamp(int(s) / 1000, tz=timezone.utc).strftime(
                "%Y-%m-%dT%H:%M:%S.%fZ"
            )[:-4] + "Z"
        except Exception:
            pass
    # already ISO-ish
    s = s.replace(" ", "T")
    if s.endswith("+00:00"):
        s = s[:-6] + "Z"
    return s


def write_record(out, *, sid, ts, cwd, title, transcript, model=None,
                 message_count=None, summary=None, source="backfill"):
    rec = {
        "ts": ts,
        "distro": DISTRO,
        "host": HOST,
        "user": USER,
        "ppid": None,
        "event": "Backfill",
        "session_id": sid,
        "cwd": cwd,
        "source": source,
        "transcript": transcript,
        "prompt": title,
        "summary": summary,
        "model": model,
        "message_count": message_count,
    }
    out.write(json.dumps(rec, ensure_ascii=False) + "\n")


META_PROMPT_PREFIXES = (
    "Context: This summary will be shown",  # summarizer sub-agent
    "Your task is to create a detailed summary",
    "<command-name>",
    "<system-reminder>",
    "<local-command-caveat>",
    "<bash-input>",
    "<bash-stdout>",
    "<bash-stderr>",
    "Caveat: The messages below were generated",
)


def is_real_user_session(entry):
    """Filter out sub-agents and internal summarizer sessions."""
    if entry.get("isSidechain"):
        return False
    fp = (entry.get("firstPrompt") or "").lstrip()
    if fp and fp.startswith(META_PROMPT_PREFIXES):
        return False
    # No firstPrompt and no summary means we know nothing useful — still keep it,
    # because the cwd + timestamp may still help the user locate a session.
    return True


def from_sessions_index(out, seen):
    added = 0
    skipped = 0
    if not PROJECTS.exists():
        return added, skipped
    for idx_file in PROJECTS.glob("*/sessions-index.json"):
        try:
            data = json.loads(idx_file.read_text())
        except Exception:
            continue
        for entry in data.get("entries", []):
            sid = entry.get("sessionId")
            if not sid or sid in seen:
                continue
            if not is_real_user_session(entry):
                skipped += 1
                seen.add(sid)
                continue
            cwd = normalize_cwd(entry.get("projectPath"))
            ts = entry.get("modified") or entry.get("created") or normalize_ts(entry.get("fileMtime"))
            ts = normalize_ts(ts)
            title = entry.get("firstPrompt")
            if title:
                title = title[:200]
            summary = entry.get("summary")
            transcript = entry.get("fullPath")
            write_record(
                out,
                sid=sid,
                ts=ts,
                cwd=cwd,
                title=title,
                transcript=transcript,
                message_count=entry.get("messageCount"),
                summary=summary,
                source="backfill:sessions-index",
            )
            seen.add(sid)
            added += 1
    return added, skipped


def first_user_prompt_streaming(path):
    """Open a JSONL and pull cwd + first non-sidechain, non-meta user prompt.

    Stops at the first match (typical files yield it within a dozen lines).
    """
    cwd = None
    title = None
    try:
        with path.open() as f:
            for line in f:
                try:
                    r = json.loads(line)
                except Exception:
                    continue
                if cwd is None and r.get("cwd"):
                    cwd = r["cwd"]
                if title is not None:
                    if cwd is not None:
                        break
                    continue
                if r.get("isSidechain"):
                    continue
                if r.get("type") != "user":
                    continue
                msg = r.get("message") or {}
                content = msg.get("content")
                text = None
                if isinstance(content, str):
                    text = content
                elif isinstance(content, list):
                    for c in content:
                        if isinstance(c, dict) and c.get("type") == "text":
                            text = c.get("text")
                            break
                if not text:
                    continue
                t = text.strip()
                if t.startswith(META_PROMPT_PREFIXES):
                    continue
                if t.startswith("[Request interrupted"):
                    continue
                title = t[:200]
                if cwd is not None:
                    break
    except Exception:
        pass
    return cwd, title


def from_jsonl_files(out, seen):
    added = 0
    skipped = 0
    if not PROJECTS.exists():
        return added, skipped
    for jsonl in PROJECTS.glob("*/*.jsonl"):
        name = jsonl.stem
        if not UUID_RE.match(name):
            # Sub-agent transcript (agent-XXX.jsonl) or other helper file
            skipped += 1
            continue
        sid = name
        if sid in seen:
            continue
        cwd, title = first_user_prompt_streaming(jsonl)
        if not cwd and not title:
            skipped += 1
            seen.add(sid)
            continue
        ts = datetime.fromtimestamp(jsonl.stat().st_mtime, tz=timezone.utc).strftime(
            "%Y-%m-%dT%H:%M:%S.%fZ"
        )[:-4] + "Z"
        write_record(
            out,
            sid=sid,
            ts=ts,
            cwd=normalize_cwd(cwd),
            title=title,
            transcript=str(jsonl),
            source="backfill:jsonl",
        )
        seen.add(sid)
        added += 1
    return added, skipped


def from_sessions_db(out, seen):
    added = 0
    if not SESSIONS_DB.exists():
        return added
    conn = sqlite3.connect(f"file:{SESSIONS_DB}?mode=ro", uri=True)
    conn.row_factory = sqlite3.Row
    rows = conn.execute(
        """
        SELECT id, project_path, file_path, last_activity, model, message_count
        FROM sessions
        WHERE last_activity IS NOT NULL
          AND last_activity != ''
          AND last_activity NOT LIKE '0001-01-01%'
        ORDER BY last_activity ASC
        """
    ).fetchall()
    for row in rows:
        sid = row["id"]
        if sid in seen:
            continue
        write_record(
            out,
            sid=sid,
            ts=normalize_ts(row["last_activity"]),
            cwd=normalize_cwd(row["project_path"]),
            title=None,
            transcript=row["file_path"],
            model=row["model"],
            message_count=row["message_count"],
            source="backfill:sessions-db",
        )
        seen.add(sid)
        added += 1
    conn.close()
    return added


def main():
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    seen = existing_session_ids()
    before = len(seen)

    with INDEX.open("a") as out:
        from_idx, skipped_idx = from_sessions_index(out, seen)
        from_jsonl, skipped_jsonl = from_jsonl_files(out, seen)
        from_db = from_sessions_db(out, seen)

    print(
        f"backfill: {from_idx} from sessions-index.json, "
        f"{from_jsonl} from raw JSONL, "
        f"{from_db} from sessions.db, "
        f"{skipped_idx + skipped_jsonl} sub-agents/internal skipped, "
        f"{before} already present"
    )


if __name__ == "__main__":
    main()
