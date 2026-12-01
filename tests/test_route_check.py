"""Tests for tools/route_check.py: how far a quest's spots are from a planned route."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

import common  # noqa: E402,F401  (puts the repo root on the path for config)
import route_check  # noqa: E402

Q = {"zones": {405: "Desolace", 215: "Mulgore"}, "zones_es": {405: "Desolace", 215: "Mulgore"}, "uimap": {}}


class RouteTest(unittest.TestCase):
    def test_points_in_a_row_in_one_zone_become_segments(self):
        route = route_check.build_route([(405, (10, 10)), (405, (30, 10)), (215, (50, 50)), (405, (70, 70))])
        # Two Desolace points in a row are one segment; a lone point is a segment onto itself.
        self.assertEqual(route[405], [((10, 10), (30, 10)), ((70, 70), (70, 70))])
        self.assertEqual(route[215], [((50, 50), (50, 50))])

    def test_distance_to_a_segment_is_to_its_nearest_point(self):
        self.assertAlmostEqual(route_check.seg_dist((20, 15), (10, 10), (30, 10)), 5)      # beside the middle
        self.assertAlmostEqual(route_check.seg_dist((40, 10), (10, 10), (30, 10)), 10)     # past the end
        self.assertAlmostEqual(route_check.seg_dist((13, 14), (10, 10), (10, 10)), 5)      # a lone point

    def test_closest_only_looks_at_zones_the_route_crosses(self):
        route = route_check.build_route([(405, (10, 10)), (405, (30, 10))])
        hit = route_check.closest({405: [(20, 30), (25, 12)], 215: [(20, 10)]}, route)
        self.assertEqual((round(hit[0], 1), hit[1], hit[2]), (2.0, 405, (25, 12)))
        self.assertIsNone(route_check.closest({215: [(20, 10)]}, route))

    def test_verdict_by_distance(self):
        on = route_check.verdict(Q, (4.0, 405, (25, 12)), {405: [(25, 12)]})
        near = route_check.verdict(Q, (15.0, 405, (25, 12)), {405: [(25, 12)]})
        far = route_check.verdict(Q, (40.0, 405, (25, 12)), {405: [(25, 12)]})
        self.assertEqual((on[0], near[0], far[0]), (0, 1, 2))
        self.assertIn("on route", on[1])
        self.assertIn("short detour", near[1])
        self.assertIn("off route", far[1])
        # Spots only in a zone the route never enters, and no spots at all.
        self.assertEqual(route_check.verdict(Q, None, {215: [(1, 1)]})[0], 2)
        self.assertEqual(route_check.verdict(Q, None, {}), (3, "no location data"))


if __name__ == "__main__":
    unittest.main()
