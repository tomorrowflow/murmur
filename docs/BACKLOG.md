# Murmur backlog

Improvements found while comparing Murmur with Monologue, Wispr Flow and Superwhisper
(December 2026), plus loose ends from building the features on `feature/dictation-modes-stats`.
The settings rework is done (sidebar with 13 pages, Hugging Face sign-in), and so are removing filler sounds without the LLM (Settings → Dictation → Cleanup), the LLM warning (Settings → Accounts: missing-model warning, Test button, a notification when the LLM fails), the mode picker while recording (Option+Tab), context for the cleanup (app, window or page title, and per mode the selection and clipboard), one Dictionary (config.json imported, Services menu entry) and an LLM model per mode; the rest is open.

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
| Feed dictionary words into Parakeet (FluidAudio CustomVocabulary, CTC keyword spotting) | medium | Fixes misheard names at the source instead of with find-and-replace. Needs an extra model. |
| A different speech model for each mode (the LLM per mode is done) | medium | Switching means loading a second 450 MB–1.6 GB model, either kept in memory or loaded at the start of each dictation (seconds). Worth it only for a mode in another language, e.g. Whisper for Japanese. |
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

- Option+Return (flip Return), Option+Tab (mode for one dictation) and Cmd+Opt+E (command mode) hotkeys.
- Learning from corrections in a real text field (needs Murmur's Accessibility permission).
- The Dictionary tab and the History right-click menu on screen.
