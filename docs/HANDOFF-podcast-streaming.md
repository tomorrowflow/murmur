# Handoff: play streamed podcast audio in Murmur (Mac)

Updated 2027-01-01 on the server. The server side is built; what is left is the Mac app.

## Server side

- podcastd uses 10 diffusion steps and a short first part that grows.
- A cancelled podcast takes only its own job out of ComfyUI.
- The node `comfyui/murmur-vibevoice-stream/` sends audio while VibeVoice generates it, and podcastd
  passes it on to clients that ask for it. Message format: [`PODCAST_SPEC.md`](PODCAST_SPEC.md) §3.2.2.

Measured on the 3090 with Large Q4 at 10 steps:

| | Result |
|---|---|
| Start of generation to first audio, model loaded | 1.3 s |
| Start of generation to first audio, model not loaded | 10 s |
| Question sent to first audio of the answer (includes the LLM) | 4.6 s |
| Generation time per second of audio, whole parts | about 0.6 s |
| Buffer needed to play without gaps | 0 s (on the server itself, without the network) |

Large and Large Q8 generate slower than they play, so streamed playback will stop and buffer.

## To do in `Sources/PodcastManager.swift`

1. Send `"stream_audio": true` in `INGEST`.
2. Handle `AUDIO_START`, `AUDIO_DATA` and `AUDIO_END` in `handleServerMessage`.
3. Play the part that is due through an `AVAudioEngine` player node. Start after about 1 s of audio,
   pause when the buffer runs dry, and resume at about 1 s again. Parts are generated ahead, so most
   of them will be complete before they are due.
4. Keep `AVAudioPlayer` for parts that have their MP3: replay, seeking back and export.

Things that are easy to miss:

- **`CHUNK_READY` arrives while the same part is playing from the stream.** Cache the MP3, but don't
  restart the part. `storeDownloadedChunk` and `startPlayingChunk` start playback today.
- **`SESSION_CREATED` now comes before any audio**, so the buffering watchdog starts earlier. Count
  `AUDIO_DATA` as progress, or it will re-request the stream while a cold model loads.
- **A part cut off by a question never gets its MP3.** Keep the samples received so far as that part's
  audio. Otherwise `hasAllChunksCached` stays false and export has a hole.
- **After a reconnect an unfinished part starts again from `seq` 0.** The seed is fixed, so the audio is
  the same: skip the samples already played.
- **Ignore `AUDIO_*` for parts while listening or waiting for an answer**, as `CHUNK_READY` is today.
  `chunk_index: null` is the answer itself; `INTERRUPT_READY` must not play it a second time.
- **The transcript highlight needs the part's length**, which isn't known until `AUDIO_END`. Estimate
  about 15 characters per second until then.

Put the sample buffering (order, start and resume thresholds, skipping) in `SharedSources/` so
`swift test` can cover it. Build with `./build.sh`.

## Rules for this repo

- Follow `CLAUDE.md`: no AI attribution in commits, and commit only specific paths.
- Never commit `.pi/`, `.pi-lens/` or `SHOOTING-SCRIPT.md`.
- Work on the branch `feature/podcast-faster-start`. Merge, push and releases only when the user asks.
