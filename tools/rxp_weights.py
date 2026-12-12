"""Stat weights from the player's own RestedXP install (RXPGuides/DB/forever/StatWeights.lua).

RestedXP publishes leveling stat weights for World of Warcraft: Forever, one set per class,
spec and ten-level bracket. They are read from the copy the player installed, never copied
into this repository (RXPGuides is CC BY-NC-SA). The sets are turned into the keys
"/scout weights" takes, so a player can paste one line in game.

Usage: rxp_weights.py [--char NAME]   prints the sets for that character's class and level
"""
import re
import sys

import common
import config

RXP_FILE = config.ADDONS_DIR / "RXPGuides" / "DB" / "forever" / "StatWeights.lua"

# RestedXP key -> the key "/scout weights" takes. Hit and crit are per 1%, as in the addon.
KEYS = {
    "ITEM_MOD_AGILITY_SHORT": "agi", "ITEM_MOD_STRENGTH_SHORT": "str",
    "ITEM_MOD_INTELLECT_SHORT": "int", "ITEM_MOD_STAMINA_SHORT": "sta",
    "ITEM_MOD_SPIRIT_SHORT": "spi", "ITEM_MOD_ATTACK_POWER_SHORT": "ap",
    "ITEM_MOD_RANGED_ATTACK_POWER_SHORT": "rap", "ITEM_MOD_SPELL_POWER_SHORT": "sp",
    "ITEM_MOD_SPELL_HEALING_DONE_SHORT": "heal", "ITEM_MOD_MANA_REGENERATION_SHORT": "mp5",
    "ITEM_MOD_HIT_RATING_SHORT": "hit", "ITEM_MOD_CRIT_RATING_SHORT": "crit",
    "ITEM_MOD_DAMAGE_PER_SECOND_SHORT": "dps",
    "ITEM_MOD_DAMAGE_PER_SECOND_SHORT_RANGED": "rdps", "RESISTANCE0_NAME": "armor",
}
# Shown first in the line, most telling stats first.
ORDER = ["rdps", "dps", "agi", "str", "int", "spi", "sta", "ap", "rap", "sp", "heal", "mp5",
         "crit", "hit", "armor"]

_BLOCK = re.compile(r"\[['\"]([^'\"]+)['\"]\]\s*=\s*\{(.*?)\n\s*\},", re.S)
_FIELD = re.compile(r"\[['\"]([^'\"]+)['\"]\]\s*=\s*(\"[^\"]*\"|-?[\d.]+)")


def load(path=None):
    """Every set in the file: [{title, cls, spec, min, max, weights}], or [] without the file."""
    path = path or RXP_FILE
    try:
        text = path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return []
    sets = []
    for _name, body in _BLOCK.findall(text):
        fields = {key: value for key, value in _FIELD.findall(body)}
        try:
            low, high = int(float(fields["MIN_LEVEL"])), int(float(fields["MAX_LEVEL"]))
        except (KeyError, ValueError):
            continue
        weights = {}
        for key, short in KEYS.items():
            try:
                value = float(fields.get(key, 0))
            except ValueError:
                continue
            if value > 0:
                weights[short] = round(value, 2)
        # RestedXP gives a hunter's melee weapon the weight of the ranged one. In melee slots a
        # hunter wants the stats, not the damage: the line sets it to zero, so a plain dagger
        # with more damage is never rated above one with agility.
        if fields.get("Class", "").strip('"').upper() == "HUNTER":
            weights["dps"] = 0
        sets.append({"title": fields.get("Title", "").strip('"'),
                     "cls": fields.get("Class", "").strip('"').upper().replace(" ", ""),
                     "spec": fields.get("Spec", "").strip('"'),
                     "min": low, "max": high, "weights": weights})
    return sets


def sets_for(cls, level, path=None):
    """The sets of one class whose bracket holds the level, one per spec."""
    return [s for s in load(path)
            if s["cls"] == str(cls or "").upper() and s["min"] <= (level or 0) <= s["max"]]


def slash_line(weights):
    """The line to type in game for a set of weights."""
    keys = [k for k in ORDER if k in weights] + sorted(k for k in weights if k not in ORDER)
    return "/scout weights " + " ".join(f"{k}={weights[k]:g}" for k in keys)


def differs(current, wanted, tolerance=0.1):
    """True when a weight in use is more than `tolerance` (a share) off the published one."""
    for key, value in wanted.items():
        have = (current or {}).get(key) or 0
        if abs(have - value) > tolerance * max(value, 0.01):
            return True
    return False


def lines_for(snap, path=None):
    """What analyze.py prints: the published sets for this character and whether it uses one."""
    found = sets_for(snap.get("class"), snap.get("level"), path)
    if not found:
        return []
    current = (snap.get("weights") or {}).get("values") or {}
    lines = [f"RestedXP for Forever, from your installed RXPGuides ({found[0]['title']}):"]
    for s in found:
        state = "differs from the weights in use" if differs(current, s["weights"]) else "in use"
        lines.append(f"  {s['spec']} ({state}): {slash_line(s['weights'])}")
    if str(snap.get("class") or "").upper() == "HUNTER":
        lines.append("  melee weapon damage (dps) is set to 0: RestedXP weighs it like the ranged "
                     "weapon, and a hunter's melee weapon is there for its stats")
    high = found[0]["max"]
    if (snap.get("level") or 0) >= high:
        lines.append(f"  the next bracket starts at level {high + 1}: run this again then")
    return lines


if __name__ == "__main__":
    common.take_char_arg()
    snapshot, _ = common.load_snapshot()
    output = lines_for(snapshot)
    print("\n".join(output) if output else f"No RestedXP weights found at {RXP_FILE}")
    sys.exit(0)
