-- Raid consumable kits: what each spec brings to a WoW Forever raid, and what it costs.
--
-- Kits follow Wowhead's Forever consumables guide (Serenal, patch 1.60.1) and the in-game
-- tooltips (checked 13 Dec 2026). Forever rules that shape them:
--   * flasks last 2 hours and survive death; one flask at a time
--   * elixirs stack when they give different stats; most Forever elixirs last 30 minutes
--   * Well Fed food lasts 15 minutes; one food, plus Dragonbreath Chili and one alcohol
--   * potions share a 2-minute cooldown, runes and Thistle Tea another one
--   * natural flasks only give their bonus in Mount Hyjal, Hyjal Summit and Barrow Deeps
-- Quantities come from the raid's usual length and boss count, so they're a shopping guide,
-- not a promise: wipes and deaths cost more elixirs and food.

local ADDON, ns = ...
local R = {}
ns.Raid = R

R.RAIDS = {
  { id = "barrow", name = "Barrow Deeps", minutes = 120, bosses = 8, size = 10, natural = true },
  { id = "hyjal", name = "Hyjal Summit", minutes = 180, bosses = 13, size = 20, natural = true },
  { id = "ony", name = "Onyxia's Lair", minutes = 45, bosses = 1, size = 40, natural = false },
}

R.CLASSES = {
  { "WARRIOR", "Warrior" }, { "PALADIN", "Paladin" }, { "HUNTER", "Hunter" }, { "ROGUE", "Rogue" },
  { "PRIEST", "Priest" }, { "SHAMAN", "Shaman" }, { "MAGE", "Mage" }, { "WARLOCK", "Warlock" }, { "DRUID", "Druid" },
}

-- role: tank, str (strength melee), agi (agility melee), hunter, caster, healer.
-- hands: weapons that take a stone or oil.
R.SPECS = {
  { id = "arms", class = "WARRIOR", name = "Arms", role = "str" },
  { id = "fury", class = "WARRIOR", name = "Fury", role = "str", hands = 2 },
  { id = "protwarr", class = "WARRIOR", name = "Protection", role = "tank" },
  { id = "holypal", class = "PALADIN", name = "Holy", role = "healer" },
  { id = "protpal", class = "PALADIN", name = "Protection", role = "tank" },
  { id = "ret", class = "PALADIN", name = "Retribution", role = "str" },
  { id = "bm", class = "HUNTER", name = "Beast Mastery", role = "hunter" },
  { id = "mm", class = "HUNTER", name = "Marksmanship", role = "hunter" },
  { id = "sv", class = "HUNTER", name = "Survival", role = "hunter" },
  { id = "assa", class = "ROGUE", name = "Assassination", role = "agi", hands = 2 },
  { id = "combat", class = "ROGUE", name = "Combat", role = "agi", hands = 2 },
  { id = "sub", class = "ROGUE", name = "Subtlety", role = "agi", hands = 2 },
  { id = "disc", class = "PRIEST", name = "Discipline", role = "healer" },
  { id = "holypri", class = "PRIEST", name = "Holy", role = "healer" },
  { id = "shadow", class = "PRIEST", name = "Shadow", role = "caster" },
  { id = "ele", class = "SHAMAN", name = "Elemental", role = "caster" },
  { id = "enh", class = "SHAMAN", name = "Enhancement", role = "str" },
  { id = "rsham", class = "SHAMAN", name = "Restoration", role = "healer" },
  { id = "arcane", class = "MAGE", name = "Arcane", role = "caster" },
  { id = "fire", class = "MAGE", name = "Fire", role = "caster" },
  { id = "frost", class = "MAGE", name = "Frost", role = "caster" },
  { id = "affli", class = "WARLOCK", name = "Affliction", role = "caster" },
  { id = "demo", class = "WARLOCK", name = "Demonology", role = "caster" },
  { id = "destro", class = "WARLOCK", name = "Destruction", role = "caster" },
  { id = "balance", class = "DRUID", name = "Balance", role = "caster" },
  { id = "cat", class = "DRUID", name = "Feral (cat)", role = "agi" },
  { id = "bear", class = "DRUID", name = "Feral (bear)", role = "tank" },
  { id = "rdruid", class = "DRUID", name = "Restoration", role = "healer" },
}
R.specById = {}
for _, s in ipairs(R.SPECS) do R.specById[s.id] = s end
R.ROLE_LABEL = { tank = "Tank", str = "Strength melee", agi = "Agility melee", hunter = "Hunter", caster = "Caster", healer = "Healer" }

-- Item IDs (Forever names; several old IDs were renamed, e.g. 9206 is Elixir of Greater Strength).
local TITANS, WISDOM, SUPREME = 13510, 13511, 13512
local N_ACCURACY, N_PRECISION = 274273, 274275
local MONGOOSE, GRIZZLY, PHALANX, CLERIC, G_MAGEBLOOD, OWL, SAGES_CRIT = 13452, 250351, 250329, 250333, 250341, 250337, 250338
local G_ARCANE, SHADOWP, FIREP, FROSTP, NATUREP = 13454, 9264, 6373, 17708, 250343
local G_DEFENSE, GIFT_ARTHAS = 13445, 9088
local STR_FOOD = { 250071, 20452, 250070 }   -- Steaming Stag Steak, Smoked Desert Dumplings, Bear Bruscitti: +20 Str
local AGI_FOOD = { 250072, 250069 }          -- Swiftstrike Steak, Flank au Poivre: +20 Agi
local STA_FOOD = { 250068, 250081 }          -- Savory Turtle Stew, Clam Linguine: +20 Sta
local SP_FOOD = { 13933, 13935 }             -- Lobster Stew, Baked Salmon: +28 spell damage
local SAGES_TEA, CHILI, RUMSEY = 249870, 12217, 21151
local FIREWATER = { 12820, 246948 }          -- Winterfall Firewater, Distilled Firewater: +35 AP
local D_STONE, E_STONE, SHADOW_OIL = 12404, 18262, 3824
-- Oils, best first: Brilliant oils rarely reach the auction house, so the next one with a price stands in.
local WIZ_OIL = { 20749, 20750, 20746 }       -- Brilliant Wizard Oil, Wizard Oil, Lesser Wizard Oil
local MANA_OIL = { 20748, 20747 }             -- Brilliant Mana Oil, Lesser Mana Oil
local M_HEAL, M_MANA, RAGE, FRENZY, SPELLBLAST, STONESHIELD = 13446, 13444, 13442, 250943, 250937, 13455
local DARK_RUNE, THISTLE = 20520, 7676
local GFIRE, GNATURE = 13457, 13458

-- Entry fields:
--   id       item ID, or a list of equivalent items (the cheapest one with a price is used)
--   best     the list is best first: use the first one with a price instead of the cheapest
--   cat      Flask, Elixir, Food, Drink, Weapon, Potion, Rune, Protection
--   dur      minutes one lasts: bring enough to cover the raid
--   per      used per boss (potions, runes)
--   n        a fixed count per raid
--   full     only in the full kit; ess = only in the essentials (the full kit has something better)
--   natural  true: only in raids where natural flasks work; false: only where they don't
--   raids    only in these raids; specs / skip: only for, or not for, these spec IDs
--   hands    true: one per weapon the spec uses
--   note     why it's there
local KITS = {
  tank = {
    { id = TITANS, cat = "Flask", dur = 120, note = "Maximum health" },
    { id = PHALANX, cat = "Elixir", dur = 30, note = "Health and armor" },
    { id = G_ARCANE, cat = "Elixir", dur = 60, specs = { protpal = true }, note = "Spell damage for threat" },
    { id = GRIZZLY, cat = "Elixir", dur = 30, full = true, skip = { protpal = true }, note = "Strength and 2% crit for threat" },
    { id = MONGOOSE, cat = "Elixir", dur = 30, full = true, specs = { bear = true }, note = "Agility for armor and dodge" },
    { id = GIFT_ARTHAS, cat = "Elixir", dur = 30, full = true, note = "Attackers take more damage" },
    { id = STA_FOOD, cat = "Food", dur = 15, note = "+20 Stamina" },
    { id = CHILI, cat = "Food", dur = 10, full = true, note = "Fire procs for threat; stacks with Well Fed" },
    { id = RUMSEY, cat = "Drink", dur = 15, full = true, note = "+15 Stamina; stacks with food" },
    { id = D_STONE, cat = "Weapon", dur = 30, skip = { protpal = true }, note = "Weapon damage (scales feral attacks too)" },
    { id = SHADOW_OIL, cat = "Weapon", dur = 30, specs = { protpal = true }, note = "Shadow Bolt procs that scale with spell power" },
    { id = M_HEAL, cat = "Potion", per = 1, note = "Emergency heal" },
    { id = STONESHIELD, cat = "Potion", per = 0.5, full = true, note = "+2000 armor for big hits" },
    { id = RAGE, cat = "Potion", per = 0.5, full = true, skip = { protpal = true }, note = "Rage on the pull" },
  },
  str = {
    { id = N_PRECISION, cat = "Flask", dur = 120, natural = true, skip = { ret = true }, note = "+30 Stamina; 2% fewer dodges and parries here" },
    { id = TITANS, cat = "Flask", dur = 120, natural = false, skip = { ret = true }, note = "Maximum health (natural flasks don't work here)" },
    { id = SUPREME, cat = "Flask", dur = 120, specs = { ret = true }, note = "Spell damage; best Retribution flask" },
    { id = GRIZZLY, cat = "Elixir", dur = 30, note = "Strength and 2% crit" },
    { id = MONGOOSE, cat = "Elixir", dur = 30, full = true, note = "Agility; its crit doesn't add to Grizzly's" },
    { id = G_ARCANE, cat = "Elixir", dur = 60, full = true, specs = { ret = true, enh = true }, note = "Spell damage for procs and spells" },
    { id = STR_FOOD, cat = "Food", dur = 15, note = "+20 Strength" },
    { id = CHILI, cat = "Food", dur = 10, full = true, specs = { ret = true, enh = true }, note = "Fire procs that scale with spell power" },
    { id = FIREWATER, cat = "Drink", dur = 20, full = true, note = "+35 melee attack power" },
    { id = D_STONE, cat = "Weapon", dur = 30, ess = true, skip = { ret = true, enh = true }, hands = true, note = "Weapon damage" },
    { id = E_STONE, cat = "Weapon", dur = 30, full = true, skip = { ret = true, enh = true }, hands = true, note = "2% crit" },
    { id = SHADOW_OIL, cat = "Weapon", dur = 30, specs = { ret = true, enh = true }, note = "Shadow Bolt procs that scale with spell power" },
    { id = RAGE, cat = "Potion", per = 1, specs = { arms = true, fury = true }, note = "Rage and Strength burst" },
    { id = FRENZY, cat = "Potion", per = 1, skip = { arms = true, fury = true }, note = "+80 attack power for 30 sec" },
    { id = M_MANA, cat = "Potion", per = 0.5, full = true, specs = { ret = true, enh = true }, note = "Mana" },
    { id = M_HEAL, cat = "Potion", per = 0.25, full = true, note = "Emergency heal" },
  },
  agi = {
    { id = N_PRECISION, cat = "Flask", dur = 120, natural = true, note = "+30 Stamina; 2% fewer dodges and parries here" },
    { id = TITANS, cat = "Flask", dur = 120, natural = false, note = "Maximum health (natural flasks don't work here)" },
    { id = MONGOOSE, cat = "Elixir", dur = 30, note = "Agility and 2% crit" },
    { id = GRIZZLY, cat = "Elixir", dur = 30, full = true, note = "Strength; its crit doesn't add to Mongoose's" },
    { id = AGI_FOOD, cat = "Food", dur = 15, note = "+20 Agility" },
    { id = FIREWATER, cat = "Drink", dur = 20, full = true, note = "+35 melee attack power" },
    { id = D_STONE, cat = "Weapon", dur = 30, ess = true, hands = true, note = "Weapon damage; stacks with poisons" },
    { id = E_STONE, cat = "Weapon", dur = 30, full = true, hands = true, note = "2% crit; stacks with poisons" },
    { id = FRENZY, cat = "Potion", per = 1, note = "+80 attack power for 30 sec" },
    { id = THISTLE, cat = "Rune", per = 1, full = true, skip = { cat = true }, note = "100 energy; own cooldown" },
    { id = M_HEAL, cat = "Potion", per = 0.25, full = true, note = "Emergency heal" },
  },
  hunter = {
    { id = N_ACCURACY, cat = "Flask", dur = 120, natural = true, note = "+30 Stamina; 2% hit here" },
    { id = TITANS, cat = "Flask", dur = 120, natural = false, note = "Maximum health (natural flasks don't work here)" },
    { id = MONGOOSE, cat = "Elixir", dur = 30, note = "Agility and 2% crit" },
    { id = AGI_FOOD, cat = "Food", dur = 15, note = "+20 Agility" },
    { id = FRENZY, cat = "Potion", per = 1, full = true, note = "+80 attack power for 30 sec" },
    { id = M_MANA, cat = "Potion", per = 0.5, note = "Mana" },
    { id = M_HEAL, cat = "Potion", per = 0.25, full = true, note = "Emergency heal" },
  },
  caster = {
    { id = SUPREME, cat = "Flask", dur = 120, note = "+150 spell damage; still the best caster flask" },
    { id = G_ARCANE, cat = "Elixir", dur = 60, note = "+35 spell damage" },
    { id = SHADOWP, cat = "Elixir", dur = 30, specs = { shadow = true, affli = true, demo = true, destro = true }, note = "Shadow damage; stacks with Greater Arcane" },
    { id = NATUREP, cat = "Elixir", dur = 30, specs = { ele = true, balance = true }, note = "Nature damage; stacks with Greater Arcane" },
    { id = FIREP, cat = "Elixir", dur = 30, full = true, specs = { fire = true }, note = "Fire damage; stacks with Greater Arcane" },
    { id = FROSTP, cat = "Elixir", dur = 30, full = true, specs = { frost = true }, note = "Frost damage; stacks with Greater Arcane" },
    { id = OWL, cat = "Elixir", dur = 30, full = true, note = "2% crit (its Intellect doesn't stack with Arcane Intellect)" },
    { id = G_MAGEBLOOD, cat = "Elixir", dur = 30, full = true, note = "Mana regeneration" },
    { id = SP_FOOD, cat = "Food", dur = 15, note = "+28 spell damage" },
    { id = WIZ_OIL, best = true, cat = "Weapon", dur = 30, note = "Spell damage (Brilliant: and 1% spell crit)" },
    { id = M_MANA, cat = "Potion", per = 1, ess = true, note = "Mana" },
    { id = SPELLBLAST, cat = "Potion", per = 1, full = true, note = "+47 spell damage for 30 sec" },
    { id = M_MANA, cat = "Potion", per = 0.5, full = true, note = "Mana, between damage potions" },
    { id = DARK_RUNE, cat = "Rune", per = 1, full = true, note = "Mana; own cooldown" },
  },
  healer = {
    { id = WISDOM, cat = "Flask", dur = 120, note = "+2000 maximum mana; still the healer flask" },
    { id = CLERIC, cat = "Elixir", dur = 30, note = "+40 healing; the only healing elixir" },
    { id = G_MAGEBLOOD, cat = "Elixir", dur = 30, note = "Mana regeneration" },
    { id = SAGES_CRIT, cat = "Elixir", dur = 30, full = true, specs = { disc = true, holypri = true, rdruid = true }, note = "Spirit and 2% crit" },
    { id = OWL, cat = "Elixir", dur = 30, full = true, specs = { holypal = true, rsham = true }, note = "2% crit (its Intellect doesn't stack with Arcane Intellect)" },
    { id = SAGES_TEA, cat = "Food", dur = 15, note = "+44 healing" },
    { id = MANA_OIL, best = true, cat = "Weapon", dur = 30, note = "Mana regeneration and healing" },
    { id = M_MANA, cat = "Potion", per = 1, note = "Mana" },
    { id = DARK_RUNE, cat = "Rune", per = 1, full = true, note = "Mana; own cooldown" },
  },
}

-- Raid-specific protection, added to every role's kit.
local RAID_EXTRA = {
  { id = GFIRE, cat = "Protection", n = 2, raids = { ony = true }, roles = { tank = true }, note = "Absorbs fire: breath and fireballs" },
  { id = GFIRE, cat = "Protection", n = 1, raids = { ony = true }, full = true, notRoles = { tank = true }, note = "Absorbs fire: Deep Breath" },
  { id = GNATURE, cat = "Protection", n = 2, raids = { hyjal = true }, full = true, note = "Absorbs nature: Nythus the Dreambound, The Wild King" },
  { id = GNATURE, cat = "Protection", n = 1, raids = { barrow = true }, full = true, note = "Absorbs nature; guides suggest one for some pulls" },
}

function R.Raid(id)
  for _, r in ipairs(R.RAIDS) do if r.id == id then return r end end
  return R.RAIDS[1]
end

-- Specs of a class, in list order.
function R.SpecsOf(class)
  local out = {}
  for _, s in ipairs(R.SPECS) do if s.class == class then out[#out + 1] = s end end
  return out
end

-- The player's class token, or Warrior when the client doesn't say.
function R.PlayerClass()
  local token = UnitClass and select(2, UnitClass("player"))
  for _, c in ipairs(R.CLASSES) do if c[1] == token then return token end end
  return "WARRIOR"
end

local function Applies(e, spec, raid, full)
  if e.full and not full then return false end
  if e.ess and full then return false end
  if e.natural ~= nil and e.natural ~= raid.natural then return false end
  if e.raids and not e.raids[raid.id] then return false end
  if e.specs and not e.specs[spec.id] then return false end
  if e.skip and e.skip[spec.id] then return false end
  if e.roles and not e.roles[spec.role] then return false end
  if e.notRoles and e.notRoles[spec.role] then return false end
  return true
end

local function Count(e, spec, raid)
  local n
  if e.dur then n = math.ceil(raid.minutes / e.dur)
  elseif e.per then n = math.ceil(raid.bosses * e.per)
  else n = e.n or 1 end
  if e.hands then n = n * (spec.hands or 1) end
  return n
end

-- How long one lasts or when it's used, for the list.
function R.UsageText(e)
  if e.dur then return e.dur >= 60 and (e.dur / 60 .. (e.dur == 60 and " hour" or " hrs")) or (e.dur .. " min") end
  if e.per then
    if e.per >= 1 then return e.per == 1 and "1 per boss" or (e.per .. " per boss") end
    return "1 per " .. math.floor(1 / e.per + 0.5) .. " bosses"
  end
  return "per raid"
end

-- Cheapest priced item of an entry (or the best one with a price). Returns id, unit price, vendor estimate, the alternatives.
local function Pick(e)
  local ids = type(e.id) == "table" and e.id or { e.id }
  local best, bestPrice, bestEst
  for _, id in ipairs(ids) do
    local p, est = ns.Market.PriceOf(id)
    if p and (not bestPrice or p < bestPrice) then best, bestPrice, bestEst = id, p, est end
    if best and e.best then break end
  end
  return best or ids[1], bestPrice, bestEst, #ids > 1 and ids or nil
end

-- The kit for a spec in a raid. depth: "ess" or "full".
-- Returns lines { id, n, unit, total, est, alts, entry }, total cost, lines without a price, raid.
function R.Kit(specId, raidId, depth)
  local spec = R.specById[specId] or R.SPECS[1]
  local raid = R.Raid(raidId)
  local full = depth == "full"
  local lines, total, missing = {}, 0, 0
  local merged = {}
  local function add(e)
    if not Applies(e, spec, raid, full) then return end
    local id, unit, est, alts = Pick(e)
    local n = Count(e, spec, raid)
    local prev = merged[id]
    if prev then -- the same item twice (mana potions in the full caster kit): one row
      prev.n = prev.n + n
      prev.total = unit and unit * prev.n or nil
      return
    end
    local l = { id = id, n = n, unit = unit, total = unit and unit * n or nil, est = est, alts = alts, entry = e }
    merged[id] = l
    lines[#lines + 1] = l
  end
  for _, e in ipairs(KITS[spec.role]) do add(e) end
  for _, e in ipairs(RAID_EXTRA) do add(e) end
  for _, l in ipairs(lines) do
    if l.total then total = total + l.total else missing = missing + 1 end
  end
  return lines, total, missing, raid, spec
end
