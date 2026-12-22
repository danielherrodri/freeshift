import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay import guidance


class TestGuidance(unittest.TestCase):

    def test_feedback(self):
        self.assertEqual(guidance.feedback('FORMAT'), 'Return code only.')

    def test_role_and_feedback_boundaries(self):
        self.assertIn("Bash", guidance.role("bash"))
        self.assertIn("Python", guidance.role("python"))
        self.assertEqual(guidance.feedback("TEST"), "Use the specified module name.")
        self.assertEqual(guidance.feedback("unknown"), "Check boundary conditions.")
