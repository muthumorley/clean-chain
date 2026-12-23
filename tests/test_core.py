import unittest

from cleanchain.geo import haversine_km, point_to_polyline_km
from cleanchain.models import LatLon
from cleanchain.route_check import check_route
from cleanchain.scoring import score_shipment
from cleanchain.simulate import DECLARED, DUBLIN, PLANT, clean_truck, spoofed_truck, truck_4471


class GeoTests(unittest.TestCase):
    def test_haversine_matches_known_distance(self):
        # Dublin-Berlin great-circle distance is about 1,317 km
        berlin = LatLon(52.5200, 13.4050)
        self.assertAlmostEqual(haversine_km(DUBLIN, berlin), 1317, delta=10)

    def test_dublin_to_plant_distance(self):
        self.assertTrue(1500 < haversine_km(DUBLIN, PLANT) < 1600)

    def test_point_on_route_has_zero_distance(self):
        self.assertAlmostEqual(point_to_polyline_km(DECLARED[1], DECLARED), 0.0, places=3)


class RouteTests(unittest.TestCase):
    def test_4471_has_unplanned_stop_of_3h40(self):
        r = check_route(truck_4471())
        self.assertIsNotNone(r.unplanned_stop)
        self.assertAlmostEqual(r.longest_unplanned_stop_h, 3 + 40 / 60, delta=0.3)
        self.assertTrue(5 < r.unplanned_stop.km_from_declared_route < 12)

    def test_clean_truck_has_no_unplanned_stop(self):
        r = check_route(clean_truck())
        self.assertIsNone(r.unplanned_stop)
        self.assertLess(r.max_deviation_km, 1.0)

    def test_empty_track_is_handled(self):
        s = clean_truck()
        s.track = []
        r = check_route(s)
        self.assertEqual(r.stops, [])


class ScoreTests(unittest.TestCase):
    def test_ranking_4471_above_clean(self):
        self.assertGreater(score_shipment(truck_4471()).score,
                           score_shipment(clean_truck()).score + 40)

    def test_4471_is_high_and_clean_is_low(self):
        self.assertEqual(score_shipment(truck_4471()).band, "High")
        self.assertEqual(score_shipment(clean_truck()).band, "Low")

    def test_spoofed_and_invalid_paperwork_are_flagged(self):
        r = score_shipment(spoofed_truck())
        self.assertIn("paperwork not valid", r.flags)
        self.assertTrue(any("not authenticated" in f for f in r.flags))

    def test_score_capped_at_100_and_explainable(self):
        r = score_shipment(spoofed_truck())
        self.assertLessEqual(r.score, 100.0)
        self.assertEqual(len(r.findings), 4)
        self.assertTrue(all(f.reason for f in r.findings))

    def test_missing_destination_result_is_flagged_not_crashing(self):
        s = truck_4471()
        s.site_changes = [c for c in s.site_changes if c.site_id != "DEST"]
        r = score_shipment(s)
        self.assertIn("destination satellite result missing", r.flags)


if __name__ == "__main__":
    unittest.main()
