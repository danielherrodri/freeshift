import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay import privacy


class TestF05(unittest.TestCase):

    def test_classification(self):
        self.assertEqual(privacy.classification('public', 'public'), 'public')
        self.assertEqual(privacy.classification('private', 'public'), 'private')
