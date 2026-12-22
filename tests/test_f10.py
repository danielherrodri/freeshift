import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay import judge


class TestF10(unittest.TestCase):

    def test_counts_match(self):
        self.assertEqual(judge.counts_match(1, 1, 0), True)
        self.assertEqual(judge.counts_match(0, 0, 0), False)
