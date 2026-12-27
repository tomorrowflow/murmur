# Murmur backlog

Improvements found while comparing Murmur with Monologue, Wispr Flow and Superwhisper
(December 2026), plus loose ends from building the features on `feature/dictation-modes-stats`.
The settings rework is done (sidebar with 13 pages, Hugging Face sign-in); the rest is open.

## Done: settings rework

The settings grew to 11 tabs with features spread across them. Interactive sorter with the
current and proposed layout: https://claude.ai/artifact/N7hxtA4tH6etvNRYHrhCV4
(source: `Craft Anything/monologue/app/prototypes/murmur-settings-sorter.html`).

Problems the rework fixes:

- The "Settings" tab is model downloads (Parakeet, WhisperKit, Kokoro); Nemotron downloads
  from the Dictation tab instead.
- Voices live in two places: Kokoro under Audio Devices, NeuTTS under Read Aloud.
- Shortcuts mixes the keys with dictation behaviour (send Return, cleanup, maximum length,
  auto-stop), OpenClaw options and call capture.
- The LLM server sits under Read Aloud although dictation cleanup, translation, command mode
  and Claude recaps all use it. Draft Editing also sits under Read Aloud.
- The LAN API and approved hosts sit under Claude.
- The Hugging Face token is buried in the NeuTTS section.

Part of the rework: **Hugging Face sign-in without the command line.** An Accounts page with
"Sign in with Hugging Face…" that opens the token page with a read token prefilled, notices the
`hf_…` token on the clipboard, checks it (`/api/whoami-v2`), and checks access to the gated
NeuTTS repo so it can say "accept the terms first" before a download fails. The existing
"use token from hf auth login" stays as a second way in. Token stays in the Keychain.

## Next: dictation quality

| Idea | Size | Why |
|---|---|---|
| **Remove filler sounds without the LLM**: um, uh, uhm, er, erm, mm, mmm, hmm, ähm, äh, öhm, ehm, including stretched forms (ummm) | small | The cleanup prompt removes them, but only when LLM cleanup runs, which is off by default. A word-boundary filter in SharedModels (like `Backtrack`) with a setting, removing the comma next to the filler and fixing the capital after it. Leave ambiguous words (like, so, well, mhm meaning yes) to the LLM. |
| List the LLM server's models in Settings and warn when the chosen one stops answering | small | `minimax-m2.7:cloud` was retired on 9 Nov 2026 and every LLM feature failed silently for seven weeks. |
| Context for each mode: selected text, clipboard, app name | medium | Makes "reply to this" work in Mail and Slack. |
| Mode picker while recording | small | Override the mode once without changing settings. |
| Feed dictionary words into Parakeet (FluidAudio CustomVocabulary, CTC keyword spotting) | medium | Fixes misheard names at the source instead of with find-and-replace. Needs an extra model. |
| "Add to Murmur Dictionary" in the Services menu; move `config.json` replacements into the Dictionary tab | small | The dictionary lives in two places today. |
| Page title as context for the cleanup | small | The website already picks the mode. |
| A different speech model and LLM for each mode | medium | |
| Paste Nemotron's live text directly, skipping Parakeet | small | Only after checking Nemotron's accuracy on real dictations. |

## Later

| Idea | Size | Why |
|---|---|---|
| **Talk over Read Aloud to interrupt it**, including Claude Code recaps and OpenClaw | medium | Today you interrupt by double-tap-and-hold Left Option (or stop with Escape). Talking over playback needs the mic open during playback with echo cancellation (voice processing, tested in TestMicBleed) and voice activity detection, so the speakers' own voice doesn't trigger it. For recaps, an interruption could reply to Claude instead of asking about the text. |
| Keep headphone audio clear: record from the built-in mic while AirPods play | small | Avoids the Bluetooth profile switch (worse audio, 1–2 s start delay). |
| Summary and title after a captured call | small | Calls produce a transcript only. |
| Live transcription for calls | medium | Live text exists for dictation only. |
| Mouse-button triggers | small | |
| History in a database (GRDB/SQLite) instead of one JSON file | medium | The file has no cap and is rewritten on every save. |
| MCP server, webhooks, `murmur://` links | large | Lets Claude Code read calls and history. |
| Import from Superwhisper and Wispr Flow | medium | Mainly for people switching to Murmur. |
| Point and talk: circle things on screen while talking | large | |

## NeuTTS loose ends

- No speed setting (Kokoro reads at 1.15×); streaming synthesis not used yet.
- OpenClaw and Draft Editing still speak with Kokoro.
- Japanese voices hidden until the 107 MB dictionary can be downloaded.
- Read the NeuTTS Open License 1.1 before distributing Murmur.

## Needs a human check

- Option+Return (flip Return) and Cmd+Opt+E (command mode) hotkeys.
- Learning from corrections in a real text field (needs Murmur's Accessibility permission).
- The Dictionary tab and the History right-click menu on screen.
