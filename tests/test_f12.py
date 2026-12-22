import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay import scope


class TestF12(unittest.TestCase):

    def test_conflict(self):
        self.assertEqual(scope.conflict({'read': [], 'write': ['a']}, {'read': ['a'], 'write': []}), True)
