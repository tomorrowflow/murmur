"""Passes audio on to Murmur while ComfyUI is still generating it.

Protocol (docs/PODCAST_SPEC.md §3.2.2): AUDIO_START, then AUDIO_DATA per piece,
then AUDIO_END. CHUNK_READY / INTERRUPT_READY with the finished MP3 follow."""
from __future__ import annotations

from collections.abc import Awaitable, Callable

# Receives the node's "murmur.vibevoice.audio" messages, in order.
AudioCallback = Callable[[dict], Awaitable[None]] | None


def relay(
    send: Callable[[dict], Awaitable[object]],
    session_id: str,
    chunk_index: int | None,
    transcript: list[dict],
) -> AudioCallback:
    """Return the callback for one part. `chunk_index` None is an interrupt answer."""
    part = {"session_id": session_id, "chunk_index": chunk_index}

    async def on_audio(message: dict) -> None:
        if message.get("done"):
            await send({"type": "AUDIO_END", **part})
            return
        if message["seq"] == 0:
            await send({
                "type": "AUDIO_START", **part,
                "sample_rate": message["sample_rate"],
                "transcript": transcript,
            })
        await send({"type": "AUDIO_DATA", **part, "seq": message["seq"], "pcm": message["pcm"]})

    return on_audio
