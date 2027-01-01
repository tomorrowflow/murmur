"""Run from podcastd/: python -m unittest discover tests"""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from chunk_manager import PART_GROWTH, split_into_chunks


def turns(*word_counts):
    return [{"speaker": "Alex", "text": " ".join(["word"] * n)} for n in word_counts]


def sizes(chunks):
    return [sum(len(t["text"].split()) for t in c) for c in chunks]


class SplitTests(unittest.TestCase):
    def test_without_first_words_fills_to_target(self):
        self.assertEqual(sizes(split_into_chunks(turns(*[30] * 10), 210)), [210, 90])

    def test_first_part_is_short_and_parts_grow_to_target(self):
        got = sizes(split_into_chunks(turns(*[10] * 100), 210, first_words=40))
        self.assertEqual(got[0], 40)
        self.assertEqual(max(got), 210)
        for a, b in zip(got, got[1:]):
            self.assertLessEqual(b, a * PART_GROWTH)

    def test_short_opening_turn_is_not_a_part_by_itself(self):
        self.assertEqual(sizes(split_into_chunks(turns(5, 45, 30, 30), 210, first_words=40))[0], 50)

    def test_keeps_every_turn_in_order(self):
        script = turns(*range(1, 60))
        chunks = split_into_chunks(script, 210, first_words=40)
        self.assertEqual([t for c in chunks for t in c], script)
        self.assertTrue(all(chunks))

    def test_turn_longer_than_the_limit_gets_its_own_part(self):
        self.assertEqual(sizes(split_into_chunks(turns(40, 300, 20), 210, first_words=40)), [40, 300, 20])

    def test_script_shorter_than_first_part(self):
        self.assertEqual(sizes(split_into_chunks(turns(10), 210, first_words=40)), [10])
        self.assertEqual(split_into_chunks([], 210, first_words=40), [])


if __name__ == "__main__":
    unittest.main()
