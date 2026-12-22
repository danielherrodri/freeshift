import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay import contracts


class TestF02(unittest.TestCase):

    def test_within_bounds(self):
        self.assertTrue(contracts.within_bounds(2, 10))
        self.assertFalse(contracts.within_bounds(4, 1201))
