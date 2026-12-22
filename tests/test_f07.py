import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay import context


class TestF07(unittest.TestCase):

    def test_isolated(self):
        self.assertTrue(context.isolated(['lo'], []))
        self.assertFalse(context.isolated(['eth0'], []))
