"""Read the game client's own cache: quests and creatures exactly as the server sent them.

The Forever client keeps what the server told it about every quest and creature the player has
met in <game>/Cache/WDB/<locale>/questcache.wdb and creaturecache.wdb. For a quest that is its
real level, minimum level, follow-up, objectives (NPC and item IDs with counts) and rewards;
for a creature its name and rank (elite, rare, boss). The quest database is Classic's with
corrections, so where the two differ the cache is the one that is right for Forever. It only
covers what this player's characters have seen, and it has no creature levels.

Record layouts are the ones documented by the opendata project
(github.com/wowlayerup-forever/opendata, tools/import_cache.py, MIT), worked out on build
1.60.1. A record that does not decode to exactly its stored length is skipped and counted,
never guessed at, so a client update that changes the layout yields fewer rows, not wrong ones.
"""
import struct
from pathlib import Path

QUEST_MAGIC, CREATURE_MAGIC = b"TSQW", b"BOMW"
QUEST_STRING_BITS = (9, 12, 12, 9, 10, 8, 10, 8, 11)
OBJECTIVE_FIXED = 41  # bytes before an objective's description length
OBJECTIVE_NPC, OBJECTIVE_ITEM = 0, 1
# Creature classification as the client stores it.
RANKS = {1: "elite", 2: "rareelite", 3: "worldboss", 4: "rare"}


class LayoutError(ValueError):
    pass


def read_records(path, magic):
    """(build number, [(record id, record bytes)]) of a .wdb file; (None, []) when it is not one."""
    data = Path(path).read_bytes()
    if len(data) < 24 or data[:4] != magic:
        return None, []
    build, = struct.unpack_from("<I", data, 4)
    records, pos = [], 24
    while pos + 8 <= len(data):
        rid, size = struct.unpack_from("<II", data, pos)
        if (rid == 0 and size == 0) or pos + 8 + size > len(data):
            break
        records.append((rid, data[pos + 8:pos + 8 + size]))
        pos += 8 + size
    return build, records


def _bits(raw, pos, width):
    value = 0
    for k in range(width):
        value = (value << 1) | ((raw[(pos + k) // 8] >> (7 - (pos + k) % 8)) & 1)
    return value


def _i32(raw, offset):
    return struct.unpack_from("<i", raw, offset)[0]


def parse_quest(rid, raw):
    if len(raw) < 488 or _i32(raw, 0) != rid:
        raise LayoutError("quest id does not match the record id")
    count = _i32(raw, 436)
    if not 0 <= count <= 20:
        raise LayoutError(f"implausible objective count {count}")
    offset, npcs, items = 488, [], []
    for _ in range(count):
        if offset + OBJECTIVE_FIXED + 2 > len(raw):
            raise LayoutError("objective runs past the record")
        kind, target, amount = _i32(raw, offset + 4), _i32(raw, offset + 9), _i32(raw, offset + 13)
        offset += OBJECTIVE_FIXED + 2 + raw[offset + OBJECTIVE_FIXED]
        if target > 0 and amount > 0:
            if kind == OBJECTIVE_NPC:
                npcs.append((target, amount))
            elif kind == OBJECTIVE_ITEM:
                items.append((target, amount))
    if offset + 12 > len(raw):
        raise LayoutError("string lengths run past the record")
    lengths, pos = [], 0
    for width in QUEST_STRING_BITS:
        lengths.append(_bits(raw, offset * 8 + pos, width))
        pos += width
    start = offset + (pos + 7) // 8
    if start + sum(lengths) != len(raw):
        raise LayoutError("strings do not end where the record does")
    title = raw[start:start + lengths[0]].decode("utf-8")
    if not title:
        raise LayoutError("empty title")
    pairs = lambda base, step, n: [(_i32(raw, base + step * k), _i32(raw, base + 4 + step * k)) for k in range(n)]
    return {
        "id": rid, "name": title, "level": _i32(raw, 8), "min_level": _i32(raw, 16),
        "next": _i32(raw, 36) if _i32(raw, 36) > 0 else None,
        "money": _i32(raw, 48) or None,
        "npcs": npcs, "items": items,
        "reward_items": [p for p in pairs(116, 16, 4) if p[0] > 0 and p[1] > 0],
        "choice_items": [p for p in pairs(180, 12, 6) if p[0] > 0 and p[1] > 0],
    }


def parse_creature(rid, raw):
    if len(raw) < 15:
        raise LayoutError("record shorter than its header")
    title, title_alt, cursor = _bits(raw, 0, 11), _bits(raw, 11, 11), _bits(raw, 22, 6)
    name_lengths = [_bits(raw, 29 + 11 * k, 11) for k in range(8)]
    offset = 15 + sum(name_lengths)
    if not name_lengths[0] or offset + 34 > len(raw):
        raise LayoutError("no name, or fixed fields run past the record")
    displays = _i32(raw, offset + 26)
    if not 0 <= displays <= 8:
        raise LayoutError(f"implausible display count {displays}")
    tail = offset + 34 + 12 * displays
    if tail + 48 > len(raw):
        raise LayoutError("fixed fields run past the record")
    quest_items = _i32(raw, tail + 8)
    if not 0 <= quest_items <= 32 or tail + 48 + title + title_alt + cursor + 4 * quest_items != len(raw):
        raise LayoutError("fields do not add up to the record length")
    row = {"id": rid, "name": raw[15:15 + name_lengths[0]].rstrip(b"\0").decode("utf-8"),
           "rank": RANKS.get(raw[offset + 17])}
    if title:
        row["subname"] = raw[tail + 48:tail + 48 + title].rstrip(b"\0").decode("utf-8")
    return row


def _load(path, magic, parse):
    rows, skipped = {}, 0
    try:
        build, records = read_records(path, magic)
    except OSError:
        return {}, 0, None
    for rid, raw in records:
        try:
            rows[rid] = parse(rid, raw)
        except (LayoutError, UnicodeDecodeError, struct.error, IndexError):
            skipped += 1
    return rows, skipped, build


def cache_dirs(wow_dir):
    """Every locale folder of the client cache (a client that changed language has several)."""
    root = Path(wow_dir) / "Cache" / "WDB"
    return sorted(p for p in root.iterdir() if p.is_dir()) if root.is_dir() else []


def load(wow_dir):
    """{"quests": {id: row}, "creatures": {id: row}, "skipped": n, "build": n} from the client cache.

    Empty tables when the client has no cache yet; never raises for a missing or odd file."""
    out = {"quests": {}, "creatures": {}, "skipped": 0, "build": None}
    for folder in cache_dirs(wow_dir):
        for key, name, magic, parse in (("quests", "questcache.wdb", QUEST_MAGIC, parse_quest),
                                        ("creatures", "creaturecache.wdb", CREATURE_MAGIC, parse_creature)):
            rows, skipped, build = _load(folder / name, magic, parse)
            out[key].update(rows)
            out["skipped"] += skipped
            out["build"] = build or out["build"]
    return out
