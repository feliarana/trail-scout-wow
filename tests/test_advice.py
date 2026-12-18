"""Unit tests for tools/advice.py.

Run with: .venv/bin/python -m unittest discover -s tests -p "test_*.py"
"""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
import advice  # noqa: E402


def tree(spent, available, cap, nodes, tree_id=None, currency=1):
    return {"treeID": tree_id, "currencies": [{"id": currency, "spent": spent, "available": available, "max": cap}],
            "nodes": nodes}


def node(name, rank, cap, can_buy=False, desc=None, y=0):
    return {"name": name, "rank": rank, "max": cap, "canBuy": can_buy or None, "desc": desc, "x": 0, "y": y}


class TalentTest(unittest.TestCase):
    def test_unspent_points_list_what_can_take_them_with_descriptions(self):
        snap = {"talents": {"trees": [tree(20, 1, 21, [
            node("Ferocity", 0, 5, True, "Increases the critical strike chance of your pet by 3%.", y=2),
            node("Endurance Training", 3, 5, True, y=1),
            node("Bestial Wrath", 0, 1, False),
            node("Unleashed Fury", 5, 5, True),  # maxed: nothing left to buy
        ])]}, "traitSystems": []}
        lines = advice.talent_lines(snap)
        self.assertEqual(lines[0], "Class talents: 20 spent of 21 — !! 1 unspent")
        self.assertIn("    - Endurance Training 3/5", lines)
        self.assertIn("    - Ferocity 0/5: Increases the critical strike chance of your pet by 3%.", lines)
        self.assertLess(lines.index("    - Endurance Training 3/5"), lines.index(
            "    - Ferocity 0/5: Increases the critical strike chance of your pet by 3%."), "top row first")
        self.assertFalse(any("Bestial Wrath" in line or "Unleashed Fury" in line for line in lines))

    def test_no_points_is_one_quiet_line(self):
        snap = {"talents": {"trees": [tree(21, 0, 21, [node("Ferocity", 5, 5)])]}, "traitSystems": []}
        self.assertEqual(advice.talent_lines(snap)[0], "Class talents: 21 spent of 21, no points to spend")

    def test_perk_systems_are_reported_by_name(self):
        # As the Forever client reports it: an unnamed system 45 whose three trees share one
        # currency, plus an empty tree.
        snap = {"talents": {"trees": []}, "traitSystems": [{"systemID": 45, "name": "", "trees": [
            {"treeID": 1118, "currencies": {}, "nodes": []},
            tree(2, 3, 5, [node("Overtime", 0, 5, True, "More skill-ups.")], tree_id=1187, currency=4225),
            tree(2, 3, 5, [node("Well Rested", 0, 5, True, "Rested lasts longer.")], tree_id=1188, currency=4225),
            tree(2, 3, 5, [node("Unknown", 0, 1)], tree_id=1189, currency=4225)]}]}
        lines = advice.talent_lines(snap)
        self.assertEqual(lines[0], "Legacy points: 2 spent of 5 earned — !! 3 unspent")
        self.assertIn("    - Overtime 0/5 [Professions]: More skill-ups.", lines)
        self.assertIn("    - Well Rested 0/5 [Adventure]: Rested lasts longer.", lines)
        self.assertFalse(any("Unknown" in line for line in lines))

    def test_missing_perk_data_says_why(self):
        self.assertIn("addon is older", advice.talent_lines({"talents": {"trees": []}})[-1])
        self.assertIn("reported none", advice.talent_lines({"talents": {"trees": []}, "traitSystems": []})[-1])
        empty = {"talents": {"trees": []}, "traitSystems": [{"systemID": 45, "trees": [{"treeID": 1118, "nodes": []}]}]}
        self.assertIn("reported none", advice.talent_lines(empty)[-1], "a system without readable nodes is no data")

    def test_long_descriptions_are_cut(self):
        snap = {"talents": {"trees": [tree(0, 1, 5, [node("Wordy", 0, 1, True, "x" * 400)])]}, "traitSystems": []}
        line = advice.talent_lines(snap)[2]
        self.assertLessEqual(len(line), len("    - Wordy 0/1: ") + advice.MAX_DESC)


class ProfessionTest(unittest.TestCase):
    def test_skinning_reach_follows_the_classic_rule(self):
        self.assertEqual(advice.skinning_max_level(1), 10)
        self.assertEqual(advice.skinning_max_level(50), 15)
        self.assertEqual(advice.skinning_max_level(100), 20)
        self.assertEqual(advice.skinning_max_level(182), 36)

    def test_cap_warnings(self):
        snap = {"skills": [{"name": "First Aid", "rank": 141, "max": 150},
                           {"name": "Cooking", "rank": 75, "max": 75},
                           {"name": "Leatherworking", "rank": 72, "max": 150}]}
        lines = "\n".join(advice.profession_lines(snap))
        self.assertIn("First Aid 141/150 — 9 from the cap", lines)
        self.assertIn("Cooking 75/75 — !! at the cap", lines)
        self.assertIn("Leatherworking 72/150\n", lines + "\n")

    def test_skill_up_recipes_are_listed_orange_first(self):
        snap = {"skills": [{"name": "Peletería", "rank": 72, "max": 150}],
                "recipes": {"Peletería": {"at": "2026-11-15 20:19", "list": [
                    {"name": "Gray thing", "color": 3}, {"name": "Yellow cloak", "color": 1},
                    {"name": "Orange bracers", "color": 0}, {"name": "Green boots", "color": 2}]}}}
        lines = advice.profession_lines(snap)
        self.assertEqual(lines[1], "    skill-up recipes as of 2026-11-15 20:19: orange: Orange bracers; yellow: Yellow cloak")

    def test_only_gray_and_green_recipes_means_new_recipes_are_needed(self):
        snap = {"skills": [{"name": "Cooking", "rank": 60, "max": 75}],
                "recipes": {"Cooking": {"at": "x", "list": [{"name": "Old stew", "color": "trivial"}]}}}
        self.assertIn("new recipes needed", advice.profession_lines(snap)[1])

    def test_a_list_read_many_skill_points_ago_is_called_old(self):
        snap = {"skills": [{"name": "First Aid", "rank": 200, "max": 225}],
                "recipes": {"First Aid": {"at": "x", "rank": 180, "list": [{"name": "Silk Bandage", "color": 2}]}}}
        lines = "\n".join(advice.profession_lines(snap))
        self.assertIn("read at skill 180, 20 points ago", lines)
        snap["recipes"]["First Aid"]["rank"] = 195
        self.assertNotIn("points ago", "\n".join(advice.profession_lines(snap)))
        del snap["recipes"]["First Aid"]["rank"]  # lists saved by older versions carry no skill
        self.assertNotIn("points ago", "\n".join(advice.profession_lines(snap)))

    def test_pet_training_points_or_the_classic_total_when_the_client_is_silent(self):
        self.assertEqual(advice.pet_training_note({"trainingPoints": 25}), "training points left: 25")
        note = advice.pet_training_note({"level": 43, "loyalty": "(Nivel de lealtad 6) Mejor amigo"})
        self.assertIn("215 in total at loyalty 6 (Classic rule", note)
        self.assertIn("not reported by this client", advice.pet_training_note({"level": 43}))

    def test_gathering_skills_ignore_recipe_lists(self):
        snap = {"skills": [{"name": "Desuello", "rank": 120, "max": 150}, {"name": "Pesca", "rank": 5, "max": 75}],
                "recipes": {"Pesca": {"at": "x", "list": [{"name": "Wool Bandage", "color": 1}]}}}
        lines = advice.profession_lines(snap, level=30)
        self.assertEqual(len(lines), 2)
        self.assertIn("skins mobs up to level 24 (Classic rule) !! below your level 30", lines[0])

    def test_a_crafting_skill_without_captured_recipes_asks_for_them(self):
        lines = advice.profession_lines({"skills": [{"name": "Tailoring", "rank": 40, "max": 75}]})
        self.assertIn("open the profession window once", lines[1])


class RecipeCostTest(unittest.TestCase):
    SNAP = {"recipes": {"Leatherworking": {"at": "x", "list": [
        {"name": "Heavy Armor Kit", "color": 1, "makes": 4265, "count": 1,
         "reagents": [{"id": 4234, "name": "Heavy Leather", "n": 5}, {"id": 2321, "name": "Fine Thread", "n": 1}]},
        {"name": "Ammo Pouch", "color": 1, "makes": 7372, "count": 1,
         "reagents": [{"id": 4234, "name": "Heavy Leather", "n": 8}]},
        {"name": "New Belt", "color": 0, "makes": 999001,
         "reagents": [{"id": 4234, "name": "Heavy Leather", "n": 4}, {"id": 999002, "name": "Odd Scale", "n": 1}]},
        {"name": "Old recipe", "color": 3},
    ]}}}
    PRICES = {4234: {"min": 283, "day": "2026-11-29"}, 4265: {"min": 850, "day": "2026-11-29", "seen": 1109},
              7372: {"min": 3000, "day": "2026-11-29", "seen": 206}}

    def test_profit_is_sale_after_the_cut_minus_materials_best_first(self):
        lines = advice.recipe_cost_lines(self.SNAP, self.PRICES)
        self.assertIn("auction prices of 2026-11-29", lines[0])
        # 8 x 2s83c = 22s64c; 30s less 5% = 28s50c.
        self.assertIn("Ammo Pouch [yellow]: materials 22s 64c, sells 28s 50c net (206 listed) -> 5s 86c", lines[1])
        # 5 x 2s83c + 1s vendor thread = 15s15c; 8s50c less 5% = 8s7c.
        self.assertIn("Heavy Armor Kit [yellow]: materials 15s 15c, sells 8s 7c net (1109 listed) -> -7s 8c", lines[2])

    def test_unpriced_parts_and_results_are_named_not_guessed(self):
        lines = advice.recipe_cost_lines(self.SNAP, self.PRICES)
        self.assertIn("New Belt [orange]: materials 11s 32c + unpriced: Odd Scale, no auction price for the result", lines[3])
        self.assertEqual(len(lines), 4, "a recipe without saved materials is left out")

    def test_recipes_saved_without_materials_ask_for_the_window(self):
        snap = {"skills": [{"name": "Tailoring", "rank": 40, "max": 75}],
                "recipes": {"Tailoring": {"at": "x", "list": [{"name": "Bolt", "color": 1}]}}}
        self.assertIn("no materials saved", "\n".join(advice.profession_lines(snap)))
        self.assertEqual(advice.recipe_cost_lines(snap, self.PRICES), [])


class AbilityRankTest(unittest.TestCase):
    def test_each_ability_once_with_its_highest_rank(self):
        snap = {"spellbook": [{"name": "Marksmanship", "spells": [
            {"name": "Arcane Shot", "rank": "Rango 1", "id": 1}, {"name": "Arcane Shot", "rank": "Rango 5", "id": 2},
            {"name": "Auto Shot", "rank": "", "id": 3}, {"name": "Aspect", "rank": ""},
            {"name": "Hawk Eye", "rank": "Pasivo", "passive": True, "id": 4}]}]}
        self.assertEqual(advice.ability_rank_lines(snap),
                         ["Marksmanship: Arcane Shot 5, Auto Shot", "  passive: Hawk Eye"])
        self.assertEqual(advice.ability_rank_lines({}), [])


class AddonLoadTest(unittest.TestCase):
    REPORT = {"at": "2026-11-30 12:00", "seconds": 30, "by": "grow", "loaded": 2, "memory": 20480,
              "fps": 41, "home": 30, "world": 45,
              "addons": [{"name": "Details", "mem": 15360, "grow": 85.5},
                         {"name": "TomTom", "mem": 5120, "grow": 0.2}]}

    def test_lists_the_costliest_first_and_says_when_cpu_is_missing(self):
        lines = advice.addon_load_lines({"addonLoad": self.REPORT})
        text = "\n".join(lines)
        self.assertIn("2 addons, 20.0 MB, 41 fps, latency 30/45 ms", lines[0])
        self.assertIn("Details: 15.0 MB, 85.5 KB/s", text)
        self.assertLess(text.index("Details"), text.index("TomTom"))
        self.assertIn("scriptProfile", text)

    def test_cpu_numbers_are_printed_when_the_client_measured_them(self):
        report = dict(self.REPORT, by="cpu",
                      addons=[{"name": "Details", "mem": 15360, "grow": 85.5, "cpu": 12.3}])
        text = "\n".join(advice.addon_load_lines({"addonLoad": report}))
        self.assertIn("Sorted by CPU time", text)
        self.assertIn("CPU 12.3 ms/s", text)
        self.assertNotIn("scriptProfile", text)

    def test_own_snapshot_cost_names_the_heaviest_sections(self):
        snap = {"buildCost": {"kb": 900, "ms": 12.5, "macro": 40,
                              "top": [{"key": "bags", "kb": 600, "ms": 8}, {"key": "quests", "kb": 200, "ms": 2}]}}
        self.assertEqual(advice.build_cost_lines(snap), [
            "TrailScout's own snapshot: 900 KB and 12.5 ms per build (bags 600 KB, quests 200 KB); "
            "Scout macro refresh 40 KB"])
        self.assertEqual(advice.build_cost_lines({"buildCost": {"kb": 0}}), [])
        own = {"selfCost": {"seconds": 100, "kbPerSecond": 31.5,
                            "top": [{"key": "QUEST_LOG_UPDATE", "kb": 3000, "n": 40}]}}
        self.assertEqual(advice.build_cost_lines(own), [
            "TrailScout itself: 31.5 KB/s allocated over 100 s, by event and timer:",
            "  QUEST_LOG_UPDATE: 30.0 KB/s (3000 KB in 40 calls)"])

    def test_reputations_are_grouped_by_standing(self):
        snap = {"reputations": [
            {"name": "Orgrimmar", "standing": 5, "value": 1200, "max": 6000},
            {"name": "Darkspear Trolls", "standing": 6, "value": 3500, "max": 12000},
            {"name": "Undercity", "standing": 6, "value": 9000, "max": 12000},
            {"name": "Steamwheedle Cartel", "collapsed": True}]}
        self.assertEqual(advice.reputation_lines(snap), [
            "  Honored: Undercity 9000/12000, Darkspear Trolls 3500/12000",
            "  Friendly: Orgrimmar 1200/6000",
            "  not read, collapsed in the Reputation pane: Steamwheedle Cartel (expand them in game, then /reload)"])
        self.assertEqual(advice.reputation_lines({}), [])

    def test_addon_errors_are_listed_most_first(self):
        snap = {"luaErrors": {"since": "2026-12-01 12:00", "total": 342, "addons": {
            "TomTom": {"n": 1, "kinds": 1, "first": "TomTom.lua:55: nil"},
            "Details": {"n": 341, "kinds": 2, "first": "parser.lua:120: attempt to index nil"}}}}
        lines = advice.lua_error_lines(snap)
        self.assertEqual(lines[0], "Addon errors since 2026-12-01 12:00: 342 in all, most first:")
        self.assertEqual(lines[1], "  Details: 341 errors (2 different). First: parser.lua:120: attempt to index nil")
        self.assertIn("TomTom: 1 errors", lines[2])
        self.assertEqual(advice.lua_error_lines({}), [])
        self.assertEqual(advice.lua_error_lines({"luaErrors": {"addons": {}}}), [])

    def test_nothing_without_a_report(self):
        self.assertEqual(advice.addon_load_lines({}), [])


class AbilityUseTest(unittest.TestCase):
    SNAP = {
        "casts": {"since": "2026-11-29", "fights": 10,
                  "player": {"Arcane Shot": {"n": 25, "id": 3044}, "Rapid Fire": {"n": 1, "id": 3045},
                             "Leatherworking": {"n": 40, "id": 3811}},
                  "pet": {"Growl": {"n": 8, "id": 2649}}},
        "actionBars": {"slots": [{"slot": 1, "type": "spell", "name": "Arcane Shot"},
                                 {"slot": 2, "type": "spell", "name": "Intimidation"}]},
        "spellbook": [{"name": "Class", "spells": [
            {"name": "Arcane Shot", "id": 3044}, {"name": "Rapid Fire", "id": 3045},
            {"name": "Intimidation", "id": 19577},
            {"name": "Aspect of the Monkey", "id": 13163}, {"name": "Dodge", "id": 81, "passive": True},
            {"name": "Aspect"}]}],
    }

    def test_ranks_casts_and_names_what_never_went_off(self):
        text = "\n".join(advice.ability_use_lines(self.SNAP))
        self.assertIn("10 fights", text)
        self.assertLess(text.index("Arcane Shot x25, 2.50 per fight"), text.index("Rapid Fire x1"))
        self.assertIn("Pet: Growl x8", text)
        self.assertIn("on a bar, never used: Intimidation", text)
        self.assertIn("on no bar, never used: Aspect of the Monkey", text)
        self.assertNotIn("Dodge", text)
        self.assertNotIn("Leatherworking", text)  # crafting is not an ability
        self.assertNotIn("never used: Aspect,", text)

    def test_no_counter_in_the_snapshot_prints_nothing(self):
        self.assertEqual(advice.ability_use_lines({"spellbook": []}), [])

    def test_empty_counter_says_to_play_first(self):
        snap = {"casts": {"since": "2026-11-29", "fights": 0, "player": [], "pet": []}}
        self.assertIn("nothing counted yet", "\n".join(advice.ability_use_lines(snap)))


class MobBookTest(unittest.TestCase):
    HIST = {
        "mobs": {
            "Crushridge Mauler": {"min": 38, "max": 39, "elite": "elite", "hp": 4200, "id": 2254, "zone": "Alterac Mountains"},
            "Mountain Lion": {"min": 33, "max": 34, "hp": 1500, "zone": "Alterac Mountains"},
            "Syndicate Sentry": {"min": 36, "max": 36, "zone": "Alterac Mountains"},
            "Highland Strider": {"min": 30, "max": 31, "zone": "Arathi Highlands"},
            "Araj": {"skull": True, "zone": "Alterac Mountains"},
        },
        "deaths": [
            {"at": "2026-11-23 22:50", "zone": "Alterac Mountains", "subZone": "Crushridge Hold", "x": 49.68, "y": 40.07,
             "level": 34, "grouped": True, "killer": "Crushridge Mauler", "killerLevel": 38,
             "attackers": [{"name": "Crushridge Mauler", "level": 38, "elite": "elite", "n": 2},
                           {"name": "Mountain Lion", "level": 33}]},
            {"at": "2026-11-23 22:58", "zone": "Alterac Mountains", "level": 34, "killer": "Gankerino",
             "killerIsPlayer": True, "killerLevel": -1},
            {"at": "2026-11-23 23:02", "zone": "Alterac Mountains", "level": 34},
        ],
    }

    def test_deaths_say_what_was_attacking(self):
        lines = advice.death_lines(self.HIST["deaths"])
        self.assertEqual(lines[0], "  2026-11-23 22:50 Alterac Mountains / Crushridge Hold 49.7,40.1 — "
                                   "Crushridge Mauler 38 ELITE x2, Mountain Lion 33 [grouped]")
        self.assertIn("Gankerino (player) ?? (target at death)", lines[1])
        self.assertTrue(lines[2].endswith("cause not recorded"))
        falls = advice.death_lines([{"at": "x", "zone": "Thousand Needles", "watched": True},
                                    {"at": "y", "zone": "Un'Goro", "watched": True, "environment": "LAVA"}])
        self.assertIn("most likely a fall", falls[0])
        self.assertIn("not an enemy (lava)", falls[1])
        self.assertEqual(len(advice.death_lines(self.HIST["deaths"], limit=2)), 2)

    def test_death_recap_names_the_killing_blow(self):
        death = {"at": "2026-11-24 10:00", "zone": "Alterac Mountains", "level": 34, "killer": "Jailor Borhuin",
                 "killerLevel": 37, "killerFrom": "recap",
                 "recap": [{"source": "Jailor Borhuin", "spell": "Strike", "amount": 412}, {"source": "Syndicate Sentry", "amount": 118}],
                 "attackers": [{"name": "Jailor Borhuin", "level": 37}, {"name": "Syndicate Sentry", "level": 36, "n": 2}]}
        self.assertEqual(advice.death_lines([death]), [
            "  2026-11-24 10:00 Alterac Mountains — killed by Jailor Borhuin 37 (Strike 412); also on you: Syndicate Sentry 36 x2"])
        pvp = {"at": "2026-11-24 10:05", "zone": "Arathi Highlands", "recap": [{"source": "Gankerino", "player": True, "amount": 900}]}
        self.assertEqual(advice.death_lines([pvp]), ["  2026-11-24 10:05 Arathi Highlands — killed by Gankerino (player) (900)"])

    def test_mobs_of_the_zone_are_ranked_and_flagged(self):
        lines = advice.mob_lines(self.HIST, 34, {"Alterac Mountains"})
        self.assertEqual(lines[0], "  Crushridge Mauler — lvl 38-39 ELITE, 4200 HP !! was on you in 1 death, 3+ levels above you")
        self.assertEqual(lines[1], "  Mountain Lion — lvl 33-34, 1500 HP !! was on you in 1 death")
        self.assertEqual(lines[2], "  Araj — lvl ?? !! 3+ levels above you")
        self.assertEqual(lines[3], "  Syndicate Sentry — lvl 36")
        self.assertEqual(len(lines), 4)  # the Arathi mob is another zone
        self.assertEqual(advice.mob_lines({}, 34, {"Alterac Mountains"}), [])

    def test_book_by_npc_id_for_the_quest_guide(self):
        seen = advice.seen_by_id(self.HIST)
        self.assertEqual(list(seen), [2254])
        self.assertEqual(advice.fmt_seen(seen[2254]), "lvl 38-39 ELITE, 4200 HP")
        self.assertEqual(seen[2254]["name"], "Crushridge Mauler")


class InventoryRuleTest(unittest.TestCase):
    HUNTER = ("Caza", {"equipment": [{"slot": 18, "name": "Quillshooter", "subType": "Armas de fuego"},
                                      {"slot": 5, "name": "Vest", "subType": "Cuero"}],
                       "skills": [{"name": "Peletería", "rank": 97}, {"name": "Cocina", "rank": 12}]},
              {"recipes": {"Peletería": {"list": [{"name": "Botas de cuero gris"}]}}})
    BANK = ("Banca", {"skills": [{"name": "Encantamiento", "rank": 1}]}, {})

    def setUp(self):
        self.ctx = advice.inventory_context([self.HUNTER, self.BANK])

    def rule(self, iid, name):
        return advice.inventory_rule({"id": iid, "name": name}, self.ctx)

    def test_ammo_follows_the_equipped_weapon(self):
        self.assertEqual(self.rule(3033, "Perdigón sólido"), ("KEEP", "ammo for Caza (Armas de fuego)"))
        action, note = self.rule(3030, "Flecha navaja")
        self.assertIsNone(action)
        self.assertEqual(note, "no weapon of yours shoots it: Caza (Armas de fuego) uses bullets")
        bow = advice.inventory_context([("Arquera", {"equipment": [{"subType": "Bows"}]}, {})])
        self.assertEqual(advice.inventory_rule({"id": 3030, "name": "Razor Arrow"}, bow), ("KEEP", "ammo for Arquera (Bows)"))
        self.assertEqual(advice.inventory_rule({"id": 3030, "name": "Razor Arrow"}, advice.inventory_context([])), (None, None))

    def test_materials_of_a_profession_someone_has_are_kept(self):
        self.assertEqual(self.rule(4234, "Cuero pesado"), ("KEEP", "leatherworking material for Caza"))
        no_lw = advice.inventory_context([self.BANK])
        self.assertEqual(advice.inventory_rule({"id": 4234, "name": "Cuero pesado"}, no_lw), (None, None))

    def test_recipes_not_learned_yet_are_kept_and_known_ones_sold(self):
        action, note = self.rule(252804, "Patrón: botas de cuero de montañero")
        self.assertEqual(action, "KEEP")
        self.assertIn("Caza does not know if it is a leatherworking recipe", note)
        self.assertEqual(self.rule(1, "Patrón: Botas de cuero gris"), (None, None))       # already known
        self.assertEqual(self.rule(11164, "Fórmula: encantar arma")[0], "KEEP")           # the bank alt enchants
        self.assertIn("Banca does not know:", self.rule(11164, "Fórmula: encantar arma")[1])
        self.assertEqual(self.rule(2, "Planos: hacha de hierro"), (None, None))           # nobody is a blacksmith
        self.assertEqual(self.rule(3, "Carta: sin relación"), (None, None))

    def test_what_a_character_still_uses_is_kept(self):
        cook = ("Caza", {"skills": [{"name": "Cocina", "rank": 78, "max": 150}],
                         "pet": {"name": "Copito", "foodTypes": ["Carne", "Pescado"]}},
                {"recipes": {"Cocina": {"list": [
                    {"name": "Rebanada de raptor", "color": 0, "reagents": [{"id": 12184, "n": 1}, {"id": 2678, "n": 2}]},
                    {"name": "Bocados de raptor", "color": 3, "reagents": [{"id": 3685, "n": 1}]}]}}})
        ctx = advice.inventory_context([cook])

        def rule(iid, name, **extra):
            return advice.inventory_rule(dict({"id": iid, "name": name}, **extra), ctx)

        # The reagents of a recipe that still gives skill-ups, not those of a gray one.
        self.assertEqual(rule(12184, "Carne de raptor"),
                         ("KEEP", "Caza needs it for Rebanada de raptor (orange: it gives skill-ups)"))
        self.assertEqual(rule(3685, "Huevo de raptor"), (None, None))
        # The book that lifts a profession's cap, until the cap is lifted.
        self.assertIn("raises Caza's cooking cap to 225", rule(16072, "Libro de cocina para expertos")[1])
        self.assertIn("Classic rule", rule(16072, "Libro de cocina para expertos")[1])
        self.assertEqual(rule(16084, "Primeros auxilios para expertos"), (None, None))  # nobody has First Aid
        done = advice.inventory_context([("Chef", {"skills": [{"name": "Cooking", "rank": 180, "max": 225}]}, {})])
        self.assertEqual(advice.inventory_rule({"id": 16072, "name": "Expert Cookbook"}, done), (None, None))
        # A bound key looks like junk to every price rule.
        self.assertEqual(rule(7146, "La llave Escarlata", bound=True), ("KEEP", "key: it opens a door or a chest"))
        self.assertEqual(rule(5, "Llavero de hojalata"), (None, None))
        self.assertEqual(rule(6, "Monkey Wrench", bound=True), (None, None))
        # A bandage is kept unless the game says this character cannot use it.
        self.assertEqual(rule(6450, "Venda de seda", subType="Vendas"), ("KEEP", "bandage you can use"))
        self.assertEqual(rule(14529, "Venda de paño rúnico", subType="Vendas", unusable="Requiere Primeros auxilios (200)"),
                         (None, "you cannot use it yet: Requiere Primeros auxilios (200)"))
        # Vendor food of a kind the pet eats.
        self.assertEqual(rule(3771, "Pata de marrano salvaje"), ("KEEP", "food Copito eats"))
        self.assertEqual(rule(1707, "Brie de Ventormenta"), (None, None))  # a cat does not eat cheese


class PetTeachTest(unittest.TestCase):
    ROWS = [{"name": "Bite", "rank": "Rank 6", "status": "available", "points": 17, "levelReq": 40},
            {"name": "Bite", "rank": "Rank 7", "status": "unavailable", "points": 21, "levelReq": 48},
            {"name": "Screech", "rank": "Rank 3", "status": "unavailable", "points": 15, "levelReq": 32},
            {"name": "Claw", "rank": "Rank 5", "status": "used", "points": 13, "levelReq": 32}]

    def test_names_what_fits_now_and_why_the_rest_does_not(self):
        pet = {"level": 46, "trainingPoints": 32, "teach": {"at": 1000, "level": 46, "list": self.ROWS},
               "teachNow": [self.ROWS[0]]}
        lines = advice.pet_teach_lines(pet, 1000 + 3 * 86400)
        self.assertEqual(lines[0], "!! can learn now: Bite Rank 6 (17 points), read 3 day(s) ago at pet level 46")
        self.assertEqual(lines[1], "not yet: Bite Rank 7 (21 points) at pet level 48, "
                                   "Screech Rank 3 (15 points) not for this pet")

    def test_says_when_the_points_do_not_cover_everything(self):
        rows = [dict(self.ROWS[0]), {"name": "Dash", "rank": "Rank 2", "status": "available", "points": 20}]
        pet = {"level": 46, "trainingPoints": 32, "teach": {"list": rows}, "teachNow": rows}
        self.assertIn("37 points for all of them, 32 left: not all fit", advice.pet_teach_lines(pet)[0])

    def test_asks_for_the_window_when_no_list_was_read(self):
        self.assertIn("open Beast Training once", advice.pet_teach_lines({"trainingPoints": 32})[0])
        self.assertEqual(advice.pet_teach_lines({"trainingPoints": 3}), [])

    def test_says_when_the_client_gave_no_costs(self):
        rows = [{"name": "Bite", "rank": "Rank 6", "status": "available"}]
        lines = advice.pet_teach_lines({"level": 46, "teach": {"list": rows}, "teachNow": rows})
        self.assertIn("gave no point cost", lines[-1])


class QuestXpNoteTest(unittest.TestCase):
    def test_lists_what_the_client_paid_at_each_level(self):
        row = {"level": 40, "at": {"48": 1200, "47": 1400}}
        note = advice.quest_xp_note(row, 40, 48, 108080, 135100)
        self.assertEqual(note, "paid 1400 at level 47, 1200 at level 48; pays less after level 49 "
                               "(80% of the level done): turn it in first only if it is on the way")
        # Early in the level the cut is far away: only what was paid is listed.
        self.assertEqual(advice.quest_xp_note(row, 40, 48, 13000, 135100),
                         "paid 1400 at level 47, 1200 at level 48")
        self.assertIsNone(advice.quest_xp_note({"at": {"48": 1200}}, 40, 48, 13000, 135100))
        self.assertIn("pays less after level 49:", advice.quest_xp_note({"at": {"48": 1200}}, 40, 48))

    def test_quiet_for_a_quest_at_level_or_far_below(self):
        self.assertIsNone(advice.quest_xp_note({"at": {"48": 3900}}, 45, 48))
        self.assertIsNone(advice.quest_xp_note(None, 30, 48))


class EmptySlotTest(unittest.TestCase):
    def test_names_the_empty_slots(self):
        self.assertEqual(advice.empty_slot_names([14, 2, 13]), ["neck", "trinket 1", "trinket 2"])
        self.assertEqual(advice.empty_slot_names({1: 13}), ["trinket 1"])
        self.assertEqual(advice.empty_slot_names(None), [])


class QuestStatusTest(unittest.TestCase):
    NAMES = {10: "First Step", 11: "Other Path"}

    def status(self, q, quest_id=20, level=40, done=(), log_entry=None, fits=True):
        return advice.quest_status_line(q, quest_id, level, None if done is None else set(done), log_entry,
                                        lambda i: self.NAMES.get(i, "?"), fits)

    def quest(self, **over):
        return dict({"req_level": 30, "prereq_all": [], "prereq_any": [], "exclusive_to": []}, **over)

    def test_a_turned_in_quest_is_flagged_before_anything_else(self):
        line = self.status(self.quest(), done=[20], log_entry={"complete": True})
        self.assertIn("already turned in", line)
        self.assertIn("!!", line)

    def test_a_logged_quest_says_whether_it_is_ready(self):
        self.assertEqual(self.status(self.quest(), log_entry={"complete": True}),
                         "Status: in the quest log, ready to turn in")
        self.assertEqual(self.status(self.quest(), log_entry={}), "Status: in the quest log, in progress")

    def test_a_free_quest_can_be_taken(self):
        self.assertIn("can be taken now", self.status(self.quest(prereq_all=[10]), done=[10]))

    def test_every_block_is_named(self):
        line = self.status(self.quest(req_level=45, prereq_all=[10], prereq_any=[11, 12], exclusive_to=[13]),
                           done=[13], fits=False)
        self.assertTrue(line.startswith("Status: cannot be taken yet"))
        for part in ("not for this race or class", "needs level 45", "turn in first: [10] First Step",
                     "turn in one of: [11] Other Path, [12] ?", "closed by: [13] ?"):
            self.assertIn(part, line)

    def test_one_met_alternative_is_enough(self):
        self.assertIn("can be taken now", self.status(self.quest(prereq_any=[10, 11]), done=[11]))

    def test_without_a_snapshot_or_database_entry_it_does_not_guess(self):
        self.assertEqual(self.status(self.quest(), done=None), "Status: unknown (no snapshot)")
        self.assertIn("does not know its requirements", self.status(None))


if __name__ == "__main__":
    unittest.main()
