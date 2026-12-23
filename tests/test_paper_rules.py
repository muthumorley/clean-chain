import unittest
from datetime import datetime

from cleanchain.scoring import score_shipment
from cleanchain.simulate import (clean_paperwork_truck, clean_truck,
                                 poland_germany_paper_trip, truck_4471)


def checks(r):
    return {f.check for f in r.paper_findings}


class PaperRuleTests(unittest.TestCase):
    def test_paper_trip_is_high_with_expected_reasons(self):
        r = score_shipment(poland_germany_paper_trip())
        self.assertEqual(r.band, "High")
        self.assertTrue({"no_arrival", "receipt_mismatch", "code_not_permitted",
                         "consent_window", "over_consent", "capacity_overrun",
                         "broker_chain"} <= checks(r))
        self.assertNotIn("carrier_unregistered", checks(r))

    def test_clean_paper_trail_adds_no_points(self):
        r = score_shipment(clean_paperwork_truck())
        self.assertEqual(r.paper_findings, [])
        self.assertEqual(r.band, "Low")
        self.assertAlmostEqual(r.score, score_shipment(clean_truck()).score, places=1)

    def test_old_shipments_unchanged(self):
        r = score_shipment(truck_4471())
        self.assertEqual(r.paper_findings, [])
        self.assertAlmostEqual(r.score, 87.7, places=1)

    def test_consent_window_boundaries(self):
        s = clean_paperwork_truck()
        s.paperwork.consent_end = datetime(2026, 11, 30)       # shipped 1 Dec
        self.assertIn("consent_window", checks(score_shipment(s)))

    def test_short_receipt_is_flagged_but_within_tolerance_is_not(self):
        s = clean_paperwork_truck()
        s.paperwork.receipt_tonnes = 12.0
        self.assertIn("receipt_mismatch", checks(score_shipment(s)))
        s.paperwork.receipt_tonnes = s.tonnes * 0.97
        self.assertNotIn("receipt_mismatch", checks(score_shipment(s)))

    def test_missing_inputs_skip_rules(self):
        s = clean_paperwork_truck()
        s.paperwork.permitted_waste_codes = None
        s.paperwork.facility_capacity_tonnes_year = None
        self.assertEqual(checks(score_shipment(s)), set())

    def test_no_tracker_data_for_delivered_load(self):
        s = clean_paperwork_truck()
        s.track = []
        self.assertIn("no_arrival", checks(score_shipment(s)))

    def test_score_capped_and_serialisable(self):
        r = score_shipment(poland_germany_paper_trip())
        self.assertLessEqual(r.score, 100.0)
        d = r.to_dict()
        self.assertTrue(all(p["reason"] for p in d["paper_findings"]))


if __name__ == "__main__":
    unittest.main()
