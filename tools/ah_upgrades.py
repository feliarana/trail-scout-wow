"""Gear on the auction house that beats what the character wears, by its stat weights.

Usage: ah_upgrades.py [--char NAME] [--fetch] [--items PATH] [--days N] [--max-gold N] [--top N]

Prices come from the last Auctionator scan; stats from the opendata item table
(github.com/wowlayerup-forever/opendata, data/client/items.jsonl), which is not shipped with
this repo: `--fetch` downloads it to data/opendata_items.jsonl, `--items PATH` or the
OPENDATA_ITEMS environment variable point at a copy.

What it cannot score, and says so: greens with a random suffix ("of the Monkey"), whose stats
are not in the table, and the items Blizzard left out of the game files.
"""
import datetime as dt
import json
import os
import sys
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import analyze  # noqa: E402
import config  # noqa: E402
import inventory  # noqa: E402
from common import load_q, load_snapshot, main_character, money, take_char_arg  # noqa: E402

ITEMS_URL = "https://raw.githubusercontent.com/wowlayerup-forever/opendata/main/data/client/items.jsonl"
DEFAULT_ITEMS = Path(__file__).resolve().parent.parent / "data" / "opendata_items.jsonl"

# opendata stat name -> the key the addon's weights use.
STAT_KEYS = {
    "stamina": "sta", "intellect": "int", "strength": "str", "agility": "agi", "spirit": "spi",
    "attack_power": "ap", "ranged_attack_power": "rap", "spell_power": "sp", "spell_damage": "sp",
    "spell_healing": "heal", "mana_regen": "mp5", "bonus_armor": "armor", "defense_rating": "def",
}
# The table has ratings where the weights are per 1%: Classic's level 60 conversions, not
# checked on Forever. Printed with the results.
RATING_PER_PERCENT = {"crit_rating": ("crit", 14.0), "hit_rating": ("hit", 10.0)}

# inventory_type -> (group shown, snapshot slots it competes with)
SLOTS = {
    1: ("Head", ["INVTYPE_HEAD"]), 2: ("Neck", ["INVTYPE_NECK"]), 3: ("Shoulder", ["INVTYPE_SHOULDER"]),
    5: ("Chest", ["INVTYPE_CHEST", "INVTYPE_ROBE"]), 20: ("Chest", ["INVTYPE_CHEST", "INVTYPE_ROBE"]),
    6: ("Waist", ["INVTYPE_WAIST"]), 7: ("Legs", ["INVTYPE_LEGS"]), 8: ("Feet", ["INVTYPE_FEET"]),
    9: ("Wrist", ["INVTYPE_WRIST"]), 10: ("Hands", ["INVTYPE_HAND"]), 11: ("Finger", ["INVTYPE_FINGER"]),
    12: ("Trinket", ["INVTYPE_TRINKET"]), 16: ("Back", ["INVTYPE_CLOAK"]),
    15: ("Ranged", list(analyze.RANGED)), 26: ("Ranged", list(analyze.RANGED)), 25: ("Ranged", list(analyze.RANGED)),
}
MELEE = {13: "One-hand", 21: "Main hand", 22: "Off hand", 17: "Two-hand", 14: "Shield", 23: "Held in off-hand"}
MELEE_SLOTS = ["INVTYPE_WEAPON", "INVTYPE_WEAPONMAINHAND", "INVTYPE_WEAPONOFFHAND", "INVTYPE_2HWEAPON",
               "INVTYPE_SHIELD", "INVTYPE_HOLDABLE"]
PAIRED = {"Finger": 2, "Trinket": 2}  # two of them are worn: a new one replaces the worse

# Weapon subclasses each class can train, Classic rule (0 axe, 1 2H axe, 2 bow, 3 gun, 4 mace,
# 5 2H mace, 6 polearm, 7 sword, 8 2H sword, 10 staff, 13 fist, 15 dagger, 16 thrown,
# 18 crossbow, 19 wand). Whether it is trained is the character's business: the tooltip says.
CLASS_WEAPONS = {
    # No thrown for hunters: they can hold one, but shots need a bow, a gun or a crossbow.
    "HUNTER": {0, 1, 2, 3, 6, 7, 8, 10, 13, 15, 18},
    "WARRIOR": {0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 13, 15, 16, 18},
    "ROGUE": {2, 3, 4, 7, 13, 15, 16, 18},
    "PALADIN": {0, 1, 4, 5, 6, 7, 8},
    "SHAMAN": {0, 1, 4, 5, 10, 13, 15},
    "DRUID": {4, 5, 10, 13, 15},
    "PRIEST": {4, 10, 15, 19}, "MAGE": {7, 10, 15, 19}, "WARLOCK": {7, 10, 15, 19},
}
ARMOR_NAMES = {1: "Cloth", 2: "Leather", 3: "Mail", 4: "Plate", 6: "Shield"}


def addon_stats(item):
    """An opendata item's stats under the addon's keys, with weapon damage per second."""
    stats = {}
    for key, value in (item.get("stats") or {}).items():
        if key in STAT_KEYS:
            stats[STAT_KEYS[key]] = stats.get(STAT_KEYS[key], 0) + value
        elif key in RATING_PER_PERCENT:
            name, per = RATING_PER_PERCENT[key]
            stats[name] = stats.get(name, 0) + value / per
    if item.get("armor"):
        stats["armor"] = stats.get("armor", 0) + item["armor"]
    damage = item.get("damage") or {}
    if damage.get("speed_ms"):
        stats["dps"] = (damage.get("min", 0) + damage.get("max", 0)) / 2 / (damage["speed_ms"] / 1000)
    return stats


def usable(item, cls, level):
    """Whether the class can ever wear it and the level allows it. A profession requirement
    is reported apart: None when it needs a skill."""
    if (item.get("required_level") or 0) > level:
        return False
    if item.get("required_skill"):
        return None
    kind, sub = item.get("item_class"), item.get("item_subclass")
    if kind == 4 and sub in (1, 2, 3, 4):
        limit = analyze.ARMOR_LIMIT.get(cls)
        return not limit or sub <= (limit[1] if level >= 40 else limit[0])
    if kind == 4 and sub == 6:
        return cls in analyze.SHIELD_CLASSES
    if kind == 2:
        allowed = CLASS_WEAPONS.get(cls)
        return not allowed or sub in allowed
    return True


def worn_scores(equipment, weights, addon_keys):
    """{snapshot slot: [score, name] per item worn there}."""
    out = {}
    for item in analyze.as_slot_map(equipment).values():
        if isinstance(item, dict) and item.get("slot"):
            out.setdefault(item["slot"], []).append((analyze.score(item, weights, addon_keys), item.get("name")))
    return out


def baseline(group, slots, worn):
    """(score to beat, name of what it replaces). An empty slot is beaten by anything."""
    have = sorted(pair for slot in slots for pair in worn.get(slot, []))
    wanted = PAIRED.get(group, 1)
    if len(have) < wanted:
        return 0.0, "an empty slot"
    return have[0]


def candidates(items, prices, equipment, weights, addon_keys, cls, level, day=None):
    """Rows better than what is worn: dicts with group, id, name, delta, price, stats, replaces.
    Also returns how many priced items could not be read (no stats row) or need a profession."""
    worn = worn_scores(equipment, weights, addon_keys)
    melee = sorted(pair for slot in MELEE_SLOTS for pair in worn.get(slot, []))
    rows, unreadable, need_skill = [], 0, 0
    for item_id, price in prices.items():
        if not price.get("min") or (day and price.get("day") != day):
            continue
        item = items.get(item_id)
        if not item or item.get("inventory_type") in (None, 0):
            continue
        if not item.get("name"):
            unreadable += 1
            continue
        kind = item["inventory_type"]
        if kind not in SLOTS and kind not in MELEE:
            continue
        can = usable(item, cls, level)
        if can is None:
            need_skill += 1
        if not can:
            continue
        stats = addon_stats(item)
        if kind in MELEE:
            group = MELEE[kind]
            slot = "INVTYPE_2HWEAPON" if kind == 17 else "INVTYPE_WEAPON"
            if kind == 17:
                base, replaces = sum(score for score, _ in melee), " + ".join(str(n) for _, n in melee) or "empty hands"
            else:
                base, replaces = melee[0] if melee else (0.0, "an empty hand")
        else:
            group, slots = SLOTS[kind]
            slot = slots[0] if group != "Ranged" else "INVTYPE_RANGEDRIGHT"
            base, replaces = baseline(group, slots, worn)
        mine = analyze.score({"stats": stats, "slot": slot}, weights, addon_keys)
        if mine - base > 0.5:
            rows.append({"group": group, "id": item_id, "name": item["name"], "delta": mine - base,
                         "price": price["min"], "stats": stats, "replaces": replaces,
                         "type": ARMOR_NAMES.get(item.get("item_subclass")) if item.get("item_class") == 4 else None,
                         "level": item.get("required_level") or 0})
    return rows, unreadable, need_skill


def load_items(path):
    items = {}
    with open(path, encoding="utf-8") as lines:
        for line in lines:
            row = json.loads(line)
            items[row["item_id"]] = row
    return items


def suffix_count():
    """Auction entries keyed by a random-suffix item ("gr:15231:..."), which have no fixed stats."""
    import cbor2
    import lupa
    if not config.AUCTIONATOR_SV.exists():
        return 0
    lua = lupa.LuaRuntime(encoding=None, register_eval=False)
    lua.execute(config.AUCTIONATOR_SV.read_bytes())
    db = lua.globals()[b"AUCTIONATOR_PRICE_DATABASE"]
    count = 0
    for key, blob in (db.items() if db is not None else []):
        realm = key.decode() if isinstance(key, bytes) else str(key)
        if realm.startswith("__") or (config.AUCTION_REALM_KEY and realm != config.AUCTION_REALM_KEY):
            continue
        chunks = [blob] if isinstance(blob, bytes) else \
            [c for c in blob.values() if isinstance(c, bytes)] if hasattr(blob, "values") else []
        for chunk in chunks:
            data = cbor2.loads(chunk)
            if isinstance(data, dict):
                count += sum(1 for raw in data if not (raw.decode() if isinstance(raw, bytes) else str(raw)).isdigit())
    return count


def fmt_stats(stats):
    order = ["dps", "agi", "str", "int", "sta", "spi", "ap", "rap", "sp", "heal", "mp5", "crit", "hit", "armor"]
    parts = []
    for key in order + sorted(k for k in stats if k not in order):
        if stats.get(key):
            value = stats[key]
            parts.append(f"{value:.1f} {key}" if isinstance(value, float) and value % 1 else f"{int(value)} {key}")
    return ", ".join(parts) or "no stats the weights count"


def option(argv, flag, cast=str):
    if flag in argv:
        i = argv.index(flag)
        if i + 1 >= len(argv):
            sys.exit(f"{flag} needs a value")
        value = cast(argv[i + 1])
        del argv[i:i + 2]
        return value
    return None


def main():
    argv = sys.argv[1:]
    take_char_arg(argv)
    fetch = "--fetch" in argv
    path = Path(option(argv, "--items") or os.environ.get("OPENDATA_ITEMS") or DEFAULT_ITEMS)
    days = option(argv, "--days", int) or 0
    top = option(argv, "--top", int) or 3
    max_gold = option(argv, "--max-gold", float)
    if fetch:
        path.parent.mkdir(parents=True, exist_ok=True)
        print(f"Downloading the item table to {path} ...")
        request = urllib.request.Request(ITEMS_URL, headers={"User-Agent": "trail-scout-tools"})
        with urllib.request.urlopen(request, timeout=120) as response, open(path, "wb") as out:
            out.write(response.read())
    if not path.exists():
        sys.exit(f"No item table at {path}.\nRun this once with --fetch (downloads about 12 MB from\n"
                 f"{ITEMS_URL}),\nor point --items / OPENDATA_ITEMS at a copy of opendata's data/client/items.jsonl.")

    snap, _ = load_snapshot(main_character())
    cls, level = snap.get("class"), snap.get("level") or 0
    weights, addon_keys, source = analyze.gear_weights(snap, cls)
    if not weights:
        sys.exit("No stat weights for this character: type /scout weights in game, or set config.STAT_WEIGHTS.")
    prices, _, latest = inventory.load_auctionator()
    if not latest:
        sys.exit("No Auctionator prices: run a full scan at the auction house and /reload.")
    age = (dt.date.today() - latest).days
    items = load_items(path)
    Q = load_q()

    since = latest - dt.timedelta(days=days)
    fresh = {i: p for i, p in prices.items() if p.get("day") and p["day"] >= since}
    rows, unreadable, need_skill = candidates(items, fresh, snap.get("equipment"), weights, addon_keys, cls, level)
    budget = max_gold * 10000 if max_gold is not None else (snap.get("money") or 0)
    print(f"{snap.get('name')} — {cls} level {level}, {money(snap.get('money'))} | weights: {source}")
    print(f"Auction scan {latest} ({age} day(s) ago), {len(fresh)} fixed-stat items priced"
          + (f" in the last {days + 1} days" if days else " that day"))
    if age > 1:
        print("  !! Old scan: prices and stock have moved. Run a full Auctionator scan and /reload.")

    by_group = {}
    for row in rows:
        by_group.setdefault(row["group"], []).append(row)
    if not by_group:
        print("\nNothing on the auction house beats what is worn, among the items that could be read.")
    for group in sorted(by_group, key=lambda g: -max(r["delta"] for r in by_group[g])):
        best = sorted(by_group[group], key=lambda r: -r["delta"])
        print(f"\n== {group} (replaces {best[0]['replaces']}) ==")
        for row in best[:top]:
            es = (Q.get("items", {}).get(row["id"]) or {}).get("name_es")
            name = f"{row['name']} / {es}" if es else row["name"]
            dear = "  !! more than the gold you have" if row["price"] > budget else ""
            kind = f", {row['type']}" if row["type"] else ""
            print(f"  +{row['delta']:.1f}  {name} — {money(row['price'])}{dear}")
            print(f"         {fmt_stats(row['stats'])} (level {row['level']}{kind})")
        cheap = min(by_group[group], key=lambda r: r["price"] / r["delta"])
        if cheap is not best[0]:
            print(f"  best per gold: {cheap['name']} +{cheap['delta']:.1f} for {money(cheap['price'])}")

    print("\nNot scored:")
    print(f"  {suffix_count()} auction entries are random-suffix greens (\"of the Monkey\"): their stats are not in the table.")
    print(f"  {unreadable} priced items have no name or stats in the table (hidden from the game files).")
    print(f"  {need_skill} need a profession skill and were left out.")
    print("Before buying: the prices are the scan's lowest and may be gone; armor and weapon types follow\n"
          "Classic's class rules (red text in the tooltip means not usable); crit and hit ratings were\n"
          "turned into percent at 14 and 10 per 1%, Classic's level 60 values, not checked on Forever.")


if __name__ == "__main__":
    main()
