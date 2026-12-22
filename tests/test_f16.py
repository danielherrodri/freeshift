import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay import routing


class TestF16(unittest.TestCase):

    def test_priority(self):
        self.assertEqual(routing.priority({'id': 'a', 'score': 1, 'cost': 0, 'seconds': 2}), [-1, 0, 2, 'a'])
