# Handoff: faster podcast audio, then streaming (server machine)

Written 2027-01-01 on the Mac. Pick up on the server that runs ComfyUI and podcastd.

## Goal

Podcasts should start playing within seconds, the way OpenClaw answers now do (Murmur 1.2.2).
Today the first sound takes about 1–2 minutes. The work has two steps, in this order:

1. **Faster without new parts** (podcastd only): fewer diffusion steps, a short first part,
   and two parts generated ahead.
2. **Real streaming**: a small custom ComfyUI node that sends audio to podcastd while
   VibeVoice is still generating it. podcastd passes it on to Murmur, and Murmur plays it as it
   arrives.

Do step 1, measure on the 3090, then decide on step 2.

## Where things stand

- Nothing is implemented yet. `main` is clean at the `make-dmg.sh` commit (after v1.2.2).
- The research is done (below). The user agreed to step 1 first, then the node.

## How podcast audio works today

Read [`docs/PODCAST_SPEC.md`](PODCAST_SPEC.md) for the protocol and the latency budget.
The facts that matter here:

- **Generation is in [`podcastd/audio_generator.py`](../podcastd/audio_generator.py).**
  - `_build_workflow()` posts a ComfyUI prompt that uses the Enemyx `VibeVoiceMultipleSpeakersNode`:
    `diffusion_steps: 20`, `cfg_scale: 1.3`, two `LoadAudio` voice references, then `SaveAudio`.
  - The finished WAV becomes an MP3, and podcastd sends `CHUNK_READY` with the URL.
- **Parts are cut by `split_into_chunks()`** in [`podcastd/chunk_manager.py`](../podcastd/chunk_manager.py),
  at `CHUNK_TARGET_WORDS` (210 words, set in [`podcastd/config.py`](../podcastd/config.py)).
- **Generating ahead happens in [`podcastd/main.py`](../podcastd/main.py).**
  `_start_prefetch` / `_prefetch_chunk` generate only the **next** part (`prefetch_idx = next_idx + 1`).
- **Speed:** `_MODEL_SECS_PER_CHAR` holds the measured generation speed per model on the 3090.
  Speech is about 15 characters per second, so a model needs more than 15 chars/s to play without gaps:

  | Model | chars/s | Fast enough? |
  |---|---|---|
  | Large Q8 | ~11 | No |
  | Large Q4 (`large-q4`, the default preset) | ~16 | Borderline |
  | 1.5B | ~29 | Yes |

- **Murmur downloads each part's MP3 and plays it with `AVAudioPlayer`** in
  [`Sources/PodcastManager.swift`](../Sources/PodcastManager.swift). It estimates the transcript
  highlight from character counts.
- **Podcasts are always English**, per [`podcastd/prompts/script_system.txt`](../podcastd/prompts/script_system.txt).

## Step 1: faster without new parts

1. **Diffusion steps:** in `_build_workflow()`, change `diffusion_steps` from 20 to 10 and make
   it configurable, for example `DIFFUSION_STEPS` in `config.py`.
   - Microsoft's default is 10 DPM-Solver++ steps; 20 is the Enemyx node's default.
   - Listen to both before keeping 10.
2. **Short first part:** make the first part small (about 2–3 lines of dialogue, roughly 40–60
   words), then use the normal size. Add an optional first-part size to `split_into_chunks()`
   and cover it with a test.
3. **Generate further ahead:** prefetch two parts instead of one. The GPU runs one prompt at a
   time, so this just keeps ComfyUI's queue full. Cancellation (`_cancel_prefetches`,
   `cancel_session_prompts`) must still cover every queued part.
4. **Measure:** run one podcast per model preset. Log the time to the first part and the
   seconds of generation per second of audio, and update `_MODEL_SECS_PER_CHAR`.
   - With 10 steps, is Q4 faster than speech?
   - That answer decides whether step 2 plays smoothly with the current cloned voices.

## Step 2: the streaming node

Verified from source on 2027-01-01:

- **VibeVoice can already stream.** The Enemyx node ships its own copy of VibeVoice.
  `vvembed/modular/modeling_vibevoice_inference.py` `generate()` accepts
  `audio_streamer: AudioStreamer` (from `vvembed/modular/streamer.py`), and `put()` receives
  each new audio piece while generating. The node's `_generate_with_vibevoice()` in
  `nodes/base_vibevoice.py` never passes one; it waits for `speech_outputs`.
  - Source: <https://github.com/Enemyx-net/VibeVoice-ComfyUI>, version 1.8.1 when checked.
- **ComfyUI lets a node talk to the client mid-run.** A node can send its own messages while
  it runs: `PromptServer.instance.send_sync(event, data, sid)` sends JSON, and bytes are also
  supported (see `server.py`, `send`/`send_json`).
  - podcastd already listens on `/ws?clientId=podcastd`.
  - podcastd's `_post_workflow()` does **not** send a `client_id` yet. Add `"client_id": "podcastd"`
    to the POST body so ComfyUI sends the messages only to podcastd.

Node design (about 150 lines, in a new folder such as `comfyui/murmur-vibevoice-stream/` in
this repo, copied into ComfyUI's `custom_nodes`):

- **Don't fork Enemyx.** At run time, take its class from ComfyUI's merged
  `nodes.NODE_CLASS_MAPPINGS["VibeVoiceMultipleSpeakersNode"]` and subclass it dynamically. That
  keeps its model loading, Q4/Q8 handling, attention options and voice-reference preparation.
  - Importing the folder `VibeVoice-ComfyUI` directly is fragile: the name has a hyphen, and
    custom nodes load alphabetically.
- **Override only `_generate_with_vibevoice()`.** Same inputs and seeding as Enemyx, plus:
  - Create an `AudioStreamer(batch_size=1)` and run `generate(..., audio_streamer=streamer)` in a thread.
  - Read the streamer's queue, group about 0.5 s of 24 kHz mono audio, and send each group:
    `send_sync("murmur.vibevoice.audio", {"prompt_id", "seq", "pcm"}, sid)`.
    Pick one encoding for `pcm` (base64 int16, or binary) and write it down.
  - Send a final `{"prompt_id", "done": true}`.
  - Still return the full waveform, so `SaveAudio`, the MP3 cache and replay keep working.
- **Interrupts:** keep Enemyx's behaviour (`stop_check_fn`,
  `comfy.model_management.throw_exception_if_processing_interrupted()`), and end the streamer on interrupt.
- **Memory:** the subclass instance loads its own model copy. Use only this node from podcastd,
  never both nodes, or two copies fill the 24 GB.

Then:

- **podcastd:** use the new node in `_build_workflow()`. Pass the `murmur.vibevoice.audio`
  messages on to Murmur. The current ComfyUI listener is `_ws_wait_for_completion()`. Keep
  `CHUNK_READY` with the finished MP3 for replay and caching.
- **Murmur:** play streamed PCM through an `AVAudioEngine` player node. Buffer a few seconds
  before starting and pause on underrun. Keep MP3 playback for cached parts.
  - This part is done on the Mac: build with `./build.sh`, test with `swift test`. See `CLAUDE.md`.

## Alternatives that were ruled out

- **A new VibeVoice model:** there is none for two hosts. Microsoft's 2026 VibeVoice releases
  are speech recognition (ASR, ASR-Streaming, BitNet).
- **VibeVoice-Realtime-0.5B:** about 300 ms to first sound, but:
  - One speaker at a time, so the hosts would be generated line by line and joined.
  - Preset voices only, no cloning. `en-Carter_man` exists; Alice doesn't (Emma or Grace instead).
  - English only.

  Revisit it only if step 2 is too slow on the 3090. Presets: `demo/voices/streaming_model` in
  <https://github.com/microsoft/VibeVoice>.
- **A separate streaming service next to ComfyUI:** rejected. It would load a second model copy
  onto the same GPU and duplicate queueing and cancelling.

## Rules for this repo

- Follow `CLAUDE.md`: no AI attribution in commits, and commit only specific paths.
- Never commit `.pi/`, `.pi-lens/` or `SHOOTING-SCRIPT.md`.
- Work on a feature branch. Merge, push and releases only when the user asks.
  Releases: `./scripts/make-dmg.sh` now builds first.
- Secrets live in `.env` on the server and in the Keychain on the Mac. Never print or commit them.

## Suggested skills

- `pstack:poteto-mode`: the work spans podcastd, a new node and Murmur.
- `pstack:architect`: before writing the node and the podcastd relay. Settle the message format
  and buffering first.
- `pstack:principle-explain-the-number`: when you measure generation speed in step 1.
- `pstack:tdd`: for the first-part split and prefetch-depth changes in podcastd.
- `run`: to run podcastd and ComfyUI and check a real podcast.
