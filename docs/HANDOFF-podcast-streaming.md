# Handoff: streamed podcast audio and exact highlighting in Murmur (Mac)

Updated 2027-01-01 on the server. The server side is built; what is left is the Mac app.

## Server side

- podcastd uses 10 diffusion steps and a short first part that grows.
- A cancelled podcast takes only its own job out of ComfyUI.
- Every speaker turn comes with its exact start time, and a question can name the line it came at.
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

## To do: highlight and scrolling like Read Aloud

Today `scheduleLineAdvancement` guesses line times from character counts over the whole part and
stretches them by 7 % (`lineAdvanceDelayFactor`). Measured on 8 parts, the highlight was typically 1.7 s off and up
to 4.4 s, nearly always late. The server now sends exact times: `PODCAST_SPEC.md` §3.2.3.

1. **Use the exact start of each turn**, from `line_starts` while streaming and from `start` in the
   transcript otherwise. A turn starts 0.2–0.7 s before its first word.
2. **Highlight sentence by sentence.** Split each line with the splitter the other overlays use and
   spread the sentences over the turn by character count. A line without `start` belongs to the turn before it.
   The turn ends at the next known start, or at the end of the part. While that isn't known yet, assume
   about 15 characters per second.
3. **Follow the playback position** (a timer of about 0.1 s) instead of scheduling one timer per line.
   Pausing, buffering and resuming then need no special handling. Part 0 has 0.4 s of silence in front when
   played from its MP3.
4. **Match the look of Read Aloud and OpenClaw:** scroll the active sentence to `.center` (today `.top`),
   highlight only the sentence, fade the ones already spoken. Keep the speaker name once per turn.
5. Keep today's estimate, without the 7 %, for parts that have no start times at all.

The timing (starts, sentences and position → active sentence) fits in `SharedSources/` with tests.

## To do: questions at the exact turn

Send `at_line` with `INTERRUPT`: the last line of the turn being spoken. Leave it out while an answer is
playing. The server then treats the rest of the part as not yet heard. Cut the cached audio and
transcript of that part where playback stopped, or replay and export repeat what comes again later.

Put the sample buffering (order, start and resume thresholds, skipping) in `SharedSources/` so
`swift test` can cover it. Build with `./build.sh`.

## Rules for this repo

- Follow `CLAUDE.md`: no AI attribution in commits, and commit only specific paths.
- Never commit `.pi/`, `.pi-lens/` or `SHOOTING-SCRIPT.md`.
- Work on the branch `feature/podcast-faster-start`. Merge, push and releases only when the user asks.
