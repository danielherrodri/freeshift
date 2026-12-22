import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay import models


class TestF14(unittest.TestCase):

    def test_fits(self):
        self.assertEqual(models.fits({'memory': 2, 'context': 8}, 3, 6), True)
        self.assertEqual(models.fits({'memory': 2, 'context': 8}, 1, 6), False)
