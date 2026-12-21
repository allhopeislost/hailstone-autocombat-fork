local rules = require('lib.rules')
local settings = require('lib.settings')
local fake = require('fake')

local function rows(list) return settings.repair({ spells = list }).spells end

case("rules: the first ready row whose conditions hold fires; blockers say why the others do not", function()
  local r = rows({
    { name = "Heal", target = "self", phase = "always", conditions = { { who = "me", what = "hp", op = "<", value = 50 } } },
    { name = "Nuke", target = "enemy", phase = "combat" },
    { name = "Buff", target = "self", phase = "rest" },
  })
  local spells = { Heal = { gem = 1, ready = true, range = 100 }, Nuke = { gem = 2, ready = true, range = 200 },
    Buff = { gem = 3, ready = true, range = 0 } }
  local w = fake.world({ target = fake.spawn({ id = 9, distance = 50 }), spells = spells, haters = { fake.spawn({ id = 9 }) } })
  w.fighting = true
  local m = rules.new_memory()
  local i, row, to = rules.next("spells", r, w, m)
  eq(i, 2, "the nuke: health is fine")
  eq(to.id, 9, "on the target")
  eq(rules.blocker("spells", 1, r[1], w, m), "conditions", "heal waits")
  eq(rules.blocker("spells", 3, r[3], w, m), "phase", "buff waits for rest")
  w.me.hp = 30
  i = rules.next("spells", r, w, m)
  eq(i, 1, "the heal first now")
  -- Out of range, out of sight, moving with a cast time, casting.
  w.me.hp = 100
  w.target.distance = 250
  eq(rules.blocker("spells", 2, r[2], w, m), "out of range", "range")
  w.target.distance = 50
  w.target.los = false
  eq(rules.blocker("spells", 2, r[2], w, m), "not in sight", "sight")
  w.target.los = true
  spells.Nuke.cast_time = 2000
  w.me.moving = true
  eq(rules.blocker("spells", 2, r[2], w, m), "moving", "moving")
  w.me.moving = false
  w.me.casting = true
  eq(rules.blocker("spells", 2, r[2], w, m), "casting", "casting")
  w.me.casting = false
  spells.Nuke.ready = false
  eq(rules.blocker("spells", 2, r[2], w, m), "not ready", "not ready")
  spells.Nuke.gem = nil
  eq(rules.blocker("spells", 2, r[2], w, m), "not memorized", "not memorized")
end)

case("rules: recast, per target", function()
  local r = rows({ { name = "Dot", target = "enemy", recast = 30, per_target = true } })
  local w = fake.world({ target = fake.spawn({ id = 9 }), spells = { Dot = { gem = 1, ready = true, range = 200 } } })
  w.fighting = true
  local m = rules.new_memory()
  eq(rules.next("spells", r, w, m), 1, "fires")
  rules.fired("spells", 1, r[1], m, w.now, 9)
  eq(rules.blocker("spells", 1, r[1], w, m), "recast", "not again on 9")
  w.target = fake.spawn({ id = 10 })
  eq(rules.blocker("spells", 1, r[1], w, m), "", "a new target is fair game")
  w.target = fake.spawn({ id = 9 })
  w.now = w.now + 30000
  eq(rules.blocker("spells", 1, r[1], w, m), "", "after 30 s")
  rules.forget_targets(m, {})
  local any = false
  for _, by in pairs(m.per_target) do for id in pairs(by) do any = any or id ~= 0 end end
  check(not any, "dead mobs forgotten")
end)

case("rules: a DoT goes again once mine is off the mob, or after its recast when the buffs are unknown", function()
  local r = rows({ settings.row_for_spell({ name = "Imprecation", beneficial = false, target_type = "Single",
    duration = 60 }) })
  local spells = { Imprecation = { gem = 1, ready = true, range = 200, cast_time = 2000 } }
  local buffs = {}
  local w = fake.world({ target = fake.spawn({ id = 9, buffs = buffs }), spells = spells })
  w.fighting = true
  local m = rules.new_memory()
  eq(rules.blocker("spells", 1, r[1], w, m), "", "not on it yet")
  rules.fired("spells", 1, r[1], m, w.now, 9)
  eq(rules.blocker("spells", 1, r[1], w, m), "recast", "the cast and the gap")
  w.now = w.now + 5000
  buffs.Imprecation = "mine"
  eq(rules.blocker("spells", 1, r[1], w, m), "conditions", "it is on")
  buffs.Imprecation = "other"
  eq(rules.blocker("spells", 1, r[1], w, m), "", "someone else's does not count")
  buffs.Imprecation = nil
  eq(rules.blocker("spells", 1, r[1], w, m), "", "off before its duration: again")
  -- Buffs unknown: the per-mob recast decides.
  w.target = fake.spawn({ id = 10 })
  eq(rules.blocker("spells", 1, r[1], w, m), "", "unknown, never cast on 10")
  rules.fired("spells", 1, r[1], m, w.now, 10)
  w.now = w.now + 30000
  eq(rules.blocker("spells", 1, r[1], w, m), "recast", "unknown: waits its duration")
  w.now = w.now + 30000
  eq(rules.blocker("spells", 1, r[1], w, m), "", "unknown: after its duration")
end)

case("rules: a DoT that never stays on goes at most DOT_TRIES times within its recast", function()
  local r = rows({ settings.row_for_spell({ name = "Imprecation", beneficial = false, target_type = "Single",
    duration = 60 }) })
  local w = fake.world({ target = fake.spawn({ id = 9, buffs = {} }),
    spells = { Imprecation = { gem = 1, ready = true, range = 200, cast_time = 2000 } } })
  w.fighting = true
  local m = rules.new_memory()
  for n = 1, rules.DOT_TRIES do
    eq(rules.blocker("spells", 1, r[1], w, m), "", "try " .. n)
    rules.fired("spells", 1, r[1], m, w.now, 9)
    w.now = w.now + 6000
  end
  eq(rules.blocker("spells", 1, r[1], w, m), "recast", "then the recast")
  w.now = w.now + 60000
  eq(rules.blocker("spells", 1, r[1], w, m), "", "once the tries are older than the recast")
  rules.forget_targets(m, {})
  check(next(m.casts["spells:1:spell:Imprecation"]) == nil, "dead mobs' tries forgotten")
end)

case("rules: only the row's own debuff is watched; its other conditions still count", function()
  -- "lacks" another spell: the recast stays, buffs known or not.
  local r = rows({ { name = "Envenomed Bolt", target = "enemy", recast = 42, per_target = true,
    conditions = { { who = "target", what = "mybuff", op = "lacks", value = "Venom of the Snake" } } } })
  local w = fake.world({ target = fake.spawn({ id = 9, buffs = {} }),
    spells = { ["Envenomed Bolt"] = { gem = 1, ready = true, range = 200, cast_time = 2000 } } })
  w.fighting = true
  local m = rules.new_memory()
  check(rules.watches_debuff(r[1], w) == nil, "not watched")
  rules.fired("spells", 1, r[1], m, w.now, 9)
  w.now = w.now + 10000
  eq(rules.blocker("spells", 1, r[1], w, m), "recast", "the recast keeps")
  -- Buffs unknown: the own check is left out, another buff check still fails.
  local r2 = rows({ { name = "Imprecation", target = "enemy", recast = 60, per_target = true, conditions = {
    { who = "target", what = "mybuff", op = "lacks", value = "Imprecation" },
    { who = "target", what = "buff", op = "lacks", value = "Tashania" } } } })
  local w2 = fake.world({ target = fake.spawn({ id = 10 }),
    spells = { Imprecation = { gem = 1, ready = true, range = 200 } } })
  w2.fighting = true
  eq(rules.blocker("spells", 1, r2[1], w2, rules.new_memory()), "conditions", "the other check is unknown: no")
  table.remove(r2[1].conditions, 2)
  eq(rules.blocker("spells", 1, r2[1], w2, rules.new_memory()), "", "the own check alone: the recast decides")
  -- An item: its click spell is the one watched.
  local ri = settings.repair({ items = { { kind = "item", name = "Wand of Venom", target = "enemy", recast = 30,
    per_target = true, conditions = { { who = "target", what = "mybuff", op = "lacks", value = "Poison Bolt" } } } } }).items
  local wi = fake.world({ target = fake.spawn({ id = 9, buffs = {} }), items = { ["Wand of Venom"] = { spell = "Poison Bolt" } } })
  check(rules.watches_debuff(ri[1], wi) ~= nil, "the item's click spell")
  check(rules.watches_debuff(ri[1], fake.world({ items = { ["Wand of Venom"] = { spell = "Other" } } })) == nil,
    "another click spell: not watched")
end)

case("rules: slow rows are skipped on a marked slow-immune target, while other rows and targets go on", function()
  local r = rows({
    { name = "Slow", target = "enemy", phase = "combat" },
    { name = "Nuke", target = "enemy", phase = "combat" },
  })
  local spells = { Slow = { gem = 1, ready = true, range = 200, slow = true },
    Nuke = { gem = 2, ready = true, range = 200, slow = false } }
  local mob = fake.spawn({ id = 9, name = "a boss" })
  local w = fake.world({ target = mob, haters = { mob }, spells = spells })
  w.fighting = true
  local m = rules.new_memory()
  eq(rules.mark_slow_immune(m, 9, "a boss", "testzone"), true, "new mark")
  eq(rules.mark_slow_immune(m, 9, "a boss", "testzone"), false, "already marked")
  eq(rules.blocker("spells", 1, r[1], w, m), "slow immune", "slow row blocked")
  eq(rules.blocker("spells", 2, r[2], w, m), "", "non-slow row still ready")
  eq(rules.next("spells", r, w, m), 2, "the nuke fires instead")
  w.target = fake.spawn({ id = 10, name = "a boss" })
  eq(rules.blocker("spells", 1, r[1], w, m), "", "another target is not blocked")
  w.target = fake.spawn({ id = 9, name = "other name" })
  eq(rules.blocker("spells", 1, r[1], w, m), "", "recycled id with another name is not blocked")
  w.target = fake.spawn({ id = 9, name = "a boss" })
  w.zone = "otherzone"
  eq(rules.blocker("spells", 1, r[1], w, m), "", "another zone is not blocked")
  w.zone = "testzone"
  rules.clear_slow_immune(m)
  eq(rules.blocker("spells", 1, r[1], w, m), "", "cleared")
end)

case("rules: a row for someone missing does not fire; disabled rows never", function()
  local r = rows({ { name = "Pet Heal", target = "pet", phase = "always" }, { name = "Off", enabled = false, phase = "always", target = "self" } })
  local w = fake.world({ spells = { ["Pet Heal"] = { gem = 1, ready = true }, Off = { gem = 2, ready = true } } })
  local m = rules.new_memory()
  eq(rules.blocker("spells", 1, r[1], w, m), "no pet", "no pet")
  eq(rules.blocker("spells", 2, r[2], w, m), "off", "off")
  eq(rules.next("spells", r, w, m), nil, "nothing")
end)

case("rules: a burn row fires only in burn mode; \"burn mode on\" is a condition too", function()
  local r = rows({
    { name = "Big Nuke", target = "enemy", phase = "combat", burn = true },
    { name = "Cheap Nuke", target = "enemy", phase = "combat",
      conditions = { { who = "me", what = "burning", op = "is not" } } },
  })
  eq(r[1].burn, true, "the flag is kept")
  eq(r[2].burn, false, "and defaults off")
  local spells = { ["Big Nuke"] = { gem = 1, ready = true, range = 200 }, ["Cheap Nuke"] = { gem = 2, ready = true, range = 200 } }
  local w = fake.world({ target = fake.spawn({ id = 9 }), spells = spells, haters = { fake.spawn({ id = 9 }) },
    me = { burning = false } })
  w.fighting = true
  local m = rules.new_memory()
  eq(rules.blocker("spells", 1, r[1], w, m), "burn only", "waits for burn mode")
  eq(rules.next("spells", r, w, m), 2, "the cheap one meanwhile")
  w.burn, w.me.burning = true, true
  eq(rules.next("spells", r, w, m), 1, "the burn row first in burn mode")
  eq(rules.blocker("spells", 2, r[2], w, m), "conditions", "the cheap one holds off while burning")
end)

case("rules: an Items row waits for the item to be carried, its recast, its charges, range and standing still", function()
  local row = settings.row({ name = "Rod", kind = "item", target = "enemy" })
  local mem = rules.new_memory()
  local mob = fake.spawn({ id = 9, distance = 120 })
  local w = fake.world({ target = mob, haters = { mob } })
  w.fighting = true
  eq(rules.blocker("items", 1, row, w, mem), "not carried", "not carried")
  local rod = { slot = 25, ready_in = 12, range = 100, cast_time = 2000, charges = 0, max_charges = 5 }
  w.item = function() return rod end
  eq(rules.blocker("items", 1, row, w, mem), "ready in 12s", "recast")
  rod.ready_in = 0
  eq(rules.blocker("items", 1, row, w, mem), "no charges", "charges")
  rod.charges = 2
  eq(rules.blocker("items", 1, row, w, mem), "out of range", "range")
  mob.distance = 50
  w.me.moving = true
  eq(rules.blocker("items", 1, row, w, mem), "moving", "a cast time: not while moving")
  w.me.moving = false
  eq(rules.blocker("items", 1, row, w, mem), "", "fires")
end)

case("rules: rows on the shared combat-skill timer take turns; the others keep their order", function()
  local r = settings.repair({ abilities = {
    { name = "Backstab", kind = "skill", target = "enemy" },
    { name = "Disarm", kind = "skill", target = "enemy" },
    { name = "Bash", kind = "skill", target = "enemy" },
  } }).abilities
  local mob = fake.spawn({ id = 9 })
  local w = fake.world({ target = mob, haters = { mob },
    ready = { ["skill:Backstab"] = true, ["skill:Bash"] = true } })
  w.fighting = true
  local m = rules.new_memory()
  local i = rules.next("abilities", r, w, m)
  eq(i, 1, "Backstab first: neither tried yet, the higher goes")
  rules.tried("abilities", i, r[i], m, w.now)
  w.now = w.now + 10000
  i = rules.next("abilities", r, w, m)
  eq(i, 3, "then Bash, which shares the timer")
  rules.tried("abilities", i, r[i], m, w.now)
  w.now = w.now + 10000
  eq(rules.next("abilities", r, w, m), 1, "then Backstab again")
  -- The turns hold the place of the highest of them: a row with a timer of its own below it waits, one above goes first.
  w = fake.world({ target = mob, haters = { mob },
    ready = { ["skill:Backstab"] = true, ["skill:Bash"] = true, ["skill:Disarm"] = true }, now = w.now })
  w.fighting = true
  eq(rules.next("abilities", r, w, m), 1, "Backstab's turn, in its place above Disarm")
  r[1], r[2] = r[2], r[1]
  eq(rules.next("abilities", r, w, m), 1, "Disarm moved above them goes first")
  r[1], r[2] = r[2], r[1]
  -- One of them held back (off, a condition) leaves the turn to the other.
  r[1].enabled = false
  w = fake.world({ target = mob, haters = { mob }, ready = { ["skill:Backstab"] = true, ["skill:Bash"] = true },
    now = w.now })
  w.fighting = true
  eq(rules.next("abilities", r, w, m), 3, "Bash alone")
end)

case("engine: a shared-timer row the game refuses still gives up its turn", function()
  local engine = require('lib.engine')
  local s = settings.repair({ abilities = {
    { name = "Backstab", kind = "skill", target = "enemy" }, { name = "Bash", kind = "skill", target = "enemy" } } })
  local e = engine.new()
  local io = fake.io()
  io.use = function(kind, name)
    io.used[#io.used + 1] = kind .. ":" .. name
    return name ~= "Backstab" -- no piercer
  end
  engine.start(e, io)
  local mob = fake.spawn({ id = 9 })
  local w = fake.world({ target = mob, haters = { mob }, ready = { ["skill:Backstab"] = true, ["skill:Bash"] = true } })
  engine.tick(e, w, s, io)
  w.now = w.now + 10000
  engine.tick(e, w, s, io)
  eq(io.used[1], "skill:Backstab", "tried first")
  eq(io.used[2], "skill:Bash", "Bash next, although Backstab was refused")
end)

case("rules: an off condition is kept but not counted; all off fires as with none", function()
  local r = rows({ { name = "Heal", target = "self", phase = "always", conditions = {
    { who = "me", what = "hp", op = "<", value = 50 },
    { who = "me", what = "mana", op = ">", value = 20, enabled = false } } } })
  eq(r[1].conditions[1].enabled, true, "on by default")
  eq(r[1].conditions[2].enabled, false, "off is kept")
  local odd = rows({ { name = "Heal", conditions = { { who = "me", what = "hp", op = "<", value = 50, enabled = "no" },
    { who = "me", what = "hp", op = "<", value = 50, enabled = 0 } } } })
  eq(odd[1].conditions[1].enabled, true, "a string is not a switch: on")
  eq(odd[1].conditions[2].enabled, true, "nor a number")
  local w = fake.world({ spells = { Heal = { gem = 1, ready = true, range = 100 } } })
  w.me.mana = 5
  local m = rules.new_memory()
  eq(rules.blocker("spells", 1, r[1], w, m), "conditions", "the health condition still counts")
  w.me.hp = 30
  eq(rules.blocker("spells", 1, r[1], w, m), "", "the off mana condition does not")
  r[1].conditions[1].enabled = false
  w.me.hp = 100
  eq(rules.blocker("spells", 1, r[1], w, m), "", "all off: as with none")
end)

case("rules: an off own-debuff condition is not watched", function()
  local r = rows({ { name = "Imprecation", target = "enemy", recast = 60, per_target = true, conditions = {
    { who = "target", what = "mybuff", op = "lacks", value = "Imprecation", enabled = false } } } })
  local w = fake.world({ target = fake.spawn({ id = 10, buffs = { Imprecation = "mine" } }),
    spells = { Imprecation = { gem = 1, ready = true, range = 200 } } })
  w.fighting = true
  check(rules.watches_debuff(r[1], w) == nil, "not watched")
  eq(rules.blocker("spells", 1, r[1], w, rules.new_memory()), "", "fires though mine is on: the check is off")
end)

case("rules: a condition with an \"or\" group holds when it or one of its group that is on does", function()
  local r = rows({ { name = "Shield", target = "self", phase = "always", conditions = {
    { who = "me", what = "buff", op = "has", value = "Bulwark", any = {
      { who = "me", what = "buff", op = "has", value = "Guardian" },
      { who = "me", what = "buff", op = "has", value = "Conviction", enabled = false } } },
    { who = "me", what = "hp", op = "<", value = 70 } } } })
  local buffs = {}
  local w = fake.world({ spells = { Shield = { gem = 1, ready = true, range = 0 } } })
  w.me.has_buff = function(name) return buffs[name] == true end
  w.me.hp = 50
  local m = rules.new_memory()
  eq(rules.blocker("spells", 1, r[1], w, m), "conditions", "none of the buffs")
  buffs.Guardian = true
  eq(rules.blocker("spells", 1, r[1], w, m), "", "an alternative holds")
  buffs.Guardian, buffs.Conviction = nil, true
  eq(rules.blocker("spells", 1, r[1], w, m), "conditions", "an off alternative does not count")
  buffs.Bulwark = true
  w.me.hp = 90
  eq(rules.blocker("spells", 1, r[1], w, m), "conditions", "the other line still must hold")
  -- The line off: its group is off with it.
  w.me.hp = 50
  buffs.Bulwark = nil
  r[1].conditions[1].enabled = false
  eq(rules.blocker("spells", 1, r[1], w, m), "", "the line and its group are left out")
end)

case("rules: an own-debuff condition with an \"or\" is not the watched check", function()
  local r = rows({ { name = "Imprecation", target = "enemy", recast = 60, per_target = true, conditions = {
    { who = "target", what = "mybuff", op = "lacks", value = "Imprecation", any = {
      { who = "target", what = "hp", op = ">", value = 90 } } } } } })
  local w = fake.world({ target = fake.spawn({ id = 10, buffs = {} }),
    spells = { Imprecation = { gem = 1, ready = true, range = 200 } } })
  check(rules.watches_debuff(r[1], w) == nil, "not required, so not watched")
  r[1].conditions[1].any[1].enabled = false
  check(rules.watches_debuff(r[1], w) ~= nil, "its only alternative off: watched again")
end)

case("rules: a bard's repeating song blocks only its own row", function()
  local r = rows({ { name = "Selo's Accelerando", target = "self", phase = "always" },
    { name = "Chant of Battle", target = "self", phase = "always" } })
  local w = fake.world({ spells = { ["Selo's Accelerando"] = { gem = 1, ready = true, range = 0 },
    ["Chant of Battle"] = { gem = 2, ready = true, range = 0 } } })
  w.me.song = "selo's accelerando"
  local m = rules.new_memory()
  eq(rules.blocker("spells", 1, r[1], w, m), "singing", "already sung")
  eq(rules.blocker("spells", 2, r[2], w, m), "", "another song may go")
end)

case("rules: a bard's repeating song: clickies with a cast time wait too, instant ones do not", function()
  local r = settings.repair({ items = { { name = "Wand", kind = "item", target = "self", phase = "always" },
    { name = "Ring", kind = "item", target = "self", phase = "always" } } }).items
  local w = fake.world({ items = { Wand = { slot = 23, cast_time = 1500, range = 0 },
    Ring = { slot = 22, cast_time = 0, range = 0 } } })
  w.me.song, w.me.song_waits = "selo's accelerando", true
  local m = rules.new_memory()
  eq(rules.blocker("items", 1, r[1], w, m), "singing", "a cast time would end the song")
  eq(rules.blocker("items", 2, r[2], w, m), "", "an instant one goes")
  w.me.song_waits = false
  eq(rules.blocker("items", 1, r[1], w, m), "", "the setting on: it may")
end)
