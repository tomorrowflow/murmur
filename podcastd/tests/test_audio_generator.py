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
from config import cfg
from fake_comfyui import FakeComfyUI

LINES = [{"speaker": "Alex", "text": "Hello there."}]


async def never_ends(prompt_id, send):
    await asyncio.sleep(3600)


class ComfyTestCase(unittest.IsolatedAsyncioTestCase):
    async def serve(self, script):
        comfy = FakeComfyUI(script)
        url = await comfy.start()
        self.addAsyncCleanup(comfy.stop)
        for patch in (
            mock.patch.object(cfg, "COMFYUI_BASE_URL", url),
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
        name = await asyncio.wait_for(generate_audio(LINES), 5)
        self.assertEqual(name, comfy.posted[0]["prompt_id"] + ".flac")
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


if __name__ == "__main__":
    unittest.main()
