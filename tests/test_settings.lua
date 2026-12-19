local settings = require('lib.settings')

case("settings: defaults survive a repair unchanged; nonsense takes the default", function()
  local d = settings.repair(nil)
  eq(d.mode, "manual", "mode")
  eq(d.style, "full", "style")
  eq(d.targeting.cons.green, true, "green allowed")
  eq(d.targeting.cons.red, false, "red not")
  eq(#d.spells, 0, "no spells")
  local r = settings.repair({ mode = "berserk", style = 3, general = { attack = "yes", action_gap = 99 },
    rest = { sit_hp = 150, stop_hp = -5 }, targeting = { ignore = { "a_rat", "", 5 } } })
  eq(r.mode, "manual", "bad mode")
  eq(r.style, "full", "bad style")
  eq(r.general.attack, true, "bad bool")
  eq(r.general.action_gap, 5, "gap clamped")
  eq(r.rest.sit_hp, 100, "pct clamped")
  eq(r.rest.stop_hp, 0, "pct floor")
  eq(#r.targeting.ignore, 1, "only real names kept")
end)

case("settings: rows and conditions are repaired; ones that make no sense are dropped", function()
  local r = settings.repair({ spells = {
    { name = "Flame Lick", kind = "spell", target = "enemy", phase = "combat",
      conditions = { { who = "target", what = "hp", op = "<", value = "80" },
        { who = "target", what = "colour", op = "<", value = 1 },
        { who = "me", what = "buff", op = "lacks", value = "Shield" },
        { who = "target", what = "named", op = ">", value = 1 } } },
    { name = "", kind = "spell" },
    { kind = "spell" },
    { name = "Minor Healing", kind = "potion", target = "nobody", phase = "never", recast = -3 },
  } })
  eq(#r.spells, 2, "two rows kept")
  local a = r.spells[1]
  eq(#a.conditions, 2, "two good conditions")
  eq(a.conditions[1].value, 80, "value made a number")
  eq(a.conditions[2].value, "Shield", "buff value text")
  local b = r.spells[2]
  eq(b.kind, "spell", "kind default")
  eq(b.target, "enemy", "target default")
  eq(b.phase, "combat", "phase default")
  eq(b.recast, 0, "recast floor")
  eq(b.enabled, true, "enabled default")
end)

case("settings: the camp needs all its parts", function()
  eq(settings.repair({ hunter = { camp = { x = 1, y = 2, z = 3, zone = "qeynos" } } }).hunter.camp.zone, "qeynos", "kept")
  eq(settings.repair({ hunter = { camp = { x = 1, y = 2 } } }).hunter.camp, nil, "dropped")
end)

case("settings: set by path changes plain values only", function()
  local s = settings.repair(nil)
  local ok
  s, ok = settings.set(s, "targeting.radius", 350)
  check(ok, "radius set")
  eq(s.targeting.radius, 350, "radius")
  s, ok = settings.set(s, "targeting.cons.red", true)
  check(ok and s.targeting.cons.red == true, "con set")
  s, ok = settings.set(s, "mode", "hunter")
  check(ok and s.mode == "hunter", "mode set")
  s, ok = settings.set(s, "mode", "nonsense")
  eq(s.mode, "manual", "a bad mode is repaired to the default")
  s, ok = settings.set(s, "spells", {})
  check(not ok, "a list is not a plain value")
  s, ok = settings.set(s, "nothing.here", 1)
  check(not ok, "unknown path")
  s, ok = settings.set(s, "rest.stand_hp", 140)
  eq(s.rest.stand_hp, 100, "clamped through repair")
end)

case("settings: pet hunt is off by default, with 135 and 75, and its distances stay within the pet's reach", function()
  local d = settings.repair({})
  eq(d.hunter.pet_hunt, false, "off")
  eq(d.hunter.pet_send, 135, "send from")
  eq(d.hunter.pet_stop, 75, "stop at")
  local r = settings.repair({ hunter = { pet_hunt = true, pet_send = 99999, pet_stop = -5 } })
  eq(r.hunter.pet_hunt, true, "on")
  eq(r.hunter.pet_send, settings.PET_REACH, "capped at the pet's reach")
  eq(r.hunter.pet_stop, settings.PET_MIN, "floored")
  local inside = settings.repair({ hunter = { pet_send = 50, pet_stop = 120 } })
  eq(inside.hunter.pet_stop, 50, "the stop is never further off than the send")
end)

case("settings: reposition is off by default, with 4 and 3", function()
  local d = settings.defaults()
  eq(d.general.reposition, false, "off")
  eq(d.general.reposition_after, 4, "after")
  eq(d.general.reposition_close, 3, "close")
end)

case("settings: an old file without the reposition keys gets the defaults and keeps the rest", function()
  local r = settings.repair({ version = 1, general = { attack = false, action_gap = 1 } })
  eq(r.general.reposition, false, "off")
  eq(r.general.reposition_after, 4, "after")
  eq(r.general.reposition_close, 3, "close")
  eq(r.general.attack, false, "attack kept")
  eq(r.general.action_gap, 1, "gap kept")
end)

case("settings: the reposition values are clamped and wrong types take the default", function()
  local high = settings.repair({ general = { reposition = true, reposition_after = 999, reposition_close = 999 } })
  eq(high.general.reposition, true, "on kept")
  eq(high.general.reposition_after, settings.REPOSITION_AFTER_MAX, "after capped")
  eq(high.general.reposition_close, settings.REPOSITION_CLOSE_MAX, "close capped")
  local low = settings.repair({ general = { reposition_after = 0, reposition_close = -5 } })
  eq(low.general.reposition_after, settings.REPOSITION_AFTER_MIN, "after floored")
  eq(low.general.reposition_close, settings.REPOSITION_CLOSE_MIN, "close floored")
  local bad = settings.repair({ general = { reposition = "yes", reposition_after = "soon", reposition_close = {} } })
  eq(bad.general.reposition, false, "bool repaired")
  eq(bad.general.reposition_after, 4, "after repaired")
  eq(bad.general.reposition_close, 3, "close repaired")
  local kept = settings.repair({ general = { reposition_after = 10, reposition_close = 5 } })
  eq(kept.general.reposition_after, 10, "after in range kept")
  eq(kept.general.reposition_close, 5, "close in range kept")
end)

case("settings: Import spell bar makes a row from what each spell is", function()
  local nuke = settings.row_for_spell({ name = "Flame Lick", beneficial = false, target_type = "Single", duration = 0 })
  eq(nuke.target, "enemy", "nuke on the fight target")
  eq(nuke.phase, "combat", "in combat")
  eq(#nuke.conditions, 0, "no conditions")
  local buff = settings.row_for_spell({ name = "Skin like Wood", beneficial = true, target_type = "Single", duration = 1800 })
  eq(buff.target, "self", "buff on me")
  eq(buff.phase, "always", "any time")
  eq(buff.conditions[1].what, "buff", "when I lack it")
  eq(buff.conditions[1].op, "lacks", "lacks")
  eq(buff.conditions[1].value, "Skin like Wood", "its own name")
  local heal = settings.row_for_spell({ name = "Minor Healing", beneficial = true, target_type = "Single", duration = 0 })
  eq(heal.target, "self", "heal on me")
  eq(heal.conditions[1].what, "hp", "under a health mark")
  local petbuff = settings.row_for_spell({ name = "Spirit Strength", beneficial = true, target_type = "Pet", duration = 600 })
  eq(petbuff.target, "pet", "pet buff on the pet")
  eq(petbuff.recast, 600, "again once it runs out")
end)

case("settings: a count keeps its radius, clamped; an AE spell imports with the AE guards", function()
  local r = settings.row({ name = "Fire Storm", conditions = {
    { who = "target", what = "near_haters", op = ">=", value = 3, radius = 25 },
    { who = "me", what = "near_idle", op = "<=", value = 0, radius = 9999 },
    { who = "me", what = "near_npcs", op = "<=", value = "x" },
    { who = "me", what = "near_haters", op = "is", value = 1 },  -- not a count's operator: dropped
  } })
  eq(#r.conditions, 3, "three kept")
  eq(r.conditions[1].radius, 25, "radius kept")
  eq(r.conditions[2].radius, 300, "radius clamped")
  eq(r.conditions[3].radius, 30, "radius defaulted")
  eq(r.conditions[3].value, 3, "count defaulted")

  local pb = settings.row_for_spell({ name = "Upheaval", beneficial = false, target_type = "PB AE", ae_range = 35 })
  eq(pb.target, "enemy", "PB AE on the fight")
  eq(#pb.conditions, 2, "two guards")
  eq(pb.conditions[1].who, "me", "centred on me")
  eq(pb.conditions[1].what, "near_haters", "enough mobs on me")
  eq(pb.conditions[1].radius, 35, "in its reach")
  eq(pb.conditions[2].what, "near_idle", "and no adds")
  eq(pb.conditions[2].op, "<=", "none")
  local ta = settings.row_for_spell({ name = "Rain of Fire", beneficial = false, target_type = "Targeted AE", ae_range = 0 })
  eq(ta.conditions[1].who, "target", "centred on the target")
  eq(ta.conditions[1].radius, 30, "a missing range guessed")
  local hl = settings.row_for_spell({ name = "Hate Wave", beneficial = false, target_type = "Hatelist" })
  eq(hl.conditions[1].what, "haters", "a hatelist spell counts the extended target")
  local nuke = settings.row_for_spell({ name = "Flame Lick", beneficial = false, target_type = "Single" })
  eq(#nuke.conditions, 0, "a single-target spell gets none")
  local dot = settings.row_for_spell({ name = "Imprecation", beneficial = false, target_type = "Single", duration = 60 })
  eq(dot.target, "enemy", "DoT on the fight target")
  eq(dot.conditions[1].what, "mybuff", "when mine is not on it")
  eq(dot.conditions[1].op, "lacks", "lacks")
  eq(dot.conditions[1].value, "Imprecation", "its own name")
  check(dot.per_target and dot.recast == 60, "else again after its duration, per mob")
end)

case("settings: Items rows are kept; a starting row for a click item comes from its spell, lacking the spell's buff", function()
  local s = settings.repair({ items = { { name = "Cloak of Flames", kind = "item", target = "self" }, { kind = "item" } } })
  eq(#s.items, 1, "the nameless row dropped")
  eq(s.items[1].kind, "item", "kind")
  local r = settings.row_for_spell({ kind = "item", name = "Cloak of Flames", spell = "Flaming Sword of Xuzl",
    beneficial = true, duration = 600 })
  eq(r.kind, "item", "an item row")
  eq(r.name, "Cloak of Flames", "named for the item")
  eq(r.target, "self", "on me")
  eq(r.conditions[1].value, "Flaming Sword of Xuzl", "when I lack the spell's buff")
  eq(settings.repair({ hunter = { pull_kind = "item", pull_name = "x" } }).hunter.pull_kind, "", "no item pulls yet")
end)

case("settings: Mob Con defaults allow all and repaired settings preserve exclusions", function()
  local defaults = settings.defaults().targeting.mob_cons
  for _, tier in ipairs(settings.MOB_CONS) do eq(defaults[tier], true, tier .. " enabled by default") end
  local s = settings.repair({ targeting = { mob_cons = { Ally = false, Scowling = "off" } } })
  eq(s.targeting.mob_cons.Ally, false, "saved exclusion")
  eq(s.targeting.mob_cons.Scowling, true, "wrong type repaired")
  s = settings.set(s, "targeting.mob_cons.Threateningly", false)
  eq(s.targeting.mob_cons.Threateningly, false, "individual toggle persists")
end)

case("settings: a condition's \"or\" group is kept one level deep, capped, its bad lines dropped", function()
  local any = {}
  for k = 1, settings.MAX_ALTERNATIVES + 3 do any[k] = { who = "me", what = "hp", op = "<", value = k } end
  any[2] = { who = "nobody", what = "hp", op = "<", value = 1 } -- dropped
  any[3].any = { { who = "me", what = "mana", op = "<", value = 1 } } -- no deeper group
  local r = settings.repair({ spells = { { name = "Heal", conditions = {
    { who = "me", what = "hp", op = "<", value = 50, any = any },
    { who = "me", what = "hp", op = "<", value = 40, any = {} } } } } }).spells[1]
  eq(#r.conditions[1].any, settings.MAX_ALTERNATIVES, "capped")
  eq(r.conditions[1].any[2].value, 3, "the bad one dropped")
  eq(r.conditions[1].any[2].any, nil, "one level deep")
  eq(r.conditions[2].any, nil, "an empty group is no group")
  local off = settings.repair({ spells = { { name = "Heal", conditions = { { who = "me", what = "hp", op = "<", value = 50,
    any = { { who = "me", what = "mana", op = "<", value = 20, enabled = false } } } } } } }).spells[1]
  eq(off.conditions[1].any[1].enabled, false, "an alternative's switch is kept")
end)

case("settings: the window's \"or\" cap is the settings' own", function()
  local f = assert(io.open(assert(package.searchpath("ui.modern.autocombat", package.path))))
  local text = f:read("a")
  f:close()
  eq(tonumber(text:match("local COND_OR_MAX = (%d+)")), settings.MAX_ALTERNATIVES, "the same cap")
end)

case("settings: the window's pet hunt limits are the settings' own", function()
  local f = assert(io.open(assert(package.searchpath("ui.modern.autocombat", package.path))))
  local text = f:read("a")
  f:close()
  local lo, hi = text:match("local PET_MIN, PET_REACH = (%d+), (%d+)")
  eq(tonumber(lo), settings.PET_MIN, "the lower limit")
  eq(tonumber(hi), settings.PET_REACH, "the pet's reach")
end)

case("settings: memorizing the Spells rows is off by default", function()
  eq(settings.repair({}).general.memorize_spells, false, "off")
  eq(settings.repair({ general = { memorize_spells = true } }).general.memorize_spells, true, "kept on")
end)

case("settings: each profile gets its own reposition keys, filled and repaired", function()
  local profiles = require('lib.profiles')
  local st = profiles.load({ profile_format = profiles.FORMAT, active = "Melee", order = { "Melee", "Caster" },
    profiles = { Melee = { general = { reposition = true, reposition_after = 999 } }, Caster = { general = {} } } },
    settings.repair)
  eq(st.profiles.Melee.general.reposition, true, "on kept in its profile")
  eq(st.profiles.Melee.general.reposition_after, settings.REPOSITION_AFTER_MAX, "repaired in its profile")
  eq(st.profiles.Caster.general.reposition, false, "the other profile gets the default")
  eq(st.profiles.Caster.general.reposition_close, 3, "and the default close")
end)
