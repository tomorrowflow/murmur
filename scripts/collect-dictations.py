#!/usr/bin/env python3
"""Collect what you said to Claude and to Murmur, to find the words speech recognition gets wrong.

Writes one JSON Lines file. Give it, together with the prompt in docs/DICTIONARY-FROM-CHATS.md,
to Claude; it answers with a dictionary CSV that Murmur and whishper-reloaded import.

Sources, each used when it is found:
  - Claude Code transcripts in ~/.claude/projects (or $CLAUDE_CONFIG_DIR/projects)
  - claude.ai exports (Settings > Privacy > Export data), given with --claude-export
  - Murmur's dictation history, ~/Documents/Murmur/transcription_history.json

Each record holds your message and the start of Claude's reply, because the reply usually
spells the words you meant. Nothing is sent anywhere; read the file before you share it.

Needs Python 3.8 or later and nothing else. Runs on macOS, Linux and Windows.

  python3 collect-dictations.py
  python3 collect-dictations.py --since 2026-10-01 --claude-export ~/Downloads/data-2026-12-31.zip
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import platform
import sys
import zipfile
from pathlib import Path

FORMAT = "murmur-dictations"
VERSION = 1
REPLY_CHARS = 800      # of Claude's reply kept as evidence
MAX_TEXT = 6000        # longer messages are mostly pasted logs or code, not speech
MIN_TEXT = 12
# Seconds between 1970 and 2001, the reference date of Murmur's (Foundation's) timestamps.
APPLE_EPOCH = 978307200


def iso(value) -> str | None:
    if isinstance(value, (int, float)):
        return dt.datetime.fromtimestamp(value, dt.timezone.utc).isoformat(timespec="seconds")
    return value if isinstance(value, str) else None


def parse_time(value: str | None) -> dt.datetime | None:
    if not value:
        return None
    try:
        return dt.datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None


def spoken(text: str) -> bool:
    """A message a person could have dictated: not a command, tool output or paste."""
    t = text.strip()
    if len(t) < MIN_TEXT or len(t) > MAX_TEXT:
        return False
    # Claude Code wraps slash commands, hook output and reminders in tags.
    return not t.startswith(("<", "Caveat:", "[Request interrupted", "This session is being continued"))


def block_text(content) -> str:
    """Text of a message; tool results, images and pasted files are left out."""
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "\n".join(b.get("text", "") for b in content
                         if isinstance(b, dict) and b.get("type") == "text").strip()
    return ""


def has_tool_result(content) -> bool:
    return isinstance(content, list) and any(
        isinstance(b, dict) and b.get("type") == "tool_result" for b in content)


# ---------- Claude Code ----------

def claude_code(claude_dir: Path):
    projects = claude_dir / "projects"
    if not projects.is_dir():
        return
    for path in sorted(projects.glob("*/*.jsonl")):
        pending = None  # a user message waiting for the reply
        try:
            lines = path.open(encoding="utf-8", errors="replace")
        except OSError:
            continue
        with lines:
            for line in lines:
                try:
                    entry = json.loads(line)
                except json.JSONDecodeError:
                    continue
                kind = entry.get("type")
                if kind not in ("user", "assistant") or entry.get("isSidechain") or entry.get("isMeta"):
                    continue
                content = (entry.get("message") or {}).get("content")
                if kind == "user":
                    if has_tool_result(content):
                        continue  # the conversation goes on inside Claude's turn
                    if pending:
                        yield pending
                    text = block_text(content)
                    pending = {"source": "claude-code", "time": entry.get("timestamp"),
                               "text": text, "reply": ""} if spoken(text) else None
                elif pending is not None and len(pending["reply"]) < REPLY_CHARS:
                    reply = block_text(content)
                    if reply:
                        pending["reply"] = (pending["reply"] + "\n" + reply).strip()[:REPLY_CHARS]
        if pending:
            yield pending


# ---------- claude.ai export ----------

def claude_ai(export: Path):
    if export.suffix == ".zip":
        with zipfile.ZipFile(export) as archive:
            name = next((n for n in archive.namelist() if n.endswith("conversations.json")), None)
            if not name:
                print(f"  {export}: no conversations.json inside", file=sys.stderr)
                return
            conversations = json.loads(archive.read(name))
    else:
        conversations = json.loads(export.read_text(encoding="utf-8"))
    for conversation in conversations:
        messages = conversation.get("chat_messages") or []
        for i, message in enumerate(messages):
            if message.get("sender") != "human":
                continue
            text = message.get("text") or block_text(message.get("content"))
            if not spoken(text):
                continue
            reply = ""
            if i + 1 < len(messages) and messages[i + 1].get("sender") == "assistant":
                nxt = messages[i + 1]
                reply = (nxt.get("text") or block_text(nxt.get("content")))[:REPLY_CHARS]
            yield {"source": "claude-ai", "time": message.get("created_at"), "text": text, "reply": reply}


# ---------- Murmur ----------

def murmur(history: Path):
    for entry in json.loads(history.read_text(encoding="utf-8")):
        if entry.get("kind", "transcript") != "transcript":
            continue
        text = entry.get("text") or ""
        if not spoken(text):
            continue
        timestamp = entry.get("timestamp")
        record = {"source": "murmur",
                  "time": iso(timestamp + APPLE_EPOCH) if isinstance(timestamp, (int, float)) else None,
                  "text": text}
        raw = entry.get("rawText")
        if raw and raw != text:
            record["raw"] = raw   # what the speech model wrote, before the cleanup
        if entry.get("sourceAppName"):
            record["app"] = entry["sourceAppName"]
        yield record


def main() -> int:
    home = Path.home()
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", type=Path, help="file to write (default: murmur-dictations-<system>-<date>.jsonl)")
    parser.add_argument("--since", help="only messages from this date on, YYYY-MM-DD")
    parser.add_argument("--claude-dir", type=Path,
                        default=Path(os.environ.get("CLAUDE_CONFIG_DIR", home / ".claude")))
    parser.add_argument("--claude-export", type=Path, action="append", default=[],
                        help="claude.ai export, the .zip or its conversations.json (repeatable)")
    parser.add_argument("--murmur-history", type=Path, default=home / "Documents/Murmur/transcription_history.json")
    parser.add_argument("--no-claude-code", action="store_true")
    parser.add_argument("--no-murmur", action="store_true")
    args = parser.parse_args()

    since = dt.datetime.fromisoformat(args.since).replace(tzinfo=dt.timezone.utc) if args.since else None
    sources = []
    if not args.no_claude_code:
        sources.append(("Claude Code", claude_code(args.claude_dir)))
    for export in args.claude_export:
        sources.append((f"claude.ai export {export.name}", claude_ai(export.expanduser())))
    if not args.no_murmur and args.murmur_history.expanduser().is_file():
        sources.append(("Murmur history", murmur(args.murmur_history.expanduser())))

    seen: set[str] = set()
    records = []
    for label, found in sources:
        count = 0
        try:
            for record in found:
                when = parse_time(record.get("time"))
                if since and when and when < since:
                    continue
                key = " ".join(record["text"].split()).lower()
                if key in seen:
                    continue   # resumed sessions repeat their messages
                seen.add(key)
                records.append({k: v for k, v in record.items() if v})
                count += 1
        except (OSError, ValueError, zipfile.BadZipFile) as error:
            print(f"  {label}: could not read ({error})", file=sys.stderr)
        print(f"  {label}: {count} messages", file=sys.stderr)

    if not records:
        print("Nothing found. See --help for where the script looks.", file=sys.stderr)
        return 1
    out = args.out or Path(f"murmur-dictations-{platform.system().lower()}-{dt.date.today():%Y-%m-%d}.jsonl")
    with out.open("w", encoding="utf-8") as f:
        header = {"format": FORMAT, "version": VERSION,
                  "created": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
                  "records": len(records)}
        f.write(json.dumps(header, ensure_ascii=False) + "\n")
        for record in sorted(records, key=lambda r: r.get("time") or ""):
            f.write(json.dumps(record, ensure_ascii=False) + "\n")
    chars = sum(len(r["text"]) for r in records)
    print(f"Wrote {len(records)} messages ({chars:,} characters) to {out}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
