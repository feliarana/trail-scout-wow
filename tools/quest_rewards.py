"""Quests whose reward beats what the character wears, by its stat weights.

Usage: quest_rewards.py [--char NAME] [--items PATH] [--below N] [--above N] [--all]

Rewards come from the game client's own cache for quests it has met (tools/wdb.py) and, for
the rest, from the quest database, whose item table lists the quests that reward each item.
Stats come from the opendata item table: see tools/ah_upgrades.py (`--fetch` there downloads
it). By default only quests the character has not turned in, can take by level, race and
class, and that sit from 8 levels below to 3 above are listed; `--all` lifts the level window.
Trinkets are listed even with no stats in the table: most of what a trinket does is an
effect the table does not describe.
"""
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import ah_upgrades  # noqa: E402
import analyze  # noqa: E402
from common import (client_cache, fits_character, item_name, load_q, load_snapshot, main_character,  # noqa: E402
                    quest_name, take_char_arg, zone_name)

TRINKET = 12


def reward_ids(q, cached):
    """(item ids, source): the client's own list when it has one, else the quest database's."""
    mine = [i for i, _ in ((cached or {}).get("reward_items") or []) + ((cached or {}).get("choice_items") or [])]
    if mine:
        return mine, "client"
    return list((q or {}).get("rewards") or []), "database"


def rows_for(Q, cache, items, snap, weights, addon_keys, below=8, above=3, every=False):
    """One row per reward worth a look: dicts with quest, level, state, source, group, name,
    delta (None for a trinket the table has no stats for), stats, replaces."""
    cls, level = snap.get("class"), snap.get("level") or 0
    done = set(snap.get("completedQuests") or [])
    logged = {q.get("id") for q in snap.get("quests") or [] if isinstance(q, dict)}
    out = []
    for qid in sorted(set(Q["quests"]) | set(cache)):
        q, cached = Q["quests"].get(qid), cache.get(qid)
        if qid in done or (q and not fits_character(q)):
            continue
        qlevel = (cached or {}).get("level") or (q or {}).get("level") or 0
        need = (cached or {}).get("min_level") or (q or {}).get("req_level") or 0
        if qid not in logged and (need > level or (not every and not level - below <= qlevel <= level + above)):
            continue
        ids, source = reward_ids(q, cached)
        if not ids:
            continue
        prices = {i: {"min": 1} for i in ids}
        scored, _, _ = ah_upgrades.candidates(items, prices, snap.get("equipment"), weights, addon_keys, cls, level)
        if not q and qid not in logged:
            continue  # a cached quest the database lacks: nothing says this character can take it
        state = "in the log" if qid in logged else "not taken"
        base = {"quest": qid, "level": qlevel, "state": state, "source": source}
        seen = set()
        for row in scored:
            seen.add(row["id"])
            out.append(dict(base, group=row["group"], id=row["id"], name=row["name"], delta=row["delta"],
                            stats=row["stats"], replaces=row["replaces"]))
        for i in ids:
            item = items.get(i) or {}
            if i not in seen and item.get("inventory_type") == TRINKET:
                out.append(dict(base, group="Trinket", id=i, name=item.get("name"), delta=None,
                                stats=ah_upgrades.addon_stats(item), replaces=None))
    return sorted(out, key=lambda r: (r["delta"] is None, -(r["delta"] or 0), r["quest"]))


def main():
    argv = sys.argv[1:]
    take_char_arg(argv)
    path = Path(ah_upgrades.option(argv, "--items") or os.environ.get("OPENDATA_ITEMS") or ah_upgrades.DEFAULT_ITEMS)
    below = ah_upgrades.option(argv, "--below", int)
    above = ah_upgrades.option(argv, "--above", int)
    if not path.exists():
        sys.exit(f"No item table at {path}.\nRun tools/ah_upgrades.py --fetch once, or point --items / "
                 "OPENDATA_ITEMS at a copy of opendata's data/client/items.jsonl.")
    snap, _ = load_snapshot(main_character())
    weights, addon_keys, source = analyze.gear_weights(snap, snap.get("class"))
    if not weights:
        sys.exit("No stat weights for this character: type /scout weights in game, or set config.STAT_WEIGHTS.")
    Q = load_q()
    rows = rows_for(Q, client_cache()["quests"], ah_upgrades.load_items(path), snap, weights, addon_keys,
                    8 if below is None else below, 3 if above is None else above, "--all" in argv)
    print(f"{snap.get('name')} — {snap.get('class')} level {snap.get('level')} | weights: {source}")
    if not rows:
        print("No quest reward known to the client or the quest database beats what is worn.")
        return
    for row in rows:
        q = Q["quests"].get(row["quest"]) or {}
        gain = f"{row['delta']:+6.1f}" if row["delta"] is not None else "     ?"
        local = item_name(Q, row["id"])
        name = local if local and not str(local).startswith("item ") else (row["name"] or f"item {row['id']}")
        zone = zone_name(Q, q["zone"]) if q.get("zone") else "?"
        print(f"{gain}  {row['group']:<9} {name} [{row['id']}] — {ah_upgrades.fmt_stats(row['stats']) or 'no stats in the table'}")
        print(f"        [{row['quest']}] {quest_name(Q, row['quest'])} (lvl {row['level']}, {zone}) — {row['state']}"
              f", rewards from the {row['source']}" + (f"; replaces {row['replaces']}" if row["replaces"] else ""))
    print("\nThe quest database does not say which rewards are a choice. Trinkets marked ? have an "
          "effect the item table does not score: read the tooltip. Ratings use Classic's level 60 "
          "conversions, not checked on Forever.")


if __name__ == "__main__":
    main()
