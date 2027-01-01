"""Run from podcastd/: python -m unittest discover tests"""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from audio_generator import GeneratedAudio
from session import PodcastSession

A, B, C, D, E = ({"speaker": "Alex", "text": t} for t in "ABCDE")


class CutTests(unittest.TestCase):
    def setUp(self):
        self.s = PodcastSession(chunks=[[A], [B, C, D], [E]])
        self.s.chunk_audio_files = {i: GeneratedAudio(f"{i}.mp3") for i in range(3)}
        self.s.mark_chunk_delivered(0)
        self.s.mark_chunk_delivered(1)

    def test_lines_after_the_question_are_still_to_come(self):
        self.s.cut_current_chunk_after(0)
        self.assertEqual(self.s.delivered_lines, [A, B])
        self.assertEqual(self.s.remaining_chunks_flat(), [C, D, E])
        self.assertEqual(self.s.chunks, [[A], [B], [C, D], [E]])
        self.assertEqual(list(self.s.chunk_audio_files), [0])

    def test_question_during_the_last_line_changes_nothing(self):
        for line in (2, 99):
            self.s.cut_current_chunk_after(line)
        self.assertEqual(self.s.delivered_lines, [A, B, C, D])
        self.assertEqual(self.s.chunks, [[A], [B, C, D], [E]])
        self.assertEqual(len(self.s.chunk_audio_files), 3)


if __name__ == "__main__":
    unittest.main()
