import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay import recovery


class TestF17(unittest.TestCase):

    def test_recovery_strategy(self):
        self.assertEqual(recovery.strategy('PRIVACY', 1), 'block')
        self.assertEqual(recovery.strategy('TEST', 2), 'escalate')
