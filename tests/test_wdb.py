"""Unit tests for tools/wdb.py (the game client's cache) and the guide lines built from it.

Run with: .venv/bin/python -m unittest discover -s tests -p "test_*.py"
"""
import struct
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
import advice  # noqa: E402
import wdb  # noqa: E402


def pack_bits(fields):
    """[(value, width)] as MSB-first bits, padded to whole bytes."""
    bits = "".join(format(value, f"0{width}b") for value, width in fields)
    bits += "0" * (-len(bits) % 8)
    return bytes(int(bits[i:i + 8], 2) for i in range(0, len(bits), 8))


def quest_record(qid, title, level, min_level, objectives, choices=(), next_quest=0):
    fixed = bytearray(488)
    for offset, value in ((0, qid), (8, level), (16, min_level), (36, next_quest), (436, len(objectives))):
        struct.pack_into("<i", fixed, offset, value)
    for k, (item, count) in enumerate(choices):
        struct.pack_into("<ii", fixed, 180 + 12 * k, item, count)
    body = b""
    for kind, target, amount in objectives:
        entry = bytearray(wdb.OBJECTIVE_FIXED + 2)
        struct.pack_into("<i", entry, 4, kind)
        struct.pack_into("<i", entry, 9, target)
        struct.pack_into("<i", entry, 13, amount)
        body += bytes(entry)
    text = title.encode("utf-8")
    lengths = pack_bits([(len(text), 9)] + [(0, w) for w in wdb.QUEST_STRING_BITS[1:]])
    return bytes(fixed) + body + lengths + text


def creature_record(name, rank, subname=""):
    raw_name, raw_sub = name.encode("utf-8") + b"\0", (subname.encode("utf-8") + b"\0") if subname else b""
    header = pack_bits([(len(raw_sub), 11), (0, 11), (0, 6), (0, 1), (len(raw_name), 11)] + [(0, 11)] * 7)
    fixed = bytearray(34)
    fixed[17] = rank
    return header + raw_name + bytes(fixed) + bytes(48) + raw_sub


def wdb_file(folder, name, magic, records):
    data = magic + struct.pack("<I", 71037) + bytes(16)
    for rid, raw in records:
        data += struct.pack("<II", rid, len(raw)) + raw
    (folder / name).write_bytes(data + bytes(8))


class CacheTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.folder = Path(self.tmp.name) / "Cache" / "WDB" / "esMX"
        self.folder.mkdir(parents=True)

    def tearDown(self):
        self.tmp.cleanup()

    def test_quests_and_creatures_are_read_and_odd_records_skipped(self):
        wdb_file(self.folder, "questcache.wdb", wdb.QUEST_MAGIC, [
            (515, quest_record(515, "Elixir de agonía", 30, 24,
                               [(wdb.OBJECTIVE_ITEM, 3388, 1), (wdb.OBJECTIVE_NPC, 2372, 8), (5, 99, 1)],
                               choices=[(3749, 1), (3747, 1)], next_quest=517)),
            (999, b"\x01" * 600),               # a layout this reader does not know
            (7, quest_record(8, "Wrong id", 1, 1, [])),
        ])
        wdb_file(self.folder, "creaturecache.wdb", wdb.CREATURE_MAGIC, [
            (2427, creature_record("Carcelero Borhuin", 0)),
            (247126, creature_record("Atrexis", 1, "el Caballero de la tumba")),
            (5, b"\x00" * 10),
        ])
        cache = wdb.load(self.tmp.name)
        self.assertEqual(cache["build"], 71037)
        self.assertEqual(list(cache["quests"]), [515])
        quest = cache["quests"][515]
        self.assertEqual((quest["name"], quest["level"], quest["min_level"], quest["next"]), ("Elixir de agonía", 30, 24, 517))
        self.assertEqual(quest["items"], [(3388, 1)])
        self.assertEqual(quest["npcs"], [(2372, 8)])
        self.assertEqual(quest["choice_items"], [(3749, 1), (3747, 1)])
        self.assertEqual(cache["creatures"][2427], {"id": 2427, "name": "Carcelero Borhuin", "rank": None})
        self.assertEqual(cache["creatures"][247126]["rank"], "elite")
        self.assertEqual(cache["creatures"][247126]["subname"], "el Caballero de la tumba")
        self.assertEqual(cache["skipped"], 3)

    def test_a_client_with_no_cache_gives_empty_tables(self):
        empty = wdb.load(Path(self.tmp.name) / "nowhere")
        self.assertEqual((empty["quests"], empty["creatures"], empty["skipped"]), ({}, {}, 0))
        (self.folder / "questcache.wdb").write_bytes(b"not a cache file at all")
        self.assertEqual(wdb.load(self.tmp.name)["quests"], {})


class ClientQuestLinesTest(unittest.TestCase):
    CACHED = {"id": 515, "name": "Elixir de agonía", "level": 30, "min_level": 24, "next": 517, "money": 12345,
              "npcs": [], "items": [(3508, 1), (3388, 1)], "reward_items": [], "choice_items": [(3749, 1), (3747, 1)]}

    def test_lines_say_what_the_client_holds_and_where_the_database_differs(self):
        db = {"level": 30, "req_level": 23, "objectives": {3: [[3388, None, 0], [9999, None, 0]]}}
        lines = advice.client_quest_lines(self.CACHED, db, lambda i: f"item{i}", lambda i: f"npc{i}")
        self.assertEqual(lines[0], "Client cache: level 30 (req 24), next quest 517")
        self.assertEqual(lines[1], "  asks for: 1x item3508 [3508], 1x item3388 [3388]")
        self.assertEqual(lines[2], "  pick one of: item3749 [3749], item3747 [3747]")
        self.assertEqual(lines[3], "  money: 1g 23s 45c")
        self.assertEqual(lines[4], "  !! differs from the quest database (the client is right): database says level 30 (req 23); "
                                   "database does not list item3508; database also lists item9999")

    def test_agreement_adds_no_warning_and_no_cache_adds_nothing(self):
        db = {"level": 30, "req_level": 24, "objectives": {3: [[3508, None, 0], [3388, None, 0]]}}
        lines = advice.client_quest_lines(self.CACHED, db, str, str)
        self.assertFalse(any("differs" in line for line in lines))
        self.assertEqual(advice.client_quest_lines(None, db, str, str), [])


if __name__ == "__main__":
    unittest.main()
