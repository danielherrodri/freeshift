import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay import contracts


class TestF04(unittest.TestCase):

    def test_repeated(self):
        self.assertEqual(contracts.repeated({'a': 1, 'b': 2}), ['b'])
        self.assertEqual(contracts.repeated({}), [])
