"""ah_upgrades scores auction items against what the character wears."""
import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent / "tools"))
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent))
import ah_upgrades  # noqa: E402

WEIGHTS = {"agi": 2.5, "sta": 0.75, "armor": 0.03, "rdps": 14, "dps": 0, "rap": 1, "crit": 8}
WORN = [
    {"slot": "INVTYPE_HEAD", "name": "Old Cap", "stats": {"agi": 5}},
    {"slot": "INVTYPE_FINGER", "name": "Monkey Ring", "stats": {"agi": 6}},
    {"slot": "INVTYPE_RANGEDRIGHT", "name": "Crossbow", "stats": {"dps": 20.0}},
    {"slot": "INVTYPE_WEAPON", "name": "Axe", "stats": {"agi": 4, "dps": 30.0}},
]
ITEMS = {
    1: {"item_id": 1, "name": "Mail Helm", "inventory_type": 1, "item_class": 4, "item_subclass": 3,
        "required_level": 45, "stats": {"agility": 14}, "armor": 200},
    2: {"item_id": 2, "name": "Plate Helm", "inventory_type": 1, "item_class": 4, "item_subclass": 4,
        "required_level": 45, "stats": {"agility": 30}},
    3: {"item_id": 3, "name": "Rifle", "inventory_type": 26, "item_class": 2, "item_subclass": 3,
        "required_level": 47, "stats": {"ranged_attack_power": 22},
        "damage": {"min": 40, "max": 80, "speed_ms": 2500}},
    4: {"item_id": 4, "name": "Band", "inventory_type": 11, "item_class": 4, "item_subclass": 0,
        "required_level": 40, "stats": {"agility": 3}},
    5: {"item_id": 5, "name": "Gadget", "inventory_type": 12, "item_class": 4, "item_subclass": 0,
        "required_level": 40, "required_skill": 202, "stats": {"agility": 50}},
    6: {"item_id": 6, "name": "Too High", "inventory_type": 1, "item_class": 4, "item_subclass": 2,
        "required_level": 55, "stats": {"agility": 40}},
    7: {"item_id": 7, "inventory_type": 12, "item_class": 4},
    8: {"item_id": 8, "name": "Wand", "inventory_type": 26, "item_class": 2, "item_subclass": 19,
        "required_level": 30, "damage": {"min": 90, "max": 110, "speed_ms": 1500}},
    9: {"item_id": 9, "name": "Crit Charm", "inventory_type": 12, "item_class": 4, "item_subclass": 0,
        "required_level": 40, "stats": {"crit_rating": 14}},
}
PRICES = {i: {"min": 10000 * i, "day": "today"} for i in ITEMS}


class CandidatesTest(unittest.TestCase):
    def rows(self, cls="HUNTER", level=48):
        rows, unreadable, need_skill = ah_upgrades.candidates(ITEMS, PRICES, WORN, WEIGHTS, True, cls, level)
        return {r["name"]: r for r in rows}, unreadable, need_skill

    def test_scores_against_the_worn_item_and_leaves_out_what_cannot_be_used(self):
        rows, unreadable, need_skill = self.rows()
        self.assertEqual(set(rows), {"Mail Helm", "Rifle", "Band", "Crit Charm"})
        self.assertAlmostEqual(rows["Mail Helm"]["delta"], 14 * 2.5 + 200 * 0.03 - 5 * 2.5)
        self.assertEqual(rows["Mail Helm"]["replaces"], "Old Cap")
        self.assertEqual((unreadable, need_skill), (1, 1))

    def test_ranged_damage_uses_the_ranged_weight(self):
        rows, _, _ = self.rows()
        self.assertAlmostEqual(rows["Rifle"]["stats"]["dps"], 24.0)
        self.assertAlmostEqual(rows["Rifle"]["delta"], (24.0 - 20.0) * 14 + 22)

    def test_a_second_ring_or_a_trinket_fills_an_empty_slot(self):
        rows, _, _ = self.rows()
        self.assertEqual(rows["Band"]["replaces"], "an empty slot")
        self.assertAlmostEqual(rows["Band"]["delta"], 7.5)
        self.assertAlmostEqual(rows["Crit Charm"]["delta"], 8.0)  # 14 rating counted as 1%

    def test_mail_waits_for_level_40(self):
        rows, _, _ = self.rows(level=39)
        self.assertNotIn("Mail Helm", rows)

    def test_only_the_scan_day_asked_for(self):
        prices = dict(PRICES)
        prices[1] = {"min": 5, "day": "last week"}
        rows, _, _ = ah_upgrades.candidates(ITEMS, prices, WORN, WEIGHTS, True, "HUNTER", 48, day="today")
        self.assertNotIn("Mail Helm", {r["name"] for r in rows})


if __name__ == "__main__":
    unittest.main()
