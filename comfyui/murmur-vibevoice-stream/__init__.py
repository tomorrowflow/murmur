"""ComfyUI node: VibeVoice multi-speaker speech that is sent out while it is generated.

Same inputs and output as VibeVoiceMultipleSpeakersNode from Enemyx's
VibeVoice-ComfyUI, which must be installed and does the actual work. While it
runs, the client that queued the prompt gets these WebSocket messages:

    {"type": "murmur.vibevoice.audio", "data": {
        "prompt_id": str, "seq": int,        # counts up from 0
        "sample_rate": 24000, "pcm": str,    # base64, mono, int16 little-endian
        "turns": [{"turn": int, "start": float}]}}  # only if a turn begins in this piece
    {"type": "murmur.vibevoice.audio", "data": {
        "prompt_id": str, "seq": int, "done": true}}

`turn` counts speaker turns from 0, and `start` is its first sample in seconds from
the beginning of the audio. Consecutive lines of one speaker are one turn.

The pcm pieces joined together are exactly the audio the node returns. Nothing
is sent when the prompt has no client_id, or when ComfyUI answers from its cache.
"""
import base64
import functools

import comfy.model_management
import nodes
import torch
from comfy_execution.utils import get_executing_context
from server import PromptServer

EVENT = "murmur.vibevoice.audio"
SAMPLE_RATE = 24000
GROUP_SAMPLES = SAMPLE_RATE // 2  # 0.5 s per message

BASE_NODE = "VibeVoiceMultipleSpeakersNode"


class Sender:
    """Numbers and sends the audio of one prompt, in groups of GROUP_SAMPLES."""

    def __init__(self, prompt_id, client_id):
        self.prompt_id = prompt_id
        self.client_id = client_id
        self.seq = 0
        self.pending = []
        self.pending_samples = 0
        self.pending_turns = []
        self.turns = 0
        self.total_samples = 0

    def begin_turn(self):
        self.pending_turns.append({"turn": self.turns, "start": round(self.total_samples / SAMPLE_RATE, 3)})
        self.turns += 1

    def add(self, samples):
        self.pending.append(samples)
        self.pending_samples += samples.numel()
        self.total_samples += samples.numel()
        if self.pending_samples >= GROUP_SAMPLES:
            self.flush()

    def flush(self):
        if not self.pending:
            return
        pcm = (torch.cat(self.pending).clamp(-1, 1) * 32767).round().to(torch.int16)
        turns = {"turns": self.pending_turns} if self.pending_turns else {}
        self.pending, self.pending_samples, self.pending_turns = [], 0, []
        self._send(
            sample_rate=SAMPLE_RATE, pcm=base64.b64encode(pcm.numpy().astype("<i2").tobytes()).decode(), **turns,
        )

    def done(self):
        self.flush()
        self._send(done=True)

    def _send(self, **data):
        # send_sync only hands the message to ComfyUI's event loop, so it is
        # safe from the worker thread and doesn't slow generation down.
        PromptServer.instance.send_sync(EVENT, {"prompt_id": self.prompt_id, "seq": self.seq, **data}, self.client_id)
        self.seq += 1


class Streamer:
    """What VibeVoice's generate() expects as `audio_streamer`, for a batch of one.

    generate() calls put() in its own loop, about every 0.13 s of audio. The base
    node makes one generate() call per turn, so each needs a fresh Streamer."""

    def __init__(self, sender):
        self.sender = sender
        self.finished_flags = [False]  # generate() stops once this is set

    def put(self, audio_chunks, sample_indices):
        # The base node only notices an interrupt between turns.
        comfy.model_management.throw_exception_if_processing_interrupted()
        if self.sender and not self.finished_flags[0] and len(audio_chunks):
            self.sender.add(audio_chunks[0].detach().float().cpu().flatten())

    def end(self, sample_indices=None):
        self.finished_flags[0] = True


def _streaming_class():
    """Subclass the installed base node. Done at run time because custom nodes
    load alphabetically and this folder may come first."""
    base = nodes.NODE_CLASS_MAPPINGS.get(BASE_NODE)
    if base is None:
        raise RuntimeError(f"{BASE_NODE} not found: install VibeVoice-ComfyUI by Enemyx")

    class StreamingNode(base):
        sender = None

        def _generate_with_vibevoice(self, *args, **kwargs):
            if self.sender:
                self.sender.begin_turn()
            generate = self.model.generate
            # Shadow the method for this one call, so the base node's own code runs unchanged.
            self.model.generate = functools.partial(generate, audio_streamer=Streamer(self.sender))
            try:
                return super()._generate_with_vibevoice(*args, **kwargs)
            finally:
                del self.model.generate

    return StreamingNode


class MurmurVibeVoiceStream:
    CATEGORY = "VibeVoiceWrapper"
    RETURN_TYPES = ("AUDIO",)
    RETURN_NAMES = ("audio",)
    FUNCTION = "run"
    DESCRIPTION = "VibeVoice multi-speaker speech, sent to the client while it is generated."

    def __init__(self):
        self.node = None

    @classmethod
    def INPUT_TYPES(cls):
        base = nodes.NODE_CLASS_MAPPINGS.get(BASE_NODE)
        return base.INPUT_TYPES() if base else {"required": {}}

    def run(self, **inputs):
        if self.node is None:
            self.node = _streaming_class()()
        client_id = PromptServer.instance.client_id
        sender = Sender(get_executing_context().prompt_id, client_id) if client_id else None
        self.node.sender = sender
        result = self.node.generate_speech(**inputs)
        if sender:
            sender.done()
        return result


NODE_CLASS_MAPPINGS = {"MurmurVibeVoiceStream": MurmurVibeVoiceStream}
NODE_DISPLAY_NAME_MAPPINGS = {"MurmurVibeVoiceStream": "VibeVoice Multiple Speakers (streaming)"}
