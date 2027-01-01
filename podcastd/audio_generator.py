from __future__ import annotations

import asyncio
import json
import logging
import re
import uuid
from collections.abc import Awaitable, Callable
from pathlib import Path
from typing import NamedTuple

import httpx
import websockets

from audio_stream import AudioCallback
from config import cfg

# Type alias for progress callbacks: (elapsed_seconds, estimated_total_seconds)
ProgressCallback = Callable[[float, float], None] | None

log = logging.getLogger(__name__)


class ComfyJobFailed(RuntimeError):
    """ComfyUI reported that the prompt failed or was interrupted."""


# Client preset key → (comfyui_model_dir, quantize_llm)
# All models use "full precision" for quantize_llm since they are either
# full-precision checkpoints or pre-quantized (Q8/Q4) checkpoints.
MODEL_PRESETS: dict[str, tuple[str, str]] = {
    "large-fp": ("VibeVoice-Large", "full precision"),
    "large-q8": ("VibeVoice-Large-Q8", "full precision"),
    "large-q4": ("VibeVoice7b-low-vram", "full precision"),
    "1.5b-fp": ("VibeVoice-1.5B", "full precision"),
}
DEFAULT_PRESET = "large-q4"


# Rough generation speed: seconds per character of input text, by model.
# Measured 2027-01-01 on an RTX 3090 with a 217-word part at diffusion_steps=10,
# model already loaded. VibeVoice-Large was not re-measured (20-step value).
_MODEL_SECS_PER_CHAR: dict[str, float] = {
    "VibeVoice-Large": 0.138,        # ~7 chars/s, slowest
    "VibeVoice-Large-Q8": 0.095,     # ~10 chars/s, 1.5 s per second of audio
    "VibeVoice7b-low-vram": 0.039,   # ~26 chars/s, 0.64 s per second of audio
    "VibeVoice-1.5B": 0.0275,        # ~36 chars/s, 0.45 s per second of audio
}
_OVERHEAD_SECS = 5.0

# Models that generate faster than the audio plays. Only these can start with a
# short first part; the others would just stop more often.
_FASTER_THAN_SPEECH = {"VibeVoice7b-low-vram", "VibeVoice-1.5B"}


def first_chunk_words(model: str) -> int | None:
    """Size of the short first part for this model, or None for full-size parts."""
    return (cfg.FIRST_CHUNK_WORDS or None) if model in _FASTER_THAN_SPEECH else None


def estimate_generation_time(text: str, model: str) -> float:
    """Estimate audio generation time in seconds based on text length and model."""
    rate = _MODEL_SECS_PER_CHAR.get(model, 0.015)
    return len(text) * rate + _OVERHEAD_SECS


class GeneratedAudio(NamedTuple):
    filename: str
    # Line index → second at which it starts. Lines without a known start are missing.
    line_starts: dict[int, float] = {}

    def transcript(self, lines: list[dict]) -> list[dict]:
        """The lines for the client, with `start` where it is known."""
        return [
            {**line, "start": self.line_starts[i]} if i in self.line_starts else line
            for i, line in enumerate(lines)
        ]


def _tagged_lines(chunk: list[dict], host_a_name: str | None) -> list[tuple[str, str]]:
    host_a = host_a_name or cfg.HOST_A_NAME
    return [
        # The node would turn [pause] into silence and split the turn there.
        ("[1]:" if line["speaker"] == host_a else "[2]:", re.sub(r"\[pause(:\d+)?\]", " ", line["text"]).strip())
        for line in chunk
    ]


def format_for_vibevoice(chunk: list[dict], host_a_name: str | None = None) -> str:
    return "\n".join(f"{tag} {text}" for tag, text in _tagged_lines(chunk, host_a_name))


def turn_first_lines(chunk: list[dict], host_a_name: str | None = None) -> list[int]:
    """Index of the line each of the node's turns begins with.

    The node speaks consecutive lines of one speaker as one turn and skips empty lines."""
    first, previous = [], None
    for i, (tag, text) in enumerate(_tagged_lines(chunk, host_a_name)):
        if text:
            if tag != previous:
                first.append(i)
            previous = tag
    return first


def resolve_preset(preset: str | None) -> tuple[str, str]:
    """Resolve a preset key to (comfyui_model, quantize_llm)."""
    return MODEL_PRESETS.get(preset or DEFAULT_PRESET, MODEL_PRESETS[DEFAULT_PRESET])


def get_voice_refs() -> tuple[str | None, str | None]:
    """Return (speaker1_ref, speaker2_ref) filenames, checking uploads first."""
    input_dir = Path(cfg.COMFYUI_INPUT_DIR)
    ref1 = (
        "podcast_voice_speaker1.wav"
        if (input_dir / "podcast_voice_speaker1.wav").exists()
        else cfg.VOICE_REF_SPEAKER1
    )
    ref2 = (
        "podcast_voice_speaker2.wav"
        if (input_dir / "podcast_voice_speaker2.wav").exists()
        else cfg.VOICE_REF_SPEAKER2
    )
    return ref1, ref2


async def generate_audio(
    chunk: list[dict],
    seed: int | None = None,
    model: str | None = None,
    quantize_llm: str | None = None,
    on_progress: ProgressCallback = None,
    host_a_name: str | None = None,
    on_audio: AudioCallback = None,
) -> GeneratedAudio:
    """Generate audio for a script chunk via ComfyUI VibeVoice.

    Returns the output filename (available at ComfyUI's output dir) and, if ComfyUI
    has the streaming node, when each speaker turn starts.
    model/quantize_llm can be passed directly or resolved from a preset.
    on_progress(elapsed, estimated_total) is called periodically during generation.
    on_audio gets the audio while it is generated, if ComfyUI has the streaming node.
    Cancelling the calling task also takes the prompt out of ComfyUI.
    """
    seed = seed or cfg.VOICE_SEED_A
    model = model or cfg.CHUNK_MODEL
    quantize_llm = quantize_llm or "full precision"
    text = format_for_vibevoice(chunk, host_a_name=host_a_name)
    estimated_secs = estimate_generation_time(text, model)

    first_lines = turn_first_lines(chunk, host_a_name)
    line_starts: dict[int, float] = {}

    async def receive_audio(message: dict) -> None:
        starts = {
            first_lines[t["turn"]]: t["start"]
            for t in message.get("turns", []) if t["turn"] < len(first_lines)
        }
        line_starts.update(starts)
        if on_audio:
            await on_audio(message, starts)

    workflow = _build_workflow(text, seed, model, quantize_llm, node=await _speech_node())

    # ComfyUI sends the prompt's messages only to this client. One id per prompt:
    # ComfyUI drops the newer of two sockets that share an id when the older closes.
    client_id = f"podcastd-{uuid.uuid4().hex}"
    # Connect WS BEFORE posting workflow to avoid missing completion events
    ws_url = cfg.COMFYUI_BASE_URL.replace("http://", "ws://").replace("https://", "wss://") + f"/ws?clientId={client_id}"
    try:
        ws = await websockets.connect(ws_url, open_timeout=10)
    except Exception as e:
        log.warning("Could not open ComfyUI WS (%s), will use polling", e)
        ws = None

    # Our own id, so the prompt can be cancelled even while it is being posted.
    prompt_id = str(uuid.uuid4())
    finished = False
    try:
        await _post_workflow(workflow, prompt_id, client_id)
        filename = await _wait_for_completion(
            prompt_id, ws=ws, on_progress=on_progress, estimated_secs=estimated_secs, on_audio=receive_audio,
        )
        finished = True
    finally:
        if not finished:
            await _cancel_prompt(prompt_id)
        if ws:
            await ws.close()

    # Convert WAV → MP3 to reduce file size for network transfer
    mp3_filename = await _convert_to_mp3(filename)

    log.info("Audio generated: %s (seed=%d, model=%s)", mp3_filename, seed, model)
    return GeneratedAudio(mp3_filename, line_starts)


async def _cancel_prompt(prompt_id: str) -> None:
    """Take one prompt out of ComfyUI, queued or running.

    Always names the prompt: a bare /interrupt would stop whatever runs, which
    may be another session's podcast or someone's image job."""
    try:
        async with httpx.AsyncClient(timeout=5) as client:
            # Queue first: a prompt that starts in between is caught by /interrupt.
            await client.post(f"{cfg.COMFYUI_BASE_URL}/queue", json={"delete": [prompt_id]})
            await client.post(f"{cfg.COMFYUI_BASE_URL}/interrupt", json={"prompt_id": prompt_id})
        log.info("Cancelled ComfyUI prompt %s", prompt_id)
    except Exception:
        log.exception("Failed to cancel ComfyUI prompt %s", prompt_id)


async def _convert_to_mp3(wav_filename: str, bitrate: str = "128k") -> str:
    """Convert a WAV file in AUDIO_CACHE_DIR to MP3. Returns the MP3 filename.

    MP3 files are written to MP3_CACHE_DIR (writable) since AUDIO_CACHE_DIR
    (ComfyUI output) may be mounted read-only.

    Falls back to the original WAV if ffmpeg is not available or conversion fails.
    """
    cache_dir = Path(cfg.AUDIO_CACHE_DIR)
    wav_path = cache_dir / wav_filename
    # ComfyUI may place files in an audio/ subdirectory
    if not wav_path.exists():
        alt = cache_dir / "audio" / wav_filename
        if alt.exists():
            wav_path = alt

    mp3_dir = Path(cfg.MP3_CACHE_DIR)
    mp3_dir.mkdir(parents=True, exist_ok=True)
    mp3_filename = Path(wav_filename).with_suffix(".mp3").name
    mp3_path = mp3_dir / mp3_filename

    try:
        proc = await asyncio.create_subprocess_exec(
            "ffmpeg", "-y", "-i", str(wav_path),
            "-b:a", bitrate, "-map_metadata", "-1",
            str(mp3_path),
            stdout=asyncio.subprocess.DEVNULL,
            stderr=asyncio.subprocess.PIPE,
        )
        _, stderr = await proc.communicate()
        if proc.returncode != 0:
            log.warning("ffmpeg conversion failed (rc=%d): %s", proc.returncode, stderr.decode()[:200])
            return wav_filename
        wav_size = wav_path.stat().st_size
        mp3_size = mp3_path.stat().st_size
        log.info("Converted %s → %s (%.1f MB → %.1f KB, %.0f%% smaller)",
                 wav_filename, mp3_filename,
                 wav_size / 1_048_576, mp3_size / 1024,
                 (1 - mp3_size / wav_size) * 100)
        return mp3_filename
    except FileNotFoundError:
        log.warning("ffmpeg not found — serving uncompressed WAV")
        return wav_filename
    except Exception:
        log.exception("MP3 conversion failed — serving uncompressed WAV")
        return wav_filename


STREAMING_NODE = "MurmurVibeVoiceStream"  # comfyui/murmur-vibevoice-stream in this repo
PLAIN_NODE = "VibeVoiceMultipleSpeakersNode"
_streaming_node_seen = False


async def _speech_node() -> str:
    """The streaming node if ComfyUI has it, else Enemyx's plain one.

    Never both at once: each holds its own copy of the model on the GPU."""
    global _streaming_node_seen
    if not _streaming_node_seen:
        try:
            async with httpx.AsyncClient(timeout=10) as client:
                resp = await client.get(f"{cfg.COMFYUI_BASE_URL}/object_info/{STREAMING_NODE}")
            _streaming_node_seen = resp.status_code == 200 and STREAMING_NODE in resp.json()
        except Exception as e:
            log.warning("Could not ask ComfyUI for the streaming node (%s)", e)
        if not _streaming_node_seen:
            log.info("ComfyUI has no %s node: audio won't be streamed", STREAMING_NODE)
    return STREAMING_NODE if _streaming_node_seen else PLAIN_NODE


def _build_workflow(
    text: str, seed: int, model: str, quantize_llm: str = "full precision", node: str = PLAIN_NODE,
) -> dict:
    """Build the ComfyUI API workflow payload.

    Nodes:
      3 → LoadAudio (speaker 1 voice reference)
      4 → LoadAudio (speaker 2 voice reference)
      1 → `node` (voice-cloned from reference samples)
      2 → SaveAudio
    """
    ref1, ref2 = get_voice_refs()

    return {
        "prompt": {
            "3": {
                "class_type": "LoadAudio",
                "inputs": {
                    "audio": ref1,
                },
            },
            "4": {
                "class_type": "LoadAudio",
                "inputs": {
                    "audio": ref2,
                },
            },
            "1": {
                "class_type": node,
                "inputs": {
                    "text": text,
                    "model": model,
                    "attention_type": "auto",
                    "quantize_llm": quantize_llm,
                    "free_memory_after_generate": False,
                    "diffusion_steps": cfg.DIFFUSION_STEPS,
                    "seed": seed,
                    "cfg_scale": 1.3,
                    "use_sampling": False,
                    "speaker1_voice": ["3", 0],
                    "speaker2_voice": ["4", 0],
                },
            },
            "2": {
                "class_type": "SaveAudio",
                "inputs": {
                    "filename_prefix": "podcast",
                    "audio": ["1", 0],
                },
            },
        }
    }


async def _post_workflow(workflow: dict, prompt_id: str, client_id: str) -> None:
    async with httpx.AsyncClient(timeout=30) as client:
        resp = await client.post(
            f"{cfg.COMFYUI_BASE_URL}/prompt",
            json={**workflow, "prompt_id": prompt_id, "client_id": client_id},
        )
        if resp.status_code != 200:
            log.error("ComfyUI rejected workflow: %s", resp.text)
        resp.raise_for_status()

    log.info("Queued ComfyUI prompt: %s", prompt_id)


async def _wait_for_completion(
    prompt_id: str,
    ws=None,
    timeout: float = 300,
    on_progress: ProgressCallback = None,
    estimated_secs: float = 30,
    on_audio: Callable[[dict], Awaitable[None]] | None = None,
) -> str:
    """Monitor ComfyUI via WebSocket for real-time progress. Returns output filename.

    Falls back to HTTP polling if the WebSocket connection fails or wasn't provided.
    """
    if ws:
        try:
            return await _ws_wait_for_completion(prompt_id, ws, timeout, on_progress, estimated_secs, on_audio)
        except ComfyJobFailed:
            raise
        except Exception as ws_err:
            log.warning("ComfyUI WS monitor failed (%s), falling back to polling", ws_err)
    return await _poll_until_complete(prompt_id, timeout)


async def _ws_wait_for_completion(
    prompt_id: str,
    ws,
    timeout: float,
    on_progress: ProgressCallback,
    estimated_secs: float = 30,
    on_audio: Callable[[dict], Awaitable[None]] | None = None,
) -> str:
    """Listen on pre-connected ComfyUI WebSocket for progress and completion events.

    Sends elapsed-time progress updates every 3 seconds since ComfyUI's
    VibeVoice node does not report intermediate diffusion steps.
    """
    t0 = asyncio.get_event_loop().time()
    done = asyncio.Event()
    result: list[str] = []  # holds filename on success
    error: list[Exception] = []  # holds error on failure

    async def _listen():
        async for raw in ws:
            if isinstance(raw, bytes):
                continue
            try:
                msg = json.loads(raw)
            except json.JSONDecodeError:
                continue

            msg_type = msg.get("type")
            data = msg.get("data", {})

            if data.get("prompt_id") != prompt_id:
                continue

            if msg_type == "murmur.vibevoice.audio":
                if on_audio:
                    await on_audio(data)

            elif msg_type == "progress":
                # Legacy ComfyUI progress with step/max
                elapsed = asyncio.get_event_loop().time() - t0
                if on_progress:
                    on_progress(elapsed, estimated_secs)

            elif msg_type == "executing" and data.get("node") is None:
                # Sent once per prompt, after its history entry is written.
                try:
                    result.append(await _fetch_output(prompt_id))
                except Exception as e:
                    error.append(e)
                done.set()
                return

            elif msg_type == "execution_error":
                error.append(ComfyJobFailed(
                    f"ComfyUI prompt {prompt_id} failed: {data.get('exception_message', 'unknown error')}"
                ))
                done.set()
                return

            elif msg_type == "execution_interrupted":
                error.append(ComfyJobFailed(f"ComfyUI prompt {prompt_id} was interrupted"))
                done.set()
                return

        # WS closed without completion
        error.append(RuntimeError(f"ComfyUI WebSocket closed before prompt {prompt_id} completed"))
        done.set()

    async def _tick_progress():
        """Send elapsed-time progress updates every 3 seconds."""
        while not done.is_set():
            await asyncio.sleep(3)
            if done.is_set():
                break
            elapsed = asyncio.get_event_loop().time() - t0
            if on_progress:
                on_progress(elapsed, estimated_secs)

    listener = asyncio.create_task(_listen())
    ticker = asyncio.create_task(_tick_progress())

    try:
        await asyncio.wait_for(done.wait(), timeout=timeout)
    except asyncio.TimeoutError:
        raise TimeoutError(f"ComfyUI prompt {prompt_id} timed out after {timeout}s")
    finally:
        listener.cancel()
        ticker.cancel()

    if error:
        raise error[0]
    return result[0]


async def _fetch_output(prompt_id: str) -> str:
    """Fetch the output filename from ComfyUI history after completion.

    Retries briefly since history may not be populated immediately after
    the WS signals completion.
    """
    for attempt in range(5):
        async with httpx.AsyncClient(timeout=10) as client:
            resp = await client.get(f"{cfg.COMFYUI_BASE_URL}/history/{prompt_id}")
            resp.raise_for_status()
            history = resp.json()

        entry = history.get(prompt_id, {})
        status = entry.get("status", {})
        if status.get("status_str") == "error":
            raise RuntimeError(f"ComfyUI prompt {prompt_id} failed")
        outputs = entry.get("outputs", {})
        for node_id, node_out in outputs.items():
            if "audio" in node_out:
                return node_out["audio"][0]["filename"]

        # Outputs not ready yet — wait briefly and retry
        if attempt < 4:
            await asyncio.sleep(0.5)

    raise RuntimeError(f"No audio output found in ComfyUI history for prompt {prompt_id}")


async def _poll_until_complete(prompt_id: str, timeout: float = 300) -> str:
    """Fallback: poll ComfyUI /history until the prompt completes."""
    elapsed = 0.0
    interval = 2.0

    async with httpx.AsyncClient(timeout=30) as client:
        while elapsed < timeout:
            resp = await client.get(f"{cfg.COMFYUI_BASE_URL}/history/{prompt_id}")
            resp.raise_for_status()
            history = resp.json()

            if prompt_id in history:
                entry = history[prompt_id]
                status = entry.get("status", {})
                if status.get("status_str") == "error" or not entry.get("outputs"):
                    raise RuntimeError(f"ComfyUI prompt {prompt_id} was interrupted or failed")
                outputs = entry.get("outputs", {})
                for node_id, node_out in outputs.items():
                    if "audio" in node_out:
                        return node_out["audio"][0]["filename"]
                raise RuntimeError(f"No audio output found in ComfyUI result: {outputs}")

            await asyncio.sleep(interval)
            elapsed += interval

    raise TimeoutError(f"ComfyUI prompt {prompt_id} timed out after {timeout}s")
