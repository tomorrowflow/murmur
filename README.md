<div align="center">
  <img src="docs/media/icon.png" width="128" height="128" alt="Murmur icon" />
  <h1>Murmur</h1>
  <p><strong>Talk to your Mac, and let it talk back.</strong><br/>
  Local dictation that fits each app, and a voice loop for working with Claude Code.</p>

  [![Latest release](https://img.shields.io/github/v/release/tomorrowflow/murmur)](https://github.com/tomorrowflow/murmur/releases/latest)
  ![macOS 14.4+](https://img.shields.io/badge/macOS-14.4%2B-brightgreen)
  [![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

  <a href="https://github.com/tomorrowflow/murmur/releases/latest"><strong>Download the latest DMG</strong></a>
</div>

---

Murmur is a menu bar app for macOS. Hold a key, speak, and your words appear in whatever app you were in: cleaned up, spelled your way, and written in the style that app needs. Speech recognition runs on your Mac. An LLM of your choice, local or remote, does the cleanup.

Murmur also works the other way round. It reads text aloud, speaks Claude Code's replies when a turn finishes, and opens the microphone so you can answer straight into the terminal the reply came from. You can stay in the flow without looking at the screen.

<!-- MEDIA 1: hero screencast (see docs/media/README.md) -->

## Why Murmur

Dictation apps such as Wispr Flow, Superwhisper, Monologue and VoiceInk made talking to your computer fast. Murmur shares their basics (local models, modes per app, a personal dictionary) and adds three things:

- **Your voice, your Mac.** Audio is transcribed on the device with Parakeet or WhisperKit. The cleanup goes to an LLM server you choose (Ollama, LM Studio, oMLX, llama.cpp or any OpenAI-compatible endpoint). No account, no subscription, no word limit.
- **A loop, not a one-way street.** Murmur speaks as well as listens: recaps of Claude Code turns, any selected text, interactive podcasts. Each one can hand straight back to the microphone.
- **Made for working with agents.** Claude Code hooks, voice replies that land in the right terminal pane, auto-approval with an audit trail, agent skills that shape a dictation mode, and a local HTTP API for your own tools.

## How it works

1. **Double-tap and hold Right Option** (or press ⌘⌥C) in any app. You hear a tone, the recording overlay or a small indicator at your text cursor appears, and you can start speaking.
2. **Speak.** Live text shows what Murmur hears. Press Space to keep recording hands-free, Option+Tab to pick a different mode, or Escape to cancel.
3. **Release.** Parakeet transcribes on your Mac, usually in well under a second. Murmur removes filler words, applies your dictionary and, for longer dictations, lets the LLM clean up the text in the mode that fits the app.
4. **The text is pasted** into the window you started in, even if you have switched apps in the meantime.

## Features

### Dictation

- **Push-to-talk anywhere.** Double-tap Right Option and hold, or tap twice to toggle. Space switches to hands-free while you hold. Every shortcut can be changed.
- **On-device recognition.** Parakeet v2 (English) and v3 (25 languages), or WhisperKit. Gemini can step in as a cloud fallback if you add a key.
- **Live text** while you speak, from Nemotron streaming. It is English-only, so when you speak another language Murmur says so and shows your text when you stop.
- **Cleanup by an LLM** for dictations longer than five seconds: punctuation, filler words, false starts. Say "scratch that" to drop the sentence before it. Optional translation into another language.
- **The right target, every time.** The window you started in receives the text. In Safari and other apps the indicator follows the actual input field. Optionally, Murmur presses Return after pasting (Option+Return toggles it while you record).
- **Cancel safely.** Escape discards a recording. You can choose to keep cancelled dictations in History.

### Modes per app and website

- A mode rewrites your dictation with its own instructions when you dictate into one of its apps or websites. Email, Messaging, Coding and Notes come ready to switch on. A website match beats an app match.
- Each mode can use its own LLM and can see the selected text or the clipboard if you allow it.
- **Agent skills in modes.** Point a mode at a skill from `~/.claude/skills`, a Claude Code plugin or `~/.agents/skills`, for example a "match my style" skill for email. Its instructions and the reference files you choose are added to the prompt. A checker script from the skill can review each draft, and the LLM then gets one round to fix what it found.
- Option+Tab steps through the modes for a single dictation.

### Dictionary

- **Words** the recognizer keeps mishearing: "cloud code" becomes "Claude Code". Parakeet also listens for these words while transcribing.
- **Snippets**: say a short cue and Murmur inserts the full text.
- **Suggestions** learned from corrections you make after pasting.
- Add a word from any app: select it, then right-click → Services → Add to Murmur Dictionary.

### Voice replies for Claude Code

- A Claude Code `Stop` hook sends each finished turn to Murmur. Murmur reads a spoken version aloud (code blocks, paths and hashes removed, or rewritten by the LLM) and then opens the microphone for your answer.
- Your answer goes to the terminal that Claude Code runs in, also when several sessions work in parallel. Recaps queue up and never talk over each other.
- In the Rex terminal, Murmur types into the exact pane in the background, also for Claude Code running in tmux or over ssh.
- Optional `PreToolUse` hook: auto-approve tool requests and log every one under History → Approvals.
- Claude Code on another machine can call back over your LAN once you approve its address.

### Read aloud and edit by voice

- **Read selected text aloud** (⌘⌥S) with Kokoro or NeuTTS, both on-device, or Gemini Live. NeuTTS has 22 voices in 9 languages and can clone a voice from 5–8 seconds of recording.
- Sentence highlighting, pause, mute, and questions in the middle of reading: ask by voice, hear the answer, and the reading continues.
- **Command mode** (⌘⌥E): select text, say what to change ("make this friendlier", "turn it into a list"), and the result replaces the selection.
- **Podcast mode** (⌘⌥P): turn a URL, PDF or text into a two-host podcast. Interrupt with a question and the hosts answer it. Needs the `podcastd` backend.
- **Draft editing** (⌘⌥D): listen to a Markdown file paragraph by paragraph in TextMate or Obsidian and edit it by speaking.

### More

- **History** of every dictation, recap, podcast and approval, with the target app, mode and length. Copy & Close puts the text on the clipboard and returns you to your app. Clean Up Again reruns the cleanup, with any mode.
- **Stats**: words dictated, speaking pace, time saved, streak.
- **Call capture** (⌘⌥H): record a call's system audio and microphone and transcribe it afterwards.
- **OpenClaw**: a voice assistant over WebSocket with its own overlay.
- **Headphones stay untouched.** With AirPods connected, Murmur records from the Mac's microphone, so your music keeps playing in full quality. On speakers it mutes playback while you speak, or pauses Music and Spotify if you prefer.

<!-- MEDIA 2–7: feature screenshots (see docs/media/README.md) -->

## Install

1. Download `Murmur-<version>.dmg` from the [latest release](https://github.com/tomorrowflow/murmur/releases/latest). It is signed and notarized.
2. Drag Murmur to Applications and open it.
3. Allow **Microphone** and **Accessibility** when asked. Accessibility is what lets Murmur paste into other apps.
4. In **Settings → Models**, download Parakeet. Optionally add Kokoro or NeuTTS for reading aloud, and Nemotron for live text.
5. In **Settings → Accounts**, enter your LLM server for the cleanup and modes. Without one, Murmur pastes the plain transcript.

### Requirements

- macOS 14.4 or later, Apple silicon recommended
- Optional: an OpenAI-compatible LLM server (Ollama, LM Studio, oMLX, llama.cpp, …)
- Optional: a Hugging Face account that has accepted the [NeuTTS Mini 1](https://huggingface.co/neuphonic/neutts-mini-1) terms, for NeuTTS voices
- Optional: a Gemini API key, for cloud TTS and a transcription fallback

### Build from source

Requires Xcode 15 or later and CMake (`brew install cmake`).

```bash
git clone --recurse-submodules https://github.com/tomorrowflow/murmur.git
cd murmur
./build.sh                 # builds, signs, installs to /Applications and starts Murmur
swift test                 # unit tests
./scripts/make-dmg.sh      # DMG; notarized when a Developer ID and notary profile are set up
```

`build.sh` signs with the best identity it finds (Developer ID, Apple Development, a local certificate, or ad hoc). With a stable identity, macOS keeps the Microphone, Accessibility and Keychain permissions across rebuilds.

To use Gemini, copy `.env.example` to `.env` and set `GEMINI_API_KEY`.

## Keyboard shortcuts

| Shortcut | Action |
|---|---|
| Right Option, double-tap and hold | Dictate (release to paste); tap twice to toggle |
| Space, while holding | Keep recording hands-free |
| Option+Tab, while recording | Pick a mode for this dictation |
| Option+Return, while recording | Press Return after pasting, or not |
| Escape | Cancel the recording or stop reading |
| ⌘⌥C | Dictate |
| ⌘⌥E | Command mode: edit the selected text by voice |
| ⌘⌥S | Read the selected text aloud |
| ⌘⌥V | Paste the last transcription |
| ⌘⌥A | History |
| ⌘⌥D | Draft editing |
| ⌘⌥H | Capture a call |
| ⌘⌥P | Podcast |
| ⌘⌥O | OpenClaw |
| Left Option, double-tap | Interrupt reading, a podcast or OpenClaw with a question |

Change them in **Settings → General**.

## Claude Code setup

Open **Settings → Claude Code → Hooks** and click **Install**:

- The **recap hook** copies `scripts/claude-code/recap.sh` to `~/.claude/hooks/murmur-recap.sh` and adds it as a `Stop` hook. The script walks up the process tree so Murmur can find the terminal Claude Code runs in.
- The **tool approval hook** adds a `PreToolUse` hook that calls Murmur directly.

Murmur edits `~/.claude/settings.json` in place, keeps your other settings, and saves the previous file as `settings.json.murmur-backup`. **Uninstall** removes only Murmur's entries. Restart running Claude Code sessions afterwards.

<details>
<summary>What the hooks look like, and remote machines</summary>

```json
{
  "hooks": {
    "Stop": [
      { "hooks": [{ "type": "command", "command": "\"/Users/you/.claude/hooks/murmur-recap.sh\"" }] }
    ],
    "PreToolUse": [
      { "hooks": [{ "type": "http", "url": "http://127.0.0.1:7878/api/v1/claude/permission-check", "timeout": 10 }] }
    ]
  }
}
```

With **Auto-approve tool requests** on, the endpoint answers `allow` and logs the call to History → Approvals. With it off, it answers `ask` and Claude Code shows its usual prompt.

For Claude Code on another machine, turn on **Expose HTTP API to LAN** in Settings → Network and point the hooks at your Mac's address. The first request from a new address shows up in Settings → Network; approve it once. Murmur remembers up to 10 approved hosts.

</details>

## Local HTTP API

Murmur listens on `127.0.0.1:7878`.

| Method | Path | Purpose |
|---|---|---|
| `GET` | `/api/v1/health` | Health check |
| `POST` | `/api/v1/read-aloud` | Speak text in the Read Aloud overlay; optional `autoRecordAfter`, `preprocess`, `sourcePids` |
| `POST` | `/api/v1/claude/permission-check` | Target of the Claude Code `PreToolUse` hook |
| `POST` | `/api/v1/transcribe` | Transcribe audio files (`filePath` or `files`) |
| `POST` | `/api/v1/capture/{start,stop}` | Start or stop a call capture |
| `GET` | `/api/v1/capture/status` | Call capture state |
| `GET` | `/api/v1/draft/status` | Draft editing state |
| `POST` | `/api/v1/draft/{start,stop,navigate,pause,resume}` | Draft editing control |

## Project layout

| Path | Contents |
|---|---|
| `Sources/` | The app: menu bar, hotkeys, overlays, settings, managers |
| `SharedSources/` | Recording, transcription, TTS, modes, skills, dictionary |
| `podcastd/` | Podcast backend (Python, Docker Compose) |
| `Murmur.tmbundle/`, `murmur-obsidian-plugin/` | Draft editing in TextMate and Obsidian |
| `scripts/` | Claude Code hook, DMG packaging |
| `tests/` | Unit tests and diagnostic tools |

`CLAUDE.md` gives a deeper tour of the architecture.

## Acknowledgements

Murmur started as a fork of [ykdojo/super-voice-assistant](https://github.com/ykdojo/super-voice-assistant) and has grown a long way since. It builds on [FluidAudio](https://github.com/FluidInference/FluidAudio) (Parakeet, Kokoro, Nemotron), [WhisperKit](https://github.com/argmaxinc/WhisperKit), [NeuTTS](https://github.com/neuphonic/neutts) and [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts).

## License

[MIT](LICENSE)
