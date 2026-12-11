"""Tests for the bag-upgrade check in tools/analyze.py: which weights it uses and what a
class can wear."""
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

import common  # noqa: E402,F401  (puts the repo root on the path for config)
import analyze  # noqa: E402
import config  # noqa: E402


class GearWeightsTest(unittest.TestCase):
    def test_an_item_the_game_marked_unusable_is_never_an_upgrade(self):
        import io
        from contextlib import redirect_stdout
        worn = {"name": "Old Shoulders", "slot": "INVTYPE_SHOULDER", "subType": "Leather", "stats": {"agi": 2}}
        mail = {"name": "Chain Shoulders", "slot": "INVTYPE_SHOULDER", "subType": "Mail", "stats": {"agi": 30},
                "unusable": "Mail"}
        fine = {"name": "Fine Shoulders", "slot": "INVTYPE_SHOULDER", "subType": "Leather", "stats": {"agi": 9}}
        snap = {"class": "HUNTER", "level": 40, "equipment": {"3": worn}, "bags": [mail, fine],
                "weights": {"source": "yours", "values": {"agi": 1}}}
        out = io.StringIO()
        with mock.patch.object(config, "STAT_WEIGHTS", {}), redirect_stdout(out):
            analyze.gear(snap)
        text = out.getvalue()
        self.assertIn("Fine Shoulders", text)
        self.assertNotIn("Chain Shoulders", text)

    def test_config_weights_win_over_the_snapshot(self):
        snap = {"weights": {"source": "class default", "role": "ranged", "values": {"agi": 1}}}
        with mock.patch.object(config, "STAT_WEIGHTS", {"HUNTER": {"agi": 2.33}}):
            weights, addon_keys, source = analyze.gear_weights(snap, "HUNTER")
        self.assertEqual(weights, {"agi": 2.33})
        self.assertFalse(addon_keys)
        self.assertEqual(source, "config.STAT_WEIGHTS")

    def test_weights_typed_in_game_win_over_config(self):
        snap = {"weights": {"source": "yours", "values": {"agi": 2.57, "crit": 8.36}}}
        with mock.patch.object(config, "STAT_WEIGHTS", {"HUNTER": {"agi": 2.33}}):
            weights, addon_keys, source = analyze.gear_weights(snap, "HUNTER")
        self.assertEqual(weights, {"agi": 2.57, "crit": 8.36})
        self.assertTrue(addon_keys)
        self.assertEqual(source, "addon, yours")

    def test_other_classes_use_the_weights_the_addon_saved(self):
        snap = {"weights": {"source": "class default", "role": "healer", "values": {"heal": 1}}}
        with mock.patch.object(config, "STAT_WEIGHTS", {"HUNTER": {"agi": 2.33}}):
            weights, addon_keys, source = analyze.gear_weights(snap, "PRIEST")
            none = analyze.gear_weights({}, "PRIEST")
        self.assertEqual(weights, {"heal": 1})
        self.assertTrue(addon_keys)
        self.assertEqual(source, "addon, class default: healer")
        self.assertEqual(none, (None, False, None))

    def test_weapon_dps_follows_the_source_of_the_weights(self):
        bow = {"slot": "INVTYPE_RANGED", "stats": {"dps": 10, "agi": 2}}
        sword = {"slot": "INVTYPE_WEAPON", "stats": {"dps": 10, "agi": 2}}
        # config.py: "dps" is the ranged weapon only.
        self.assertEqual(analyze.score(bow, {"dps": 14, "agi": 1}), 142)
        self.assertEqual(analyze.score(sword, {"dps": 14, "agi": 1}), 2)
        # Addon: "dps" is melee, "rdps" is ranged.
        addon = {"dps": 3, "rdps": 14, "agi": 1}
        self.assertEqual(analyze.score(bow, addon, addon_keys=True), 142)
        self.assertEqual(analyze.score(sword, addon, addon_keys=True), 32)

    def test_an_enchant_counts_toward_the_score(self):
        boots = {"slot": "INVTYPE_FEET", "stats": {"sta": 3, "armor": 70}, "enchant": {"sta": 3, "armor": 24}}
        self.assertAlmostEqual(analyze.score(boots, {"sta": 0.75, "armor": 0.03}), 6 * 0.75 + 94 * 0.03)
        self.assertEqual(boots["stats"], {"sta": 3, "armor": 70})

    def test_armor_follows_the_class_and_level(self):
        self.assertTrue(analyze.wearable("Mail", "WARRIOR", 30))
        self.assertFalse(analyze.wearable("Plate", "WARRIOR", 39))
        self.assertTrue(analyze.wearable("Placas", "PALADIN", 40))
        self.assertFalse(analyze.wearable("Malla", "HUNTER", 30))
        self.assertFalse(analyze.wearable("Cuero", "PRIEST", 60))
        self.assertFalse(analyze.wearable("Shields", "DRUID", 60))
        self.assertTrue(analyze.wearable("Escudos", "SHAMAN", 10))
        self.assertTrue(analyze.wearable("Miscellaneous", "MAGE", 10))


if __name__ == "__main__":
    unittest.main()
