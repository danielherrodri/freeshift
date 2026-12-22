import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay import context


class TestF06(unittest.TestCase):

    def test_paths(self):
        self.assertEqual(context.paths(['a'], ['b']), ['a', 'b'])
        self.assertEqual(context.paths([], []), [])
