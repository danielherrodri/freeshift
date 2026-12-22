import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay import scope


class TestF09(unittest.TestCase):

    def test_permitted(self):
        self.assertTrue(scope.permitted(['a'], ['a'], []))
        self.assertFalse(scope.permitted(['b'], ['a'], []))
