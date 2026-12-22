import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay import metrics


class TestF15(unittest.TestCase):

    def test_known_cost_none(self):
        self.assertEqual(metrics.known_cost([1, None]), None)

    def test_known_cost_three(self):
        self.assertEqual(metrics.known_cost([2, 1]), 3)
