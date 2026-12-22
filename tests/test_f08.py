import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay import redact


class TestF08(unittest.TestCase):

    def test_redact_diagnostic(self):
        result = redact.diagnostic('TEST', 'unit', 1)
        self.assertEqual(result, {'category': 'TEST', 'test': 'unit', 'code': 1})
