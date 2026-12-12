"""Tests for tools/rxp_weights.py: RestedXP's Forever stat weights read from the install."""
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

import common  # noqa: E402,F401  (puts the repo root on the path for config)
import rxp_weights  # noqa: E402

FILE = """
local _, addon = ...
addon.statWeights = {
    ['Hunter 30-39 - Beast Mastery/Marksmanship'] = {
        ['Title'] = "Hunter 30-39",
        ['Class'] = "Hunter",
        ['Spec'] = "Beast Mastery/Marksmanship",
        ['MIN_LEVEL'] = 30,
        ['MAX_LEVEL'] = 39,
        ['ITEM_MOD_STRENGTH_SHORT'] = 0.0,
        ['ITEM_MOD_AGILITY_SHORT'] = 2.621511,
        ['ITEM_MOD_SPIRIT_SHORT'] = 1.254,
        ['ITEM_MOD_DAMAGE_PER_SECOND_SHORT'] = 14.0,
        ['ITEM_MOD_DAMAGE_PER_SECOND_SHORT_RANGED'] = 14.0,
        ['ITEM_MOD_HIT_RATING_SHORT'] = 6.222,
        ['RESISTANCE0_NAME'] = 0.03,
    },
    ['Hunter 40-49 - Survival'] = {
        ['Title'] = "Hunter 40-49",
        ['Class'] = "Hunter",
        ['Spec'] = "Survival",
        ['MIN_LEVEL'] = 40,
        ['MAX_LEVEL'] = 49,
        ['ITEM_MOD_AGILITY_SHORT'] = 1.88,
    },
    ['Priest 30-39 - Holy'] = {
        ['Title'] = "Priest 30-39",
        ['Class'] = "Priest",
        ['Spec'] = "Holy",
        ['MIN_LEVEL'] = 30,
        ['MAX_LEVEL'] = 39,
        ['ITEM_MOD_INTELLECT_SHORT'] = 1.2,
        ['ITEM_MOD_SPELL_HEALING_DONE_SHORT'] = 0.9,
        ['ITEM_MOD_DAMAGE_PER_SECOND_SHORT'] = 0.5,
    },
}
"""


class RxpWeightsTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.path = Path(self.dir.name) / "StatWeights.lua"
        self.path.write_text(FILE, encoding="utf-8")

    def tearDown(self):
        self.dir.cleanup()

    def test_the_set_of_the_class_and_level_bracket_is_found(self):
        found = rxp_weights.sets_for("HUNTER", 39, self.path)
        self.assertEqual([s["spec"] for s in found], ["Beast Mastery/Marksmanship"])
        # Zero weights are dropped, and a hunter's melee weapon damage is set to zero.
        self.assertEqual(found[0]["weights"],
                         {"agi": 2.62, "spi": 1.25, "rdps": 14.0, "hit": 6.22, "armor": 0.03, "dps": 0})
        self.assertEqual([s["spec"] for s in rxp_weights.sets_for("HUNTER", 40, self.path)], ["Survival"])
        self.assertEqual(rxp_weights.sets_for("MAGE", 39, self.path), [])
        self.assertEqual(rxp_weights.sets_for("PRIEST", 35, self.path)[0]["weights"],
                         {"int": 1.2, "heal": 0.9, "dps": 0.5})

    def test_the_line_to_type_and_whether_the_weights_in_use_match(self):
        snap = {"class": "HUNTER", "level": 39, "weights": {"values": {"agi": 2.33, "spi": 1.12, "rdps": 14}}}
        lines = rxp_weights.lines_for(snap, self.path)
        self.assertIn("Hunter 30-39", lines[0])
        self.assertIn("(differs from the weights in use): /scout weights rdps=14 dps=0 agi=2.62 spi=1.25 hit=6.22 armor=0.03",
                      lines[1])
        self.assertTrue(any("level 40" in line for line in lines), "the bracket ends at this level")
        snap["weights"]["values"] = {"agi": 2.62, "spi": 1.25, "rdps": 14, "hit": 6.22, "armor": 0.03}
        self.assertIn("(in use)", rxp_weights.lines_for(snap, self.path)[1])
        # A melee weight left over from the old class default makes the line worth typing again.
        snap["weights"]["values"]["dps"] = 3
        self.assertIn("(differs from the weights in use)", rxp_weights.lines_for(snap, self.path)[1])

    def test_no_file_no_lines(self):
        self.assertEqual(rxp_weights.lines_for({"class": "HUNTER", "level": 39}, Path(self.dir.name) / "none.lua"), [])


if __name__ == "__main__":
    unittest.main()
