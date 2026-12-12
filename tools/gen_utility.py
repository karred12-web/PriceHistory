import re, sys, collections
data_lua, raw, out = sys.argv[1], sys.argv[2], sys.argv[3]
src = open(data_lua, encoding='utf-8').read()
names_block = src[src.index('names={'):]
names = {}
for iid, nm in re.findall(r'\[(\d+)\]="((?:[^"\\]|\\.)*)"', names_block):
    names.setdefault(nm.lower(), int(iid))
main, alt = collections.defaultdict(list), collections.defaultdict(list)
missing = collections.Counter()
specs = []
for line in open(raw, encoding='utf-8'):
    m = re.match(r'^(.*?) (MAIN|ALTS): (.*)$', line.strip())
    if not m: continue
    spec, kind, items = m.groups()
    if spec not in specs: specs.append(spec)
    for it in items.split(';'):
        it = re.sub(r'\((C|B)\)', '', it).strip()
        if not it: continue
        iid = names.get(it.lower())
        if iid is None: missing[it] += 1; continue
        tgt = main if kind == 'MAIN' else alt
        if spec not in tgt[iid]: tgt[iid].append(spec)
ids = sorted(set(main) | set(alt), key=lambda i: (-len(main.get(i, [])), -len(alt.get(i, []))))
print(f"specs {len(specs)}; tradeable pre-BiS items found in scans: {len(ids)}; names not in scans: {len(missing)}")
for i in ids[:25]:
    print(f"  {names_inv if False else ''}{i} main={len(main.get(i,[]))} alt={len(alt.get(i,[]))}", [k for k,v in names.items() if v==i][0])

# Consumables and raid materials with the specs or roles that use them.
CONS = {
 # name: (note, trend, factor, why)
 "Flask of the Titans": ("Flask for tanks and melee", "Rising", 1.05, "raid flask, bought weekly now raids are live"),
 "Flask of Supreme Power": ("Flask for casters", "Rising", 1.05, "raid flask, bought weekly now raids are live"),
 "Flask of Distilled Wisdom": ("Flask for healers", "Rising", 1.05, "raid flask, bought weekly now raids are live"),
 "Elixir of the Mongoose": ("Elixir for melee and hunters", "Rising", 1.04, "raid elixir, used up every raid night"),
 "Elixir of Giants": ("Elixir for melee", "Rising", 1.03, "raid elixir, used up every raid night"),
 "Elixir of Greater Agility": ("Elixir for agility classes", "Rising", 1.03, "raid elixir"),
 "Greater Arcane Elixir": ("Elixir for casters", "Rising", 1.04, "raid elixir, used up every raid night"),
 "Elixir of Shadow Power": ("Elixir for shadow casters", "Rising", 1.03, "raid elixir"),
 "Elixir of Greater Firepower": ("Elixir for fire casters", "Rising", 1.03, "raid elixir"),
 "Elixir of the Sages": ("Elixir for healers", "Rising", 1.03, "raid elixir"),
 "Major Mana Potion": ("Mana potion for casters and healers", "Rising", 1.04, "raid potion"),
 "Major Healing Potion": ("Healing potion for everyone", "Rising", 1.03, "raid potion"),
 "Greater Fire Protection Potion": ("Fire resistance potion", "Rising", 1.06, "fire protection for Onyxia's Lair"),
 "Free Action Potion": ("Anti-stun potion", "Steady", 1.0, "situational raid potion"),
 "Limited Invulnerability Potion": ("Raid potion", "Steady", 1.0, "situational raid potion"),
 "Dense Sharpening Stone": ("Weapon stone for melee", "Rising", 1.03, "weapon buff used every raid"),
 "Dense Weightstone": ("Weapon stone for melee", "Rising", 1.03, "weapon buff used every raid"),
 "Brilliant Wizard Oil": ("Weapon oil for casters", "Rising", 1.04, "weapon buff used every raid"),
 "Brilliant Mana Oil": ("Weapon oil for healers", "Rising", 1.04, "weapon buff used every raid"),
 "Smoked Desert Dumplings": ("Food for melee", "Rising", 1.03, "raid food"),
 "Grilled Squid": ("Food for agility classes", "Rising", 1.03, "raid food"),
 "Runn Tum Tuber Surprise": ("Food for casters", "Rising", 1.03, "raid food"),
 "Black Lotus": ("Material for every raid flask", "Rising", 1.06, "flask demand rises with raiding"),
 "Dreamfoil": ("Herb for elixirs, mana and fire protection potions", "Rising", 1.04, "consumable crafting demand rises with raiding"),
 "Mountain Silversage": ("Herb for Mongoose and arcane elixirs", "Rising", 1.04, "consumable crafting demand rises with raiding"),
 "Plaguebloom": ("Herb for Elixir of the Mongoose", "Rising", 1.04, "consumable crafting demand rises with raiding"),
 "Golden Sansam": ("Herb for Greater Arcane Elixir", "Rising", 1.03, "consumable crafting demand rises with raiding"),
 "Icecap": ("Herb for mana potions and flasks", "Rising", 1.03, "consumable crafting demand rises with raiding"),
 "Gromsblood": ("Herb for Flask of the Titans", "Rising", 1.03, "consumable crafting demand rises with raiding"),
 "Stonescale Eel": ("Fish for Stonescale Oil (flasks)", "Rising", 1.03, "consumable crafting demand rises with raiding"),
 "Elemental Fire": ("Material for fire protection potions", "Rising", 1.04, "fire protection for Onyxia's Lair"),
 "Large Brilliant Shard": ("Enchanting material for raid enchants", "Rising", 1.03, "new raid gear gets enchanted"),
 "Greater Eternal Essence": ("Enchanting material for raid enchants", "Rising", 1.03, "new raid gear gets enchanted"),
 "Illusion Dust": ("Enchanting material for raid enchants", "Rising", 1.02, "new raid gear gets enchanted"),
 "Arcanite Bar": ("Blacksmithing and engineering material", "Steady", 1.0, "steady crafting demand"),
 "Righteous Orb": ("Material for crafted pre-raid gear", "Softening", 0.97, "crafted pre-raid gear demand fades as raid gear drops"),
 "Onyxia Scale Cloak": ("Needed against Onyxia's deep breath", "Rising", 1.05, "required for Onyxia's Lair"),
}
EXTRA_IDS = {  # Forever consumables seen with wowhead IDs on the BiS pages
 250350: ("Elixir for melee", "Rising", 1.04, "raid elixir, used up every raid night"),          # Elixir of Ferocity
 250333: ("Elixir for healers", "Rising", 1.04, "raid elixir, used up every raid night"),        # Greater Cleric's Elixir
 250341: ("Elixir for casters and healers", "Rising", 1.04, "raid elixir, used up every raid night"),  # Greater Mageblood Elixir
 250069: ("Food for melee", "Rising", 1.03, "raid food"),                                        # Flank au Poivre
 250066: ("Raid food", "Rising", 1.03, "raid food"),                                             # Soaring Pamplona
}
tags = {}
for nm, t in CONS.items():
    iid = names.get(nm.lower())
    if iid: tags[iid] = t
    else: print("  consumable not in scans:", nm)
for iid, t in EXTRA_IDS.items(): tags.setdefault(iid, t)
print("tagged consumables/materials:", len(tags))

def lua_str(s): return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'
allnames = collections.OrderedDict()
for line in open(raw, encoding='utf-8'):
    m = re.match(r'^(.*?) (MAIN|ALTS): (.*)$', line.strip())
    if not m: continue
    spec, kind, items = m.groups()
    for it in items.split(';'):
        it = re.sub(r'\((C|B)\)', '', it).strip()
        if not it: continue
        e = allnames.setdefault(it.lower(), {'main': [], 'alt': []})
        k = 'main' if kind == 'MAIN' else 'alt'
        if spec not in e[k]: e[k].append(spec)
KNOWN_IDS = {279260: "forest defender's axe", 279261: "greenhammer", 250619: "legionite glaive",
             22384: "persuader", 22383: "sageblade", 22315: "hammer of revitalization", 19166: "black amnesty",
             13360: "gift of the elven magi", 18372: "blade of the new moon", 18048: "mastersmith's hammer", 19167: "blackfury"}
CONS_IDS = {250350: "Elixir of Ferocity", 250333: "Greater Cleric's Elixir", 250341: "Greater Mageblood Elixir",
            250069: "Flank au Poivre", 250066: "Soaring Pamplona"}
with open(out, 'w', encoding='utf-8', newline='\n') as f:
    f.write("-- Generated: who uses what in WoW Forever.\n")
    f.write("-- Pre-raid BiS lists for all 27 specs from timesaver.gg (checked 12 Dec 2026). Keyed by lowercase\n")
    f.write("-- item name and matched in game, so new Forever items work without knowing their IDs.\n")
    f.write("-- Items that can't be traded (dungeon drops, quest and reputation rewards) simply never show up on the AH.\n")
    f.write("local ADDON, ns = ...\n\n")
    f.write("-- [name] = { main = specs using it as their BiS pick, alt = specs listing it as an alternative }\n")
    f.write("ns.PrebisByName = {\n")
    for nm, e in sorted(allnames.items(), key=lambda kv: (-len(kv[1]['main']), -len(kv[1]['alt']), kv[0])):
        mm = ", ".join(lua_str(x) for x in e['main']); aa = ", ".join(lua_str(x) for x in e['alt'])
        f.write(f"  [{lua_str(nm)}] = {{ main = {{ {mm} }}, alt = {{ {aa} }} }},\n")
    f.write("}\n\n-- Item IDs confirmed on wowhead, used when the item's name isn't cached yet.\n")
    f.write("ns.PrebisIDs = {\n")
    for i, nm in sorted(KNOWN_IDS.items()): f.write(f"  [{i}] = {lua_str(nm)},\n")
    f.write("}\n\n-- Raid consumables and materials: [lowercase name] = { note, trend, price factor, why }\n")
    f.write("ns.TagsByName = {\n")
    for nm, (note, trend, fac, why) in sorted(CONS.items()):
        f.write(f"  [{lua_str(nm.lower())}] = {{ note = {lua_str(note)}, trend = {lua_str(trend)}, factor = {fac}, why = {lua_str(why)} }},\n")
    for i, nm in CONS_IDS.items():
        note, trend, fac, why = EXTRA_IDS[i]
        f.write(f"  [{lua_str(nm.lower())}] = {{ note = {lua_str(note)}, trend = {lua_str(trend)}, factor = {fac}, why = {lua_str(why)} }},\n")
    f.write("}\n\nns.TagIDs = {\n")
    for i, nm in sorted(CONS_IDS.items()): f.write(f"  [{i}] = {lua_str(nm.lower())},\n")
    f.write("}\n")
print("wrote", out, "with", len(allnames), "pre-BiS names")
