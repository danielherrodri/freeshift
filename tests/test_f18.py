import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay import budget


class TestF18(unittest.TestCase):

    def test_available(self):
        self.assertTrue(budget.available(0, 1, 0, 1))
        self.assertFalse(budget.available(1, 1, 0, 1))
