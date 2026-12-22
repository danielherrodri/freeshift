import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay import evidence


class TestF13(unittest.TestCase):

    def test_reconcile(self):
        self.assertEqual(evidence.reconcile('c', 'b', 'c'), 'complete')
        self.assertEqual(evidence.reconcile('b', 'b', None), 'retry')
