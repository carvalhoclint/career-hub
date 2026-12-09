import unittest
from unittest.mock import patch

from worker import HEADERS, ApiError, collect, stage

ROW = ["Needs review", "Example Employer", "Analyst", "Rejection", "Rejected",
       "2026-12-07", "", "No specific reason given.", "", "gmail:123abc"]


class HandoffTest(unittest.TestCase):
    def test_only_pending_rows_and_no_application_or_approval_fields(self):
        approved = ["Approved", *ROW[1:]]
        rows, invalid, duplicates = collect([HEADERS, ROW, approved, ROW])
        self.assertEqual((len(rows), invalid, duplicates), (1, 0, 1))
        self.assertEqual(rows[0]["Source_Record_Key__c"], "gmail:123abc")
        self.assertNotIn("Job_Application__c", rows[0])
        self.assertNotIn("Approved_At__c", rows[0])

    def test_conflicts_are_not_staged(self):
        changed = ROW.copy()
        changed[7] = "Different note"
        self.assertEqual(collect([HEADERS, ROW, changed]), ([], 1, 1))

    def test_replay_only_ignores_unique_key_errors(self):
        with patch("worker.request", side_effect=ApiError(400, ["DUPLICATE_VALUE"])):
            self.assertEqual(stage("endpoint", "token", [ROW]), (0, 1))
        with patch("worker.request", side_effect=ApiError(403, ["INSUFFICIENT_ACCESS"])):
            with self.assertRaises(ApiError):
                stage("endpoint", "token", [ROW])


if __name__ == "__main__":
    unittest.main()
