# Build your dictionary from past chats

Speech recognition misspells the same names and terms again and again: "cloud code" for
Claude Code, "open claw" for OpenClaw. Claude usually understands what you meant, so its
replies hold the right spelling. These steps turn your past messages into a dictionary file
that Murmur (Settings → Dictionary → Import…) and whishper-reloaded both import.

Murmur can do all of this itself (see [In Murmur](#in-murmur) at the end); the steps below
work on any computer and with any Claude.

## 1. Collect your messages on each computer

Copy [`scripts/collect-dictations.py`](../scripts/collect-dictations.py) to the computer and run it.
It needs Python 3.8 or later and nothing else.

```sh
python3 collect-dictations.py
```

It writes `murmur-dictations-<system>-<date>.jsonl` with the messages it finds in:

| Source | Where | Notes |
|---|---|---|
| Claude Code | `~/.claude/projects` | Claude Code keeps 30 days unless `cleanupPeriodDays` is set higher |
| claude.ai | an export zip | claude.ai → Settings → Privacy → Export data; add `--claude-export <zip>` |
| Murmur | `~/Documents/Murmur/transcription_history.json` | all your dictations, also into other apps |

Useful options: `--since 2026-10-01`, `--no-murmur`, `--no-claude-code`, `--out <file>`.

The file holds your messages and the start of each Claude reply. Nothing is sent anywhere.
Read it before you share it, and delete messages you don't want to give to Claude.

## 2. Ask Claude for the dictionary

In Claude Code, put the files in a folder, start `claude` there and paste the prompt below. On
claude.ai, attach the files to a new chat and paste the prompt. Haiku is enough; a larger
model finds a few more.

To extend the dictionary you already have, export it first (Murmur: Settings → Dictionary →
Export…) and add `dictionary.csv` to the files.

````text
The attached .jsonl files hold messages I dictated with speech recognition, one JSON object
per line after a header line. Fields: "text" is what was sent; "raw" (if present) is what
the speech model wrote before an LLM cleaned it up; "reply" is the start of Claude's answer;
"source" is claude-code, claude-ai or murmur.

Find the words and phrases the speech recognition got wrong, and write a dictionary for
them. Good evidence, strongest first:
1. The reply spells a name or term differently from the message ("cloud code" → "Claude Code").
2. "raw" and "text" differ in a way that fixes a name.
3. The same wrong spelling comes up in several messages where the meaning is clear.

Rules:
- Only misheard names, product names, technical terms and phrases. Not grammar, typos you
  made at a keyboard, or style.
- Keep a misheard spelling only if it can never mean anything else where I write. "cloud
  code" is fine for me; "cloud" alone is not, because I also mean a real cloud.
- Write each term the way its owner writes it (CLAUDE.md, GitHub, macOS).
- One misheard spelling belongs to one term only. Drop spellings that are one letter, contain
  "|", or are longer than 100 characters.
- If a dictionary.csv is attached, keep all of its rows, add new misheard spellings to the
  terms it has, and add new terms.

Read every file completely; if a file is large, read it in parts.

Answer with a CSV file named dictionary.csv and nothing else in it:
- Header: Term,Sounds like,Context
- Sounds like: the misheard spellings, separated by "|"
- Context: a few words on what the term is (a tool, a colleague, a company)
- Quote a field that contains a comma or a quote, doubling the quotes inside it.

After the file, list the 10 corrections with the best evidence, each with one message it
came from, so I can check them.
````

## 3. Import the file

Murmur: Settings → Dictionary → Import…. A word you have already gets the new misheard
spellings beside its own; a misheard spelling that belongs to another word is skipped and
named. whishper-reloaded: Dictionary → Import.

## In Murmur

Settings → Dictionary → **Learn misheard words** runs the same prompt with an LLM and puts what it
finds in **Suggestions**, where you add or dismiss each word (or all of them).

- **Learn with:** Claude (Haiku by default; add an Anthropic API key in Settings → Accounts) or
  the LLM server you use for cleanup.
- **Learn from History:** your dictations on this Mac.
- **Learn from Files…:** `.jsonl` files from `collect-dictations.py`, or from History → **Export
  for Dictionary…** on another Mac running Murmur.
- **Dictionary hook** (Settings → Claude Code → Hooks): Claude Code sends each prompt and answer
  to Murmur. Prompts that match a dictation from the last two hours are kept; typed prompts are
  ignored. Words you changed by hand before sending become suggestions right away; the rest is
  learned from in batches of 20.
- **Tidy Up…** (under Words) lets the LLM merge words that mean the same term. Murmur shows how
  many terms remain before it replaces anything, and keeps a copy of the old dictionary.
