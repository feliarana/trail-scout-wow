"""quest_rewards ranks quests by what their reward adds over the worn gear."""
import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent / "tools"))
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent))
import advice  # noqa: E402
import quest_rewards  # noqa: E402
from test_ah_upgrades import ITEMS, WEIGHTS, WORN  # noqa: E402

THROWN = dict(ITEMS[3], item_id=10, name="Stars", inventory_type=25, item_subclass=16)


def quest(level, req, rewards=None):
    return {"level": level, "req_level": req, "races": 0, "classes": 0, "zone": 0, "rewards": rewards or []}


class RowsTest(unittest.TestCase):
    def setUp(self):
        self.Q = {"quests": {
            100: quest(47, 40, [1, 2]),      # mail helm fits, plate does not
            101: quest(48, 40, [3]),         # already turned in
            102: quest(60, 55, [3]),         # too high to take
            103: quest(30, 20, [3]),         # far below: only with every=True
            104: quest(46, 40, [7]),         # a trinket the table has no stats for
            105: quest(47, 40, [4]),         # the database's list, overruled by the client's
            106: quest(47, 40, [10]),        # thrown: not a hunter's ranged weapon
            107: quest(55, 44, [3]),         # in the log: listed whatever its level
        }}
        self.cache = {105: {"level": 47, "min_level": 40, "reward_items": [], "choice_items": [(3, 1)]}}
        self.snap = {"class": "HUNTER", "level": 48, "equipment": WORN, "completedQuests": [101],
                     "quests": [{"id": 107}]}
        self.items = {**ITEMS, 10: THROWN}

    def rows(self, **kw):
        return quest_rewards.rows_for(self.Q, self.cache, self.items, self.snap, WEIGHTS, set(WEIGHTS), **kw)

    def test_lists_what_beats_the_worn_gear_best_first(self):
        rows = self.rows()
        self.assertEqual([(r["quest"], r["name"]) for r in rows],
                         [(105, "Rifle"), (107, "Rifle"), (100, "Mail Helm"), (104, None)])
        self.assertEqual([r["source"] for r in rows], ["client", "database", "database", "database"])
        self.assertEqual(rows[1]["state"], "in the log")
        self.assertIsNone(rows[-1]["delta"])
        self.assertEqual(rows[-1]["group"], "Trinket")

    def test_the_level_window_can_be_lifted(self):
        self.assertIn(103, [r["quest"] for r in self.rows(every=True)])
        self.assertNotIn(102, [r["quest"] for r in self.rows(every=True)])

    def test_reward_ids_prefer_the_client(self):
        self.assertEqual(quest_rewards.reward_ids(quest(1, 1, [4]), self.cache[105]), ([3], "client"))
        self.assertEqual(quest_rewards.reward_ids(quest(1, 1, [4]), None), ([4], "database"))


class DbRewardLineTest(unittest.TestCase):
    def test_only_when_the_client_has_no_list(self):
        name = lambda i: f"Item {i}"  # noqa: E731
        q = {"rewards": [4, 9]}
        self.assertIn("Item 4 [4], Item 9 [9]", advice.db_reward_line(q, None, name))
        self.assertIsNone(advice.db_reward_line(q, {"choice_items": [(3, 1)]}, name))
        self.assertIsNone(advice.db_reward_line({"rewards": []}, None, name))


if __name__ == "__main__":
    unittest.main()
