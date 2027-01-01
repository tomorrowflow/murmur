"""Run from podcastd/: python -m unittest discover tests"""
import asyncio
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import audio_generator
from audio_generator import ComfyJobFailed, generate_audio
from audio_stream import relay
from config import cfg
from fake_comfyui import FakeComfyUI

LINES = [{"speaker": "Alex", "text": "Hello there."}]


async def never_ends(prompt_id, send):
    await asyncio.sleep(3600)


class ComfyTestCase(unittest.IsolatedAsyncioTestCase):
    async def serve(self, script, nodes=()):
        comfy = FakeComfyUI(script, nodes)
        url = await comfy.start()
        self.addAsyncCleanup(comfy.stop)
        for patch in (
            mock.patch.object(cfg, "COMFYUI_BASE_URL", url),
            mock.patch.object(audio_generator, "_streaming_node_seen", False),
            mock.patch.object(audio_generator, "_convert_to_mp3", mock.AsyncMock(side_effect=lambda f: f)),
        ):
            patch.start()
            self.addCleanup(patch.stop)
        return comfy

    async def until(self, condition):
        async with asyncio.timeout(3):
            while not condition():
                await asyncio.sleep(0.01)


class CancelTests(ComfyTestCase):
    async def test_returns_the_output_file(self):
        async def quick(prompt_id, send):
            await asyncio.sleep(0.05)

        comfy = await self.serve(quick)
        audio = await asyncio.wait_for(generate_audio(LINES), 5)
        self.assertEqual(audio.filename, comfy.posted[0]["prompt_id"] + ".flac")
        self.assertEqual(comfy.calls, [])

    async def test_cancelling_stops_only_its_own_prompt(self):
        comfy = await self.serve(never_ends)
        mine = asyncio.create_task(generate_audio(LINES))
        await self.until(lambda: len(comfy.running) == 1)
        my_id = comfy.posted[0]["prompt_id"]
        other = asyncio.create_task(generate_audio(LINES))
        await self.until(lambda: len(comfy.running) == 2)

        mine.cancel()
        with self.assertRaises(asyncio.CancelledError):
            await mine
        await self.until(lambda: my_id not in comfy.running)

        self.assertEqual(comfy.calls, [("queue", {"delete": [my_id]}), ("interrupt", {"prompt_id": my_id})])
        self.assertEqual(len(comfy.running), 1)
        self.assertFalse(other.done())
        other.cancel()
        await asyncio.gather(other, return_exceptions=True)

    async def test_prompt_interrupted_by_someone_else_fails_at_once(self):
        comfy = await self.serve(never_ends)
        task = asyncio.create_task(generate_audio(LINES))
        await self.until(lambda: comfy.running)
        next(iter(comfy.running.values())).cancel()
        with self.assertRaises(ComfyJobFailed):
            await asyncio.wait_for(task, 2)


async def speaks(prompt_id, send):
    for seq, pcm in enumerate(["AAAA", "BBBB"]):
        await send("murmur.vibevoice.audio", seq=seq, sample_rate=24000, pcm=pcm)
    await send("murmur.vibevoice.audio", seq=2, done=True)


class StreamTests(ComfyTestCase):
    async def test_relays_audio_in_order_before_the_file_is_returned(self):
        comfy = await self.serve(speaks, nodes=[audio_generator.STREAMING_NODE])
        sent = []

        async def send(data):
            sent.append(data)

        await asyncio.wait_for(generate_audio(LINES, on_audio=relay(send, "s1", 3, LINES)), 5)
        part = {"session_id": "s1", "chunk_index": 3}
        self.assertEqual(sent, [
            {"type": "AUDIO_START", **part, "sample_rate": 24000, "transcript": LINES},
            {"type": "AUDIO_DATA", **part, "seq": 0, "pcm": "AAAA"},
            {"type": "AUDIO_DATA", **part, "seq": 1, "pcm": "BBBB"},
            {"type": "AUDIO_END", **part},
        ])
        self.assertEqual(comfy.posted[0]["prompt"]["1"]["class_type"], audio_generator.STREAMING_NODE)

    async def test_maps_turns_to_transcript_lines(self):
        async def two_turns(prompt_id, send):
            await send("murmur.vibevoice.audio", seq=0, sample_rate=24000, pcm="A", turns=[{"turn": 0, "start": 0.0}])
            await send("murmur.vibevoice.audio", seq=1, sample_rate=24000, pcm="B", turns=[{"turn": 1, "start": 7.25}])

        await self.serve(two_turns, nodes=[audio_generator.STREAMING_NODE])
        # Two lines of one speaker are one turn, so the second has no start of its own.
        lines = [{"speaker": s, "text": "Hi."} for s in ("Alex", "Alex", "Jordan")]
        sent = []

        async def send(data):
            sent.append(data)

        audio = await asyncio.wait_for(generate_audio(lines, on_audio=relay(send, "s1", 0, lines)), 5)
        self.assertEqual([d.get("line_starts") for d in sent if d["type"] == "AUDIO_DATA"],
                         [[{"line": 0, "start": 0.0}], [{"line": 2, "start": 7.25}]])
        self.assertEqual([t.get("start") for t in audio.transcript(lines)], [0.0, None, 7.25])
        self.assertNotIn("start", lines[0])  # the script itself, which the LLM sees, stays clean

    def test_turns_skip_empty_lines_and_ignore_pause_marks(self):
        lines = [{"speaker": s, "text": t} for s, t in
                 [("Alex", "One [pause:500] two."), ("Jordan", "[pause]"), ("Alex", "Three."), ("Jordan", "Four.")]]
        self.assertEqual(audio_generator.turn_first_lines(lines), [0, 3])
        self.assertNotIn("pause", audio_generator.format_for_vibevoice(lines))

    async def test_uses_the_plain_node_when_the_streaming_one_is_missing(self):
        async def silent(prompt_id, send):
            pass

        comfy = await self.serve(silent)
        await asyncio.wait_for(generate_audio(LINES), 5)
        self.assertEqual(comfy.posted[0]["prompt"]["1"]["class_type"], audio_generator.PLAIN_NODE)


if __name__ == "__main__":
    unittest.main()
