import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay import report


class DecisionTests(unittest.TestCase):

    def test_decision_blocked(self):
        self.assertEqual(report.decision('blocked'), 'repair')

    def test_decision_running(self):
        self.assertEqual(report.decision('running'), 'wait')


class SummaryTests(unittest.TestCase):

    def test_waiting_status(self):
        self.assertEqual(report.summary({'status': 'waiting'})['decision'], 'human')

    def test_running_status(self):
        self.assertEqual(report.summary({'status': 'running'})['attempts'], [])
