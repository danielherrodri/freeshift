import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay import contracts


class TestF20(unittest.TestCase):

    def test_contradictions_allow(self):
        self.assertEqual(contracts.contradictions(['a'], ['a']), ['a'])

    def test_contradictions_deny(self):
        self.assertEqual(contracts.contradictions([], []), [])
