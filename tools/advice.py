"""Class and profession pointers built from the snapshot: where talent and perk points can go
(with the game's own descriptions) and what each profession needs next.

Pure functions that return lines of text, used by analyze.py. Everything comes from what the
client reported; rules taken from Classic are labelled as such.
"""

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
    return lines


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

def _ids(values):
    return {v[0] if isinstance(v, (list, tuple)) else v for v in values or []}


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
               "engineering": "engineering", "primeros auxilios": "first aid", "first aid": "first aid"}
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


def inventory_context(characters):
    """What the account's characters can use. `characters` is [(name, snapshot, history)].

    Returns {"ammo": {kind: "who (weapon type)"}, "professions": {key: "who"}, "known": {recipe names}}."""
    ctx = {"ammo": {}, "professions": {}, "known": set()}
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
        for book in ((hist or {}).get("recipes") or {}).values():
            for recipe in (book or {}).get("list") or []:
                if recipe.get("name"):
                    ctx["known"].add(recipe["name"].casefold())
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
    return None, None
