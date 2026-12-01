"""Tests for inventory.classify: vendor, auction, keep or turn in, and why."""
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

import common  # noqa: E402,F401  (puts the repo root on the path for config)
import config  # noqa: E402
import inventory  # noqa: E402

Q = {"quests": {7: {"name": "Quest Seven", "name_es": None}}}


def item(iid, **extra):
    return dict({"id": iid, "sell": 100, "bound": False, "chars": {"Hero"}, "type": "Trade Goods"}, **extra)


def classify(row, prices=None, log_needs=None, open_obj=None):
    with mock.patch.object(config, "KEEP_ITEMS", {500: "kept by hand"}), mock.patch.object(config, "AH_CUT", 0.05):
        return inventory.classify(row, Q, prices or {}, {}, log_needs or {}, open_obj or {})


class ClassifyTest(unittest.TestCase):
    def test_the_personal_keep_list_and_quest_items_are_kept(self):
        self.assertEqual(classify(item(500)), ("KEEP", "kept by hand"))
        self.assertEqual(classify(item(1, type="Quest")), ("KEEP", "quest item"))

    def test_an_item_a_logged_quest_needs_is_kept_for_that_character(self):
        action, why = classify(item(2), log_needs={"Alt": {2: 7}})
        self.assertEqual(action, "KEEP")
        self.assertIn("Alt needs it for [7]", why)

    def test_a_bound_objective_item_is_turned_in_by_its_holder(self):
        action, why = classify(item(3, bound=True), open_obj={"Hero": {3: 7}})
        self.assertEqual(action, "TURN IN")
        self.assertIn("Hero: [7]", why)

    def test_auction_only_when_it_beats_the_vendor_after_the_cut(self):
        row = item(4)
        self.assertEqual(classify(row, prices={4: {"min": 200, "seen": 12, "day": "2026-11-30"}})[0], "AUCTION")
        self.assertEqual(row["ah_net"], 190)
        # 104 at auction is 98 after the cut: the vendor's 100 wins.
        self.assertEqual(classify(item(4), prices={4: {"min": 104}})[0], "VENDOR")
        # A bound item cannot be auctioned whatever it lists for.
        self.assertEqual(classify(item(4, bound=True), prices={4: {"min": 900}})[0], "VENDOR")

    def test_items_with_no_price(self):
        self.assertIn("not seen on AH", classify(item(5))[1])
        self.assertEqual(classify(item(6, sell=0, type="Consumable", reqLevel=30)),
                         ("USE", "consumable with no sale value: use or open it (requires level 30)"))
        self.assertEqual(classify(item(7, sell=0))[0], "NO VALUE")
        self.assertEqual(classify(item(8, sell=None, bound=True)),
                         ("NO VALUE", "bound, no vendor price: destroy if useless"))
        self.assertEqual(classify(item(9, sell=None)), ("UNKNOWN", "no AH or vendor data"))


if __name__ == "__main__":
    unittest.main()
