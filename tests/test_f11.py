import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay import evidence


class TestF11(unittest.TestCase):

    def test_empty(self):
        self.assertEqual(evidence.next_attempt([], 't'), 1)
