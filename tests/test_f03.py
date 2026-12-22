import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay import contracts


class TestF03(unittest.TestCase):

    def test_missing_refs(self):
        self.assertEqual(contracts.missing_refs(['a', 'b'], ['b']), ['a'])
        self.assertEqual(contracts.missing_refs([], []), [])
