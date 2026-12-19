"""Class and profession pointers built from the snapshot: where talent and perk points can go
(with the game's own descriptions) and what each profession needs next.

Pure functions that return lines of text, used by analyze.py. Everything comes from what the
client reported; rules taken from Classic are labelled as such.
"""

import re

# Recipe difficulty as the client reports it (relativeDifficulty), best skill-up first.
DIFFICULTY = {"0": "orange", "1": "yellow", "2": "green", "3": "gray",
              "optimal": "orange", "medium": "yellow", "easy": "green", "trivial": "gray"}
SKILL_UP = ("orange", "yellow")
# Skinning in the client languages the tools know (the snapshot stores localized names).
SKINNING_NAMES = {"skinning", "desuello"}
# Gathering skills level by gathering, not by recipes: their recipe list is ignored (the
# client can report another profession's list for them).
GATHERING_NAMES = SKINNING_NAMES | {"fishing", "pesca", "herbalism", "herboristería", "herboristeria"}
# Points from the cap at which the next rank should already be planned.
NEAR_CAP = 15
MAX_DESC = 150
# Trait systems and trees seen on the Forever client (the client gives them no name). The
# Legacy trees were identified by their perks: cooking and gathering perks, Well Rested and
# Talented, reputation and honour perks.
SYSTEM_NAMES = {45: "Legacy"}
TREE_NAMES = {1187: "Professions", 1188: "Adventure", 1189: "Resourcefulness"}


def _short(text, limit=MAX_DESC):
    text = " ".join(str(text or "").split())
    return text if len(text) <= limit else text[:limit - 1] + "…"


def _points(trees):
    """(spent, available, max) over a set of trees. Trees of one system share a currency, so
    each currency ID is counted once."""
    seen = {}
    for tree in trees:
        for cur in tree.get("currencies") or []:
            seen[cur.get("id")] = cur
    spent = sum(c.get("spent") or 0 for c in seen.values())
    available = sum(c.get("available") or 0 for c in seen.values())
    cap = sum(c.get("max") or 0 for c in seen.values())
    return spent, available, cap


def _buyable(tree):
    """Nodes a point can go into right now, top row first."""
    nodes = sorted(tree.get("nodes") or [], key=lambda n: (n.get("y") or 0, n.get("x") or 0))
    return [n for n in nodes if n.get("canBuy") and (n.get("rank") or 0) < (n.get("max") or 0)]


def _node_line(node, tree_name=None):
    line = f"    - {node.get('name')} {node.get('rank') or 0}/{node.get('max')}"
    if tree_name:
        line += f" [{tree_name}]"
    if node.get("desc"):
        line += f": {_short(node['desc'])}"
    return line


def tree_lines(title, trees, earned_label=False):
    """Lines for one set of trait trees (class talents, or one perk system). With
    `earned_label` the currency maximum is what the account has earned, not a level cap."""
    spent, available, cap = _points(trees)
    head = f"{title}: {spent} spent"
    if cap:
        head += f" of {cap} earned" if earned_label else f" of {cap}"
    if not available:
        return [head + ", no points to spend"]
    lines = [head + f" — !! {available} unspent"]
    options = [(n, TREE_NAMES.get(tree.get("treeID"))) for tree in trees for n in _buyable(tree)]
    if options:
        lines.append("  a point can go into:")
        lines += [_node_line(n, name) for n, name in options]
    else:
        lines.append("  the addon did not report which talents accept a point")
    return lines


def talent_lines(snap):
    lines = []
    talents = snap.get("talents") or {}
    if talents.get("trees"):
        lines += tree_lines("Class talents", talents["trees"])
    systems = snap.get("traitSystems")
    readable = [sy for sy in systems or [] if any(t.get("nodes") for t in sy.get("trees") or [])]
    for system in readable:
        sid = system.get("systemID")
        name = system.get("name") or SYSTEM_NAMES.get(sid) or f"Perk system {sid}"
        lines += tree_lines(f"{name} points", system.get("trees") or [], earned_label=True)
    if "traitSystems" not in snap:
        lines.append("Other perk trees (legacy points): not captured, the addon is older than this tool: /reload")
    elif not readable:
        lines.append("Other perk trees (legacy points): the client reported none through the trait API "
                     "(see traitApi in the snapshot); ask the player for their legacy points")
    return lines


def skinning_max_level(skill):
    """Highest mob level a skinning skill can skin, by the Classic rule."""
    return skill // 5 if skill >= 100 else skill // 10 + 10


# Reagents bought from trade vendors, in copper (Classic prices, not confirmed on Forever).
VENDOR_REAGENTS = {2320: 10, 2321: 100, 4291: 500, 8343: 2000, 14341: 5000, 4289: 50,
                   2324: 25, 2604: 50, 2605: 100, 4340: 350, 4341: 500, 4342: 2500, 2325: 1000}
MAX_COSTED = 25


def _coins(copper):
    sign, copper = ("-" if copper < 0 else ""), abs(int(copper))
    gold, silver, rest = copper // 10000, copper // 100 % 100, copper % 100
    return sign + (f"{gold}g " if gold else "") + f"{silver}s {rest}c"


def recipe_cost_lines(snap, prices, ah_cut=0.05, item_names=None):
    """Material cost against the auction price of what each known recipe makes, best profit
    first. `prices` is inventory.load_auctionator()'s {itemID: {"min": copper, "day": date}}.
    Recipes captured without reagents (older snapshots) are skipped."""
    lines = []
    for profession, known in sorted((snap.get("recipes") or {}).items()):
        rows, day, with_parts = [], None, 0
        for recipe in known.get("list") or []:
            reagents = recipe.get("reagents") or []
            if not reagents:
                continue
            with_parts += 1
            cost, unknown = 0, []
            for reagent in reagents:
                auction = (prices.get(reagent.get("id")) or {}).get("min")
                vendor = VENDOR_REAGENTS.get(reagent.get("id"))
                each = min(p for p in (auction, vendor) if p) if (auction or vendor) else None
                if each is None:
                    # The client may not have the name cached yet: fall back to the item database.
                    unknown.append(str(reagent.get("name") or (item_names or {}).get(reagent.get("id"))
                                       or f"item {reagent.get('id')}"))
                else:
                    cost += each * (reagent.get("n") or 1)
            sale = prices.get(recipe.get("makes")) or {}
            day = day or sale.get("day")
            colour = DIFFICULTY.get(str(recipe.get("color")).lower(), "?")
            name = f"{recipe.get('name')} [{colour}]"
            missing = f" + unpriced: {', '.join(unknown)}" if unknown else ""
            if not sale.get("min"):
                rows.append((None, f"      {name}: materials {_coins(cost)}{missing}, no auction price for the result"))
                continue
            net = int(sale["min"] * (recipe.get("count") or 1) * (1 - ah_cut))
            profit = net - cost
            rows.append((profit, f"      {name}: materials {_coins(cost)}{missing}, sells {_coins(net)} net"
                                 f" ({sale.get('seen', '?')} listed) -> {_coins(profit)}"))
        if not rows:
            continue
        rows.sort(key=lambda row: (row[0] is None, -(row[0] or 0)))
        lines.append(f"{profession}: recipe costs at auction prices of {day or 'the last scan'} "
                     f"(after the {ah_cut:.0%} cut; thread, salt and dye at Classic vendor prices)")
        lines.extend(text for _, text in rows[:MAX_COSTED])
        if len(rows) > MAX_COSTED:
            lines.append(f"      ... and {len(rows) - MAX_COSTED} more")
    return lines


# Skill points gained since a recipe list was read before it is called old.
STALE_RECIPE_POINTS = 10


def pet_training_note(pet):
    """What to say about a pet's training points. The addon saves how many are left when the
    client reports them; a snapshot without them only allows Classic's total."""
    points = pet.get("trainingPoints")
    if points is not None:
        return f"training points left: {points}"
    loyalty = re.search(r"\d+", str(pet.get("loyalty") or ""))
    level = pet.get("level")
    if loyalty and isinstance(level, int):
        total = level * (int(loyalty.group()) - 1)
        return (f"training points left: not reported by this client; {total} in total at loyalty "
                f"{loyalty.group()} (Classic rule: level x (loyalty - 1)), what is spent is unknown")
    return "training points left: not reported by this client"


GEAR_SLOT_NAMES = {1: "head", 2: "neck", 3: "shoulder", 5: "chest", 6: "waist", 7: "legs", 8: "feet",
                   9: "wrist", 10: "hands", 11: "finger 1", 12: "finger 2", 13: "trinket 1",
                   14: "trinket 2", 15: "back", 16: "main hand"}


def empty_slot_names(slots):
    """Names of the empty equipment slots the snapshot lists (upkeep.emptySlots)."""
    if isinstance(slots, dict):
        slots = slots.values()
    return [GEAR_SLOT_NAMES.get(int(s), f"slot {s}") for s in sorted(slots or [])]


NEAR_LEVEL = 0.75  # share of the level done from which the next level's XP cut is worth saying


def quest_xp_note(row, quest_level, level, xp=None, xp_max=None):
    """What to say under a finished quest about its XP falling: the numbers the client gave at
    each level so far (TrailScoutHistory.questXp), and a warning when the next level cuts it
    and that level is close (NEAR_LEVEL; always when the progress is not given).
    None when there is nothing to say."""
    parts = []
    seen = (row or {}).get("at") or {}
    if isinstance(seen, list):
        seen = {i + 1: v for i, v in enumerate(seen) if v}
    seen = {int(k): v for k, v in seen.items() if str(k).isdigit() and v}
    if len(seen) >= 2:
        parts.append("paid " + ", ".join(f"{seen[k]} at level {k}" for k in sorted(seen)))
    gap = level - quest_level if quest_level and quest_level > 0 else None
    close = xp is None or not xp_max or xp / xp_max >= NEAR_LEVEL
    if gap is not None and 5 <= gap <= 8 and close:
        near = f" ({xp / xp_max:.0%} of the level done)" if xp is not None and xp_max else ""
        parts.append(f"pays less after level {level + 1}{near}: turn it in first only if it is on the way")
    return "; ".join(parts) or None


def pet_teach_lines(pet, now=None):
    """What the pet can be taught, from the Beast Training list the addon saved the last time
    that window was open. Empty when the pet has no list; says so when it has points."""
    teach = pet.get("teach") or {}
    rows = teach.get("list") or []
    if isinstance(rows, dict):
        rows = [rows[k] for k in sorted(rows)]
    points = pet.get("trainingPoints")
    if not rows and teach.get("at"):
        return ["can learn now: nothing — Beast Training showed an empty list; more comes from the pet "
                "trainer or from taming a beast that knows it"]
    if not rows:
        if isinstance(points, (int, float)) and points >= 10:
            return ["can learn: not read yet — open Beast Training once in game, then /reload"]
        return []

    def label(row):
        cost = f" ({row['points']} points)" if row.get("points") else ""
        return " ".join(x for x in (row.get("name"), row.get("rank")) if x) + cost

    can = pet.get("teachNow") or []
    if isinstance(can, dict):
        can = [can[k] for k in sorted(can)]
    lines = []
    age = ""
    if now is not None and teach.get("at"):
        days = int((now - teach["at"]) // 86400)
        age = f", read {days} day(s) ago at pet level {teach.get('level')}" if days >= 1 else ""
    if can:
        total = sum(row.get("points") or 0 for row in can)
        short = (f" — {total} points for all of them, {points} left: not all fit"
                 if isinstance(points, (int, float)) and total > points else "")
        lines.append(f"!! can learn now: {', '.join(label(r) for r in can)}{short}{age}")
    else:
        lines.append("can learn now: nothing new — the pet has the top rank of everything on the hunter's "
                     f"list that fits it; more comes from the pet trainer or from taming a beast that knows it{age}")
    taught = {(r.get("name"), r.get("rank")) for r in can}
    later = [r for r in rows if r.get("status") == "unavailable" and (r.get("name"), r.get("rank")) not in taught]
    if later:
        def why(row):
            need = row.get("levelReq")
            if need and need > (pet.get("level") or 0):
                return f"{label(row)} at pet level {need}"
            if row.get("points") and isinstance(points, (int, float)) and row["points"] > points:
                return f"{label(row)} short of points"
            return f"{label(row)} not for this pet"
        lines.append("not yet: " + ", ".join(why(r) for r in later[:8]))
    if not any(r.get("points") for r in rows):
        lines.append("the client gave no point cost for these: check the snapshot's tooltip lines (pet.teach.list[].tip)")
    return lines


def profession_lines(snap, level=None):
    lines = []
    recipes = snap.get("recipes") or {}
    for skill in sorted(snap.get("skills") or [], key=lambda s: -(s.get("rank") or 0)):
        name, rank, cap = skill.get("name"), skill.get("rank") or 0, skill.get("max") or 0
        line = f"{name} {rank}/{cap}"
        if cap and rank >= cap:
            line += " — !! at the cap: train the next rank before skilling further"
        elif cap and cap - rank <= NEAR_CAP:
            line += f" — {cap - rank} from the cap: train the next rank soon"
        if str(name).lower() in SKINNING_NAMES:
            reach = skinning_max_level(rank)
            line += f" — skins mobs up to level {reach} (Classic rule)"
            if level and reach < level:
                line += f" !! below your level {level}: mobs of your level will not be skinnable"
        lines.append(line)
        if str(name).lower() in GATHERING_NAMES:
            continue
        known = recipes.get(name) or {}
        by_colour = {}
        for recipe in known.get("list") or []:
            colour = DIFFICULTY.get(str(recipe.get("color")).lower())
            if colour in SKILL_UP:
                by_colour.setdefault(colour, []).append(str(recipe.get("name")))
        if by_colour:
            parts = [f"{colour}: {', '.join(by_colour[colour])}" for colour in SKILL_UP if colour in by_colour]
            lines.append(f"    skill-up recipes as of {known.get('at')}: " + "; ".join(parts))
        elif known.get("list"):
            lines.append(f"    no orange or yellow recipe known as of {known.get('at')}: "
                         "new recipes needed to keep skilling (trainer or vendor)")
        elif rank:
            lines.append("    recipes not captured yet: open the profession window once, then /reload")
        # The addon saves the skill the list was read at. Many points later, recipes trained
        # since may be missing: the client only hands the list over with the window open.
        read_at = known.get("rank")
        if known.get("list") and isinstance(read_at, (int, float)) and rank - read_at >= STALE_RECIPE_POINTS:
            lines.append(f"    !! this list was read at skill {int(read_at)}, {int(rank - read_at)} points ago: recipes "
                         "learned since may be missing. Open the profession window once, then /reload")
        if known.get("list") and not any(r.get("reagents") for r in known["list"]):
            lines.append("    no materials saved for these recipes: open the profession window once, "
                         "then /reload, to cost them")
    return lines


# --- Ability use counted by the addon (snapshot "casts") ------------------------------------

MAX_USED = 30  # abilities listed per unit, most used first


def _cast_book(casts, unit):
    book = (casts or {}).get(unit)
    return book if isinstance(book, dict) else {}


def ability_use_lines(snap):
    """How often each ability went off, and the known ones that never did."""
    casts = snap.get("casts")
    if not isinstance(casts, dict):
        return []
    fights = casts.get("fights") or 0
    lines = [f"Since {casts.get('since')}: {fights} fights"]
    # The game reports crafting, the hearthstone and item effects as casts too: with a
    # spellbook in the snapshot, only what the spellbook lists counts as an ability.
    in_book = {spell.get("name") for tab in snap.get("spellbook") or [] for spell in tab.get("spells") or []}
    for unit, label in (("player", "Player"), ("pet", "Pet")):
        book = _cast_book(casts, unit)
        if unit == "player" and in_book:
            book = {name: entry for name, entry in book.items() if name in in_book}
        if not book:
            continue
        ranked = sorted(book.items(), key=lambda kv: (-(kv[1].get("n") or 0), kv[0]))
        parts = []
        for name, entry in ranked[:MAX_USED]:
            n = entry.get("n") or 0
            rate = f", {n / fights:.2f} per fight" if fights else ""
            parts.append(f"{name} x{n}{rate}")
        more = f" (+{len(ranked) - MAX_USED} more)" if len(ranked) > MAX_USED else ""
        lines.append(f"  {label}: " + "; ".join(parts) + more)
    used = set(_cast_book(casts, "player"))
    on_bar = {slot.get("name") for slot in ((snap.get("actionBars") or {}).get("slots") or [])
              if slot.get("type") == "spell"}
    known = []
    for tab in snap.get("spellbook") or []:
        for spell in tab.get("spells") or []:
            name = spell.get("name")
            # An entry without an id is a flyout header (a group of spells), not a spell.
            if name and spell.get("id") and not spell.get("passive") and name not in known:
                known.append(name)
    never_bar = [n for n in known if n not in used and n in on_bar]
    never_off = [n for n in known if n not in used and n not in on_bar]
    if never_bar:
        lines.append("  on a bar, never used: " + ", ".join(never_bar))
    if never_off:
        lines.append("  known, on no bar, never used: " + ", ".join(never_off))
    if not fights and not used:
        lines.append("  nothing counted yet: play a few fights, then /reload")
    return lines


# --- Abilities learned (snapshot "spellbook": one line per rank) ----------------------------

def ability_rank_lines(snap):
    """Each ability once with the highest rank learned, per spellbook tab; passives apart."""
    lines = []
    book = snap.get("spellbook") or []
    # A menu that opens other spells ("Aspect") has no spell id where the client gives ids.
    has_ids = any(spell.get("id") for tab in book for spell in tab.get("spells") or [])
    for tab in book:
        best, passives = {}, []
        for spell in tab.get("spells") or []:
            name = spell.get("name")
            if not name or (has_ids and not spell.get("id")):
                continue
            if spell.get("passive"):
                if name not in passives:
                    passives.append(name)
                continue
            match = re.search(r"\d+", str(spell.get("rank") or ""))
            best[name] = max(best.get(name, 0), int(match.group()) if match else 0)
        if best:
            shown = ", ".join(f"{name} {rank}" if rank else name for name, rank in best.items())
            lines.append(f"{tab.get('name')}: {shown}")
        if passives:
            lines.append(f"  passive: {', '.join(passives)}")
    return lines


# --- Addon load measured by "/scout addons load" (snapshot "addonLoad") ---------------------

ADDON_LOAD_SHOWN = 15
ADDON_LOAD_SORT = {"cpu": "CPU time", "frame": "time per frame", "grow": "memory allocated"}


def addon_load_lines(snap):
    """The last addon load report: costliest addons first, with what the client measured."""
    report = snap.get("addonLoad") or {}
    rows = report.get("addons")
    if isinstance(rows, dict):
        rows = [rows[k] for k in sorted(rows)]
    if not rows:
        return []
    by = report.get("by") or "grow"
    head = (f"{report.get('at', '?')}, over {report.get('seconds', '?')} s: "
            f"{report.get('loaded', len(rows))} addons, {(report.get('memory') or 0) / 1024:.1f} MB, "
            f"{report.get('fps', '?')} fps")
    if report.get("world") is not None:
        head += f", latency {report.get('home', '?')}/{report['world']} ms"
    if report.get("inCombat"):
        head += ", in combat"
    lines = [head, f"Sorted by {ADDON_LOAD_SORT.get(by, by)}:"]
    for row in rows[:ADDON_LOAD_SHOWN]:
        parts = [f"{(row.get('mem') or 0) / 1024:.1f} MB", f"{row.get('grow') or 0:.1f} KB/s"]
        if row.get("cpu") is not None:
            parts.append(f"CPU {row['cpu']:.1f} ms/s")
        if row.get("frame") is not None:
            parts.append(f"{row['frame']:.2f} ms/frame")
        if row.get("peak") is not None:
            parts.append(f"peak {row['peak']:.1f} ms")
        lines.append(f"  {row.get('name', '?')}: {', '.join(parts)}")
    if len(rows) > ADDON_LOAD_SHOWN:
        lines.append(f"  ... and {len(rows) - ADDON_LOAD_SHOWN} lighter ones")
    if by == "grow":
        lines.append("No CPU numbers: memory allocated per second only hints at the culprit. For CPU time: "
                     "/console scriptProfile 1, /reload, /scout addons load (then set it back to 0).")
    return lines


STANDINGS = {1: "Hated", 2: "Hostile", 3: "Unfriendly", 4: "Neutral", 5: "Friendly", 6: "Honored", 7: "Revered",
             8: "Exalted"}


def reputation_lines(snap):
    """Reputations by standing, highest first (snapshot "reputations")."""
    factions = [f for f in (snap.get("reputations") or []) if isinstance(f, dict)]
    by_standing = {}
    for f in factions:
        if not f.get("collapsed"):
            by_standing.setdefault(f.get("standing") or 0, []).append(f)
    lines = []
    for standing in sorted(by_standing, reverse=True):
        names = ", ".join(f"{f.get('name')} {f.get('value', 0)}/{f.get('max', 0)}"
                          for f in sorted(by_standing[standing], key=lambda f: -(f.get("value") or 0)))
        lines.append(f"  {STANDINGS.get(standing, f'standing {standing}')}: {names}")
    hidden = [str(f.get("name")) for f in factions if f.get("collapsed")]
    if hidden:
        lines.append("  not read, collapsed in the Reputation pane: " + ", ".join(hidden)
                     + " (expand them in game, then /reload)")
    return lines


ERRORS_SHOWN = 10


def lua_error_lines(snap):
    """Lua errors and blocked actions of every addon in the session (snapshot "luaErrors")."""
    book = snap.get("luaErrors") or {}
    addons = book.get("addons") or {}
    rows = sorted(((name, e) for name, e in addons.items() if isinstance(e, dict)),
                  key=lambda row: (-(row[1].get("n") or 0), row[0]))
    if not rows:
        return []
    lines = [f"Addon errors since {book.get('since', '?')}: {book.get('total', 0)} in all, most first:"]
    for name, entry in rows[:ERRORS_SHOWN]:
        lines.append(f"  {name}: {entry.get('n', 0)} errors ({entry.get('kinds', 0)} different). "
                     f"First: {entry.get('first', '?')}")
    if len(rows) > ERRORS_SHOWN:
        lines.append(f"  ... and {len(rows) - ERRORS_SHOWN} more addons")
    return lines


def build_cost_lines(snap):
    """What TrailScout's own periodic snapshot costs (snapshot "buildCost")."""
    lines = []
    own = snap.get("selfCost") or {}
    rows = own.get("top") or []
    if isinstance(rows, dict):
        rows = [rows[k] for k in sorted(rows)]
    if rows:
        seconds = own.get("seconds") or 1
        lines.append(f"TrailScout itself: {own.get('kbPerSecond', 0)} KB/s allocated over {seconds} s, by event and timer:")
        for row in rows[:8]:
            lines.append(f"  {row.get('key')}: {(row.get('kb') or 0) / seconds:.1f} KB/s "
                         f"({row.get('kb', 0)} KB in {row.get('n', 0)} calls)")
    cost = snap.get("buildCost") or {}
    if not cost.get("kb"):
        return lines
    top = cost.get("top") or []
    if isinstance(top, dict):
        top = [top[k] for k in sorted(top)]
    parts = [f"{row.get('key')} {row.get('kb', 0)} KB" for row in top if row.get("kb")]
    line = f"TrailScout's own snapshot: {cost['kb']} KB and {cost.get('ms', 0)} ms per build"
    if parts:
        line += " (" + ", ".join(parts[:5]) + ")"
    if cost.get("macro"):
        line += f"; Scout macro refresh {cost['macro']} KB"
    return lines + [line]


# --- Mobs and deaths recorded by the addon (TrailScoutHistory.mobs, .deaths) -----------------

MOB_GAP = 3  # a mob this many levels above the character misses less and gets missed more


def fmt_seen(mob):
    """What the client showed for a mob: "lvl 36-37 ELITE, 2300 HP"."""
    lo, hi = mob.get("min"), mob.get("max")
    if lo is None:
        level = "lvl ??" if mob.get("skull") else "lvl ?"
    else:
        level = f"lvl {lo}" if lo == hi else f"lvl {lo}-{hi}"
    rank = mob.get("elite")
    text = level + (f" {str(rank).upper()}" if rank else "")
    if mob.get("hp"):
        text += f", {mob['hp']} HP"
    return text


def seen_by_id(hist):
    """The mob book keyed by NPC id, for tools that work from the quest database."""
    return {m["id"]: dict(m, name=name) for name, m in ((hist or {}).get("mobs") or {}).items()
            if isinstance(m, dict) and m.get("id")}


def _fmt_attacker(a):
    level = a.get("level")
    text = a.get("name") or "?"
    if a.get("player"):
        text += " (player)"
    if level:
        text += " ??" if level < 0 else f" {level}"
    if a.get("elite"):
        text += f" {str(a['elite']).upper()}"
    if (a.get("n") or 1) > 1:
        text += f" x{a['n']}"
    return text


def death_lines(deaths, limit=5):
    """One line per death, newest last: when, where and what was attacking."""
    lines = []
    for d in deaths[-limit:]:
        where = " / ".join(x for x in (d.get("zone"), d.get("subZone")) if x) or "?"
        if d.get("x") is not None and d.get("y") is not None:
            where += f" {d['x']:.1f},{d['y']:.1f}"
        attackers = d.get("attackers") or []
        blow = (d.get("recap") or [{}])[0]
        if blow.get("source"):
            # The game's own death recap: who landed the last hit, with what, for how much.
            hit = " ".join(str(x) for x in (blow.get("spell"), blow.get("amount")) if x)
            cause = "killed by " + _fmt_attacker({"name": blow["source"], "level": d.get("killerLevel"),
                                                  "player": blow.get("player")}) + (f" ({hit})" if hit else "")
            others = [a for a in attackers if a.get("name") != blow["source"]]
            if others:
                cause += "; also on you: " + ", ".join(_fmt_attacker(a) for a in others)
        elif attackers:
            cause = ", ".join(_fmt_attacker(a) for a in attackers)
        elif d.get("killer"):
            cause = _fmt_attacker({"name": d["killer"], "level": d.get("killerLevel"),
                                   "player": d.get("killerIsPlayer")}) + " (target at death)"
        elif d.get("environment"):
            cause = f"the world, not an enemy ({str(d['environment']).lower()})"
        elif d.get("watched"):
            # Nothing targeted and nothing attacking: a fall, drowning, lava or fatigue.
            cause = "no enemy seen: most likely a fall or other damage from the world"
        else:
            cause = "cause not recorded"
        lines.append(f"  {d.get('at')} {where} — {cause}" + (" [grouped]" if d.get("grouped") else ""))
    return lines


def mob_lines(hist, level, here, limit=12):
    """Mobs seen in the zones in `here`, hardest first, flagging those well above the character."""
    mobs = [dict(m, name=name) for name, m in ((hist or {}).get("mobs") or {}).items()
            if isinstance(m, dict) and m.get("zone") in here]
    killers = {}
    for d in (hist or {}).get("deaths") or []:
        for a in d.get("attackers") or []:
            killers[a.get("name")] = killers.get(a.get("name"), 0) + 1

    def rank(m):
        return (-killers.get(m["name"], 0), 0 if m.get("skull") else 1, -(m.get("max") or 0), m["name"])

    lines = []
    for m in sorted(mobs, key=rank)[:limit]:
        notes = []
        if killers.get(m["name"]):
            n = killers[m["name"]]
            notes.append(f"was on you in {n} death{'s' if n != 1 else ''}")
        if m.get("skull") or (level and (m.get("max") or 0) - level >= MOB_GAP):
            notes.append(f"{MOB_GAP}+ levels above you")
        lines.append(f"  {m['name']} — {fmt_seen(m)}" + (" !! " + ", ".join(notes) if notes else ""))
    if len(mobs) > limit:
        lines.append(f"  … and {len(mobs) - limit} more")
    return lines


# --- The client's own cache of a quest (tools/wdb.py) against the quest database ---------------

def quest_status_line(q, quest_id, level, done, log_entry, quest_name, fits=True):
    """One line saying where the character stands with a quest: turned in, in the log, free
    to take, or what still blocks it. `done` is the snapshot's completed quest IDs, or None
    when there is no snapshot; `log_entry` is the quest's own entry in the log, if any."""
    if done is None:
        return "Status: unknown (no snapshot)"
    if quest_id in done:
        return "Status: !! already turned in by this character — it cannot be taken again"
    if log_entry is not None:
        return "Status: in the quest log, " + ("ready to turn in" if log_entry.get("complete") else "in progress")
    if q is None:
        return "Status: not in the log and not turned in (the database does not know its requirements)"
    blocks = []
    if not fits:
        blocks.append("not for this race or class")
    if (q.get("req_level") or 0) > level:
        blocks.append(f"needs level {q['req_level']}")
    missing = [p for p in q.get("prereq_all") or [] if p > 0 and p not in done]
    if missing:
        blocks.append("turn in first: " + ", ".join(f"[{p}] {quest_name(p)}" for p in missing))
    one_of = [p for p in q.get("prereq_any") or [] if p > 0]
    if one_of and not any(p in done for p in one_of):
        blocks.append("turn in one of: " + ", ".join(f"[{p}] {quest_name(p)}" for p in one_of))
    closed = [e for e in q.get("exclusive_to") or [] if e in done]
    if closed:
        blocks.append("closed by: " + ", ".join(f"[{e}] {quest_name(e)}" for e in closed))
    if blocks:
        return "Status: cannot be taken yet — " + "; ".join(blocks)
    return "Status: not taken yet, can be taken now (by the quest database's requirements)"


def _ids(values):
    return {v[0] if isinstance(v, (list, tuple)) else v for v in values or []}


def db_reward_line(db_quest, cached, item_name):
    """The quest database's reward items, for a quest the client holds no rewards for yet.
    None when the client's own list is there, or the database has none."""
    if cached and (cached.get("reward_items") or cached.get("choice_items")):
        return None
    rewards = (db_quest or {}).get("rewards") or []
    if not rewards:
        return None
    return ("Rewards (quest database, not confirmed by the client; choices and fixed rewards together): "
            + ", ".join(f"{item_name(i)} [{i}]" for i in rewards))


def client_quest_lines(cached, db_quest, item_name, npc_name):
    """What the game client itself holds for a quest: its level, what it asks for and the reward
    choices, flagging what the quest database has differently. `item_name` and `npc_name` turn
    an ID into text."""
    if not cached:
        return []
    lines = [f"Client cache: level {cached['level']} (req {cached['min_level']})"
             + (f", next quest {cached['next']}" if cached.get("next") else "")]
    needs = [f"{n}x {npc_name(i)}" for i, n in cached.get("npcs") or []]
    needs += [f"{n}x {item_name(i)} [{i}]" for i, n in cached.get("items") or []]
    if needs:
        lines.append("  asks for: " + ", ".join(needs))
    for label, key in (("always gives", "reward_items"), ("pick one of", "choice_items")):
        if cached.get(key):
            lines.append(f"  {label}: " + ", ".join(f"{item_name(i)} [{i}]" for i, _ in cached[key]))
    if cached.get("money"):
        lines.append(f"  money: {cached['money'] // 10000}g {cached['money'] // 100 % 100}s {cached['money'] % 100}c")
    if db_quest:
        differs = []
        if db_quest.get("level") != cached["level"] or db_quest.get("req_level") != cached["min_level"]:
            differs.append(f"database says level {db_quest.get('level')} (req {db_quest.get('req_level')})")
        objectives = db_quest.get("objectives") or {}
        db_items, db_npcs = _ids(objectives.get(3)), _ids(objectives.get(1))
        extra = [item_name(i) for i, _ in cached.get("items") or [] if i not in db_items]
        gone = [item_name(i) for i in sorted(db_items - {i for i, _ in cached.get("items") or []})]
        gone += [npc_name(i) for i in sorted(db_npcs - {i for i, _ in cached.get("npcs") or []})]
        if extra:
            differs.append("database does not list " + ", ".join(extra))
        if gone and (cached.get("items") or cached.get("npcs")):
            differs.append("database also lists " + ", ".join(gone))
        if differs:
            lines.append("  !! differs from the quest database (the client is right): " + "; ".join(differs))
    return lines


# --- Inventory: what a character can still use, so it is not sold (tools/inventory.py) ---------

# Ammo by kind (Classic's vendor and crafted ammo; one Forever added is simply not recognized).
ARROWS = {2512, 2515, 3030, 3464, 9399, 10579, 11285, 12654, 18042, 19316}
BULLETS = {2516, 2519, 3033, 3465, 4960, 5568, 8067, 8068, 8069, 10512, 10513, 11284, 11630, 13377, 15997, 19317}
WEAPON_AMMO = {"armas de fuego": "bullet", "guns": "bullet", "arcos": "arrow", "bows": "arrow",
               "ballestas": "arrow", "crossbows": "arrow"}

PROFESSIONS = {"peletería": "leatherworking", "leatherworking": "leatherworking", "sastrería": "tailoring",
               "tailoring": "tailoring", "cocina": "cooking", "cooking": "cooking", "alquimia": "alchemy",
               "alchemy": "alchemy", "encantamiento": "enchanting", "enchanting": "enchanting",
               "herrería": "blacksmithing", "blacksmithing": "blacksmithing", "ingeniería": "engineering",
               "engineering": "engineering", "primeros auxilios": "first aid", "first aid": "first aid",
               "pesca": "fishing", "fishing": "fishing"}
# What the name of a recipe item starts with, and the professions that kind of recipe is for.
RECIPE_PREFIX = {"patrón": ("leatherworking", "tailoring"), "pattern": ("leatherworking", "tailoring"),
                 "receta": ("cooking", "alchemy"), "recipe": ("cooking", "alchemy"),
                 "fórmula": ("enchanting",), "formula": ("enchanting",),
                 "planos": ("blacksmithing",), "plans": ("blacksmithing",),
                 "esquema": ("engineering",), "schematic": ("engineering",),
                 "manual": ("first aid",)}
# Materials a profession keeps eating as it levels (leather, hides, cured hides, thread).
MATERIALS = {
    "leatherworking": {2318, 2319, 4234, 4304, 8170, 783, 4232, 4235, 8169, 8171, 4231, 4233, 4236, 8172,
                       2320, 2321, 4291, 8343},
}


# Books that raise a secondary profession's cap from 150 to 225 (Classic ids and Classic rule:
# learned at skill 125). Kept while the profession's cap is still below 225.
SKILL_BOOKS = {16072: "cooking", 16084: "first aid", 16083: "fishing"}
SKILL_BOOK_CAP = 225
BANDAGE_TYPES = {"vendas", "bandages", "bandage"}
KEY_TYPES = {"llave", "key"}
KEY_NAME = re.compile(r"\b(llave|key)\b", re.IGNORECASE)
# What a hunter's pet eats, as the client names it, and the vendor foods of each kind (the
# same table the addon's pet food alert uses).
DIETS = {"meat": "meat", "carne": "meat", "fish": "fish", "pescado": "fish", "bread": "bread", "pan": "bread",
         "cheese": "cheese", "queso": "cheese", "fungus": "fungus", "hongo": "fungus", "hongos": "fungus",
         "fruit": "fruit", "fruta": "fruit"}
PET_FOODS = {
    "meat": {117, 2287, 3770, 3771, 4599, 8952}, "fish": {787, 4592, 4593, 4594, 21552, 8957},
    "bread": {4540, 4541, 4542, 4544, 4601, 8950}, "cheese": {2070, 414, 422, 1707, 3927, 8932},
    "fungus": {4604, 4605, 4606, 4607, 4608, 8948}, "fruit": {4536, 4537, 4538, 4539, 4602, 8953},
}


def inventory_context(characters):
    """What the account's characters can use. `characters` is [(name, snapshot, history)].

    Returns {"ammo": {kind: "who (weapon type)"}, "professions": {key: "who"}, "known": {recipe names},
    "caps": {profession: skill cap}, "reagents": {itemID: "who needs it for what"}, "diet": {food kind: pet}}."""
    ctx = {"ammo": {}, "professions": {}, "known": set(), "caps": {}, "reagents": {}, "diet": {}}
    for name, snap, hist in characters:
        equipment = snap.get("equipment") or []
        if isinstance(equipment, dict):
            equipment = list(equipment.values())
        for item in equipment:
            kind = WEAPON_AMMO.get(str(item.get("subType") or "").lower()) if isinstance(item, dict) else None
            if kind:
                ctx["ammo"].setdefault(kind, f"{name} ({item.get('subType')})")
        for skill in snap.get("skills") or []:
            key = PROFESSIONS.get(str(skill.get("name") or "").lower())
            if key:
                ctx["professions"].setdefault(key, name)
                ctx["caps"].setdefault(key, skill.get("max") or 0)
        for book in ((hist or {}).get("recipes") or {}).values():
            for recipe in (book or {}).get("list") or []:
                if recipe.get("name"):
                    ctx["known"].add(recipe["name"].casefold())
                # What a recipe that still gives skill-ups is made of is worth more cooked,
                # sewn or wrapped than sold.
                color = DIFFICULTY.get(str(recipe.get("color")))
                if color in SKILL_UP:
                    for reagent in recipe.get("reagents") or []:
                        if reagent.get("id"):
                            ctx["reagents"].setdefault(reagent["id"], f"{name} needs it for {recipe.get('name')} "
                                                                       f"({color}: it gives skill-ups)")
        pet = snap.get("pet") or {}
        for food in pet.get("foodTypes") or []:
            kind = DIETS.get(str(food).casefold())
            if kind:
                ctx["diet"].setdefault(kind, pet.get("name") or f"{name}'s pet")
    return ctx


def inventory_rule(row, ctx):
    """("KEEP", why) for an item some character can still use, (None, note) for ammo no weapon
    on the account shoots (the note goes on its sell line), else (None, None)."""
    iid, name = row.get("id"), str(row.get("name") or "")
    kind = "arrow" if iid in ARROWS else "bullet" if iid in BULLETS else None
    if kind:
        if kind in ctx["ammo"]:
            return "KEEP", f"ammo for {ctx['ammo'][kind]}"
        if ctx["ammo"]:
            other = next(iter(ctx["ammo"].values()))
            return None, f"no weapon of yours shoots it: {other} uses {'bullets' if kind == 'arrow' else 'arrows'}"
        return None, None
    for profession, items in MATERIALS.items():
        if iid in items and profession in ctx["professions"]:
            return "KEEP", f"{profession} material for {ctx['professions'][profession]}"
    prefix, _, title = name.partition(":")
    candidates = RECIPE_PREFIX.get(prefix.strip().casefold()) if title else None
    if candidates and title.strip().casefold() not in ctx["known"]:
        have = [p for p in candidates if p in ctx["professions"]]
        if have:
            who = ctx["professions"][have[0]]
            sure = "" if len(candidates) == 1 else f" if it is a {have[0]} recipe"
            return "KEEP", f"recipe {who} does not know{sure}: learn it, or sell it if its skill is far off"
    book = SKILL_BOOKS.get(iid)
    if book in ctx["professions"] and ctx.get("caps", {}).get(book, 0) < SKILL_BOOK_CAP:
        return "KEEP", (f"raises {ctx['professions'][book]}'s {book} cap to {SKILL_BOOK_CAP}: "
                        f"learn it at skill 125 (Classic rule)")
    if iid in ctx.get("reagents", {}):
        return "KEEP", ctx["reagents"][iid]
    # A key is bound and no vendor wants it, which is exactly what junk looks like.
    if str(row.get("type") or "").casefold() in KEY_TYPES or (row.get("bound") and KEY_NAME.search(name)):
        return "KEEP", "key: it opens a door or a chest"
    if str(row.get("subType") or "").casefold() in BANDAGE_TYPES:
        if row.get("unusable"):
            return None, f"you cannot use it yet: {row['unusable']}"
        return "KEEP", "bandage you can use"
    for kind, pet in ctx.get("diet", {}).items():
        if iid in PET_FOODS[kind]:
            return "KEEP", f"food {pet} eats"
    return None, None
