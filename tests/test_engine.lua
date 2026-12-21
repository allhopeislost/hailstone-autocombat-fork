local reach_evidence = require('lib/reach_evidence')
local engine = require('lib.engine')
local rules = require('lib.rules')
local settings = require('lib.settings')
local fake = require('fake')

local function setup(given)
  local s = settings.repair(given)
  local e = engine.new()
  local io = fake.io()
  engine.start(e, io)
  return s, e, io
end

local function triune_setup(given)
  local s, e, io = setup(given)
  io.pet_group = function() return true end
  io.pet_retry_ms = function() return 5000 end
  return s, e, io
end

case("engine: manual full targets the mob on you, sticks, attacks, sends the pet, fires a row from each page", function()
  local s, e, io = setup({ abilities = { { name = "Kick", kind = "skill", target = "enemy" } },
    spells = { { name = "Flame Lick", target = "enemy" } } })
  local mob = fake.spawn({ id = 9, name = "a gnoll", distance = 12 })
  local pet = fake.spawn({ id = 50, npc = false })
  engine.tick(e, fake.world({ haters = { mob }, pet = pet }), s, io)
  check(io.has("/target id 9"), "targets it")
  io.clear()
  local w = fake.world({ haters = { mob }, target = mob, pet = pet, ready = { ["skill:Kick"] = true },
    spells = { ["Flame Lick"] = { gem = 2, ready = true, range = 100 } } })
  engine.tick(e, w, s, io)
  check(io.has("/stick id 9"), "sticks")
  check(io.has("/attack on"), "attacks")
  check(io.has("/pet attack"), "pet")
  eq(io.pet_attacks, 1, "the pet order once")
  eq(io.used[1], "skill:Kick", "the ability first")
  eq(e.fight_id, 9, "fighting it")
  io.clear()
  -- The ability page waits for its gap; the spell page fires.
  w.now = w.now + 100
  w.me.combat = true
  engine.tick(e, w, s, io)
  check(io.has("/cast 2"), "the spell")
  check(not io.has("/stick id 9") and not io.has("/pet attack"), "not again")
  eq(io.pet_attacks, 0, "the pet order not asked again")
end)

case("engine: the stick line carries the stick distance and behind exactly as set", function()
  local function stick_line(general)
    local s, e, io = setup({ general = general })
    local mob = fake.spawn({ id = 9, name = "a gnoll", distance = 12 })
    engine.tick(e, fake.world({ haters = { mob }, target = mob }), s, io)
    for _, l in ipairs(io.lines) do
      if l:find("^/stick") then return l end
    end
  end
  eq(stick_line({}), "/stick id 9", "no distance, not behind")
  eq(stick_line({ stick_distance = 15 }), "/stick id 9 15", "with a distance")
  eq(stick_line({ behind = true }), "/stick id 9 behind", "behind")
  eq(stick_line({ stick_distance = 15, behind = true }), "/stick id 9 15 behind", "distance and behind")
end)

case("engine: a client that reads the pet's target sends the order again until the pet is on it", function()
  local s, e, io = setup({})
  local pet = fake.spawn({ id = 2, npc = false })
  pet.target_known, pet.target_id = true, 0
  local mob = fake.spawn({ id = 9 })
  local function at(now) return fake.world({ haters = { mob }, target = mob, pet = pet, now = now }) end
  engine.tick(e, at(100000), s, io)
  eq(io.pet_attacks, 1, "sent")
  engine.tick(e, at(102900), s, io)
  eq(io.pet_attacks, 1, "not again within the gap")
  engine.tick(e, at(103000), s, io)
  eq(io.pet_attacks, 2, "again: the pet did not take it")
  pet.target_id = 7
  engine.tick(e, at(108900), s, io)
  eq(io.pet_attacks, 2, "the second gap is twice the first")
  engine.tick(e, at(109000), s, io)
  eq(io.pet_attacks, 3, "again: the pet is on another mob")
  pet.target_id = 9
  engine.tick(e, at(109100), s, io)
  engine.tick(e, at(120000), s, io)
  eq(io.pet_attacks, 3, "never while the pet is on the fight target")

  -- A pet already on the mob (sent by the player) is left alone, and nothing is called back on pause.
  local s2, e2, io2 = setup({})
  local mob2 = fake.spawn({ id = 10 })
  local pet2 = fake.spawn({ id = 3, npc = false })
  pet2.target_known, pet2.target_id = true, 10
  engine.tick(e2, fake.world({ haters = { mob2 }, target = mob2, pet = pet2 }), s2, io2)
  eq(io2.pet_attacks, 0, "not sent")
  check(not e2.pet_out, "not Auto Combat's to call back")

  -- io.pet_retry_ms sets the gap (Triune's is longer).
  local s3, e3, io3 = setup({})
  io3.pet_retry_ms = function() return 5000 end
  pet.target_id = 0
  engine.tick(e3, at(100000), s3, io3)
  engine.tick(e3, at(104000), s3, io3)
  eq(io3.pet_attacks, 1, "not again within the longer gap")
  engine.tick(e3, at(105000), s3, io3)
  eq(io3.pet_attacks, 2, "again after it")
end)

case("engine: an order sent while the pet was far goes again the moment it comes near, not after the gap", function()
  local s, e, io = setup({})
  io.pet_retry_ms = function() return 5000 end
  local pet = fake.spawn({ id = 2, npc = false, x = 400 })
  pet.target_known, pet.target_id = true, 0
  local mob = fake.spawn({ id = 9 })
  local function at(now) return fake.world({ haters = { mob }, target = mob, pet = pet, now = now }) end
  engine.tick(e, at(100000), s, io)
  eq(io.pet_attacks, 1, "sent while far")
  engine.tick(e, at(100500), s, io)
  eq(io.pet_attacks, 1, "not again while still far")
  pet.x = 20 -- Summon Companion
  engine.tick(e, at(100600), s, io)
  eq(io.pet_attacks, 2, "at once when near")
  engine.tick(e, at(101000), s, io)
  eq(io.pet_attacks, 2, "then the gap again")
end)

case("engine: the pet order stops after a few tries, each gap twice the one before, and says so once", function()
  local s, e, io = setup({})
  local pet = fake.spawn({ id = 2, npc = false })
  pet.target_known, pet.target_id = true, 0
  local mob = fake.spawn({ id = 9, name = "a gnoll" })
  local function at(now) return fake.world({ haters = { mob }, target = mob, pet = pet, now = now }) end
  local sent = {}
  for now = 100000, 200000, 100 do
    local before = io.pet_attacks
    engine.tick(e, at(now), s, io)
    if io.pet_attacks > before then sent[#sent + 1] = now end
  end
  eq(#sent, 4, "four orders in all")
  eq(sent[2] - sent[1], 3000, "then 3 s")
  eq(sent[3] - sent[2], 6000, "then 6 s")
  eq(sent[4] - sent[3], 12000, "then 12 s")
  local said = 0
  for _, l in ipairs(e.log) do if l:find("does not take the order on a gnoll", 1, true) then said = said + 1 end end
  eq(said, 1, "logged once")
  -- Logged only once the last order had its whole gap.
  local s2, e2, io2 = setup({})
  local logged_at
  for now = 100000, 200000, 100 do
    engine.tick(e2, at(now), s2, io2)
    if not logged_at and e2.last:find("does not take the order", 1, true) then logged_at = now end
  end
  eq(logged_at, sent[4] + 24000, "after the fourth order's 24 s gap")
  -- The next target is a fresh start.
  local mob2 = fake.spawn({ id = 10 })
  engine.tick(e, fake.world({ haters = { mob2 }, target = mob2, pet = pet, now = 200100 }), s, io)
  eq(io.pet_attacks, 5, "sent on the next target")
end)

case("engine: a pet that leaves the fight target is sent back after a grace, at most every 5 s", function()
  local s, e, io = setup({})
  local pet = fake.spawn({ id = 2, npc = false })
  pet.target_known, pet.target_id = true, 0
  local mob = fake.spawn({ id = 9 })
  local function at(now) return fake.world({ haters = { mob }, target = mob, pet = pet, now = now }) end
  engine.tick(e, at(100000), s, io)
  pet.target_id = 9
  engine.tick(e, at(100500), s, io)
  eq(io.pet_attacks, 1, "on it")
  -- A focus change reads no target for a moment: not sent inside the grace.
  pet.target_id = 0
  engine.tick(e, at(105000), s, io)
  engine.tick(e, at(106400), s, io)
  eq(io.pet_attacks, 1, "not inside the grace")
  pet.target_id = 9
  engine.tick(e, at(106500), s, io)
  pet.target_id = 7 -- pulled onto another mob
  engine.tick(e, at(107000), s, io)
  engine.tick(e, at(108400), s, io)
  eq(io.pet_attacks, 1, "still inside the grace")
  engine.tick(e, at(108500), s, io)
  eq(io.pet_attacks, 2, "sent back")
  pet.target_id = 9
  engine.tick(e, at(109000), s, io)
  pet.target_id = 7
  engine.tick(e, at(109100), s, io)
  engine.tick(e, at(113400), s, io)
  eq(io.pet_attacks, 2, "not within 5 s of the last order")
  engine.tick(e, at(113500), s, io)
  eq(io.pet_attacks, 3, "sent back again after 5 s")
end)

case("engine: a pet that keeps leaving is sent back at most three times per target", function()
  local s, e, io = setup({})
  local pet = fake.spawn({ id = 2, npc = false, target_known = true, target_id = 9 })
  local mob = fake.spawn({ id = 9 })
  engine.tick(e, fake.world({ haters = { mob }, target = mob, pet = pet, now = 100000 }), s, io)
  eq(io.pet_attacks, 0, "already on it")
  -- The player sent it: no record, so the first drift is a first order. Then it is confirmed, leaves, and so on.
  local function run(from, to)
    for now = from, to, 100 do
      pet.target_id = (now // 8000) % 2 == 0 and 9 or 7 -- on it 8 s, off it 8 s
      engine.tick(e, fake.world({ haters = { mob }, target = mob, pet = pet, now = now }), s, io)
    end
  end
  run(100100, 400000)
  eq(e.pet_sent[9].rounds, 3, "three rounds sent back")
  local sent = io.pet_attacks
  check(sent > 3 and sent <= 4 * 4, "each round has its own few tries, no more")
  run(400100, 1000000)
  eq(io.pet_attacks, sent, "then no more")
end)

case("engine: a pet that has used its rounds and leaves again is noted once", function()
  local s, e, io = setup({})
  local pet = fake.spawn({ id = 2, npc = false, target_known = true, target_id = 9 })
  local mob = fake.spawn({ id = 9, name = "a gnoll" })
  for now = 100000, 600000, 100 do
    pet.target_id = (now // 8000) % 2 == 0 and 9 or 7
    engine.tick(e, fake.world({ haters = { mob }, target = mob, pet = pet, now = now }), s, io)
  end
  local said = 0
  for _, l in ipairs(e.log) do if l:find("keeps leaving a gnoll", 1, true) then said = said + 1 end end
  eq(said, 1, "noted once")
end)

case("engine: a return to an earlier target sends at once, and a mezzed mob gets no order", function()
  local s, e, io = setup({})
  local pet = fake.spawn({ id = 2, npc = false, target_known = true, target_id = 0 })
  local a = fake.spawn({ id = 9 })
  local b = fake.spawn({ id = 10 })
  engine.tick(e, fake.world({ haters = { a }, target = a, pet = pet, now = 100000 }), s, io)
  pet.target_id = 9
  engine.tick(e, fake.world({ haters = { a }, target = a, pet = pet, now = 100100 }), s, io)
  e.force_id = 10
  engine.tick(e, fake.world({ haters = { a, b }, target = b, pet = pet, now = 100200 }), s, io)
  eq(io.pet_attacks, 2, "sent at B")
  pet.target_id = 10
  e.force_id = 9
  engine.tick(e, fake.world({ haters = { a, b }, target = a, pet = pet, now = 100300 }), s, io)
  eq(io.pet_attacks, 3, "at once back on A, no grace from the old record")

  local s2, e2, io2 = setup({})
  local mezzed = fake.spawn({ id = 11, mezzed = true })
  engine.tick(e2, fake.world({ target = mezzed, haters = { mezzed }, pet = pet, now = 100000 }), s2, io2)
  eq(io2.pet_attacks, 0, "not at a mezzed mob")
end)

case("engine: a new pet mid-fight gets the order at once, and none goes while the player feigns death", function()
  local s, e, io = setup({})
  local pet = fake.spawn({ id = 2, npc = false })
  pet.target_known, pet.target_id = true, 0
  local mob = fake.spawn({ id = 9 })
  engine.tick(e, fake.world({ haters = { mob }, target = mob, pet = pet, now = 100000 }), s, io)
  eq(io.pet_attacks, 1, "sent")
  local pet2 = fake.spawn({ id = 3, npc = false })
  pet2.target_known, pet2.target_id = true, 0
  engine.tick(e, fake.world({ haters = { mob }, target = mob, pet = pet2, now = 100100 }), s, io)
  eq(io.pet_attacks, 2, "the new pet at once")

  local s2, e2, io2 = setup({})
  local w = fake.world({ haters = { mob }, target = mob, pet = pet, me = { feigned = true } })
  engine.tick(e2, w, s2, io2)
  eq(io2.pet_attacks, 0, "not while feigned")
end)

case("engine: an older client sends once more when the pet comes within reach, and logs a far pet once", function()
  local s, e, io = setup({})
  local pet = fake.spawn({ id = 2, npc = false, x = 400 })
  local mob = fake.spawn({ id = 9, name = "a gnoll" })
  local function at(now) return fake.world({ haters = { mob }, target = mob, pet = pet, now = now }) end
  engine.tick(e, at(100000), s, io)
  eq(io.pet_attacks, 1, "sent")
  local warned = 0
  for _, l in ipairs(e.log) do if l:find("too far from a gnoll", 1, true) then warned = warned + 1 end end
  eq(warned, 1, "the far pet is logged")
  engine.tick(e, at(110000), s, io)
  eq(io.pet_attacks, 1, "not again while it is still far")
  pet.x = 100
  engine.tick(e, at(110100), s, io)
  eq(io.pet_attacks, 2, "once more within reach")
  engine.tick(e, at(120000), s, io)
  eq(io.pet_attacks, 2, "and no more")
  warned = 0
  for _, l in ipairs(e.log) do if l:find("too far from a gnoll", 1, true) then warned = warned + 1 end end
  eq(warned, 1, "logged once")
end)

case("engine: the pet order is asked once per fight target, and not when off or without a pet", function()
  local s, e, io = setup({})
  local pet = fake.spawn({ id = 2, npc = false })
  local mob = fake.spawn({ id = 9 })
  engine.tick(e, fake.world({ haters = { mob }, target = mob, pet = pet }), s, io)
  eq(io.pet_attacks, 1, "asked once")
  engine.tick(e, fake.world({ haters = { mob }, target = mob, pet = pet, now = 100100 }), s, io)
  eq(io.pet_attacks, 1, "not again for the same fight target")
  local mob2 = fake.spawn({ id = 10 })
  engine.tick(e, fake.world({ haters = { mob2 }, target = mob2, pet = pet, now = 100200 }), s, io)
  eq(io.pet_attacks, 2, "asked for the next fight target")

  local s2, e2, io2 = setup({ general = { pet_attack = false } })
  engine.tick(e2, fake.world({ haters = { mob }, target = mob, pet = pet }), s2, io2)
  eq(io2.pet_attacks, 0, "not asked with pet attack off")

  local s3, e3, io3 = setup({})
  engine.tick(e3, fake.world({ haters = { mob }, target = mob }), s3, io3)
  eq(io3.pet_attacks, 0, "not asked without a pet")
end)

case("engine: a heal on yourself mid-fight targets you, casts, and goes back to the mob with attack", function()
  local s, e, io = setup({ spells = { { name = "Heal", target = "self", phase = "always",
    conditions = { { who = "me", what = "hp", op = "<", value = 50 } } } } })
  local mob = fake.spawn({ id = 9 })
  local w = fake.world({ haters = { mob }, target = mob, me = { hp = 30, combat = true },
    spells = { Heal = { gem = 1, ready = true, range = 100 } } })
  engine.tick(e, w, s, io)
  local seq = table.concat(io.lines, "|")
  check(seq:find("/attack off|/target id 1|/cast 1|/target id 9|/attack on", 1, true) ~= nil, "sequence: " .. seq)
  -- A self-only spell needs no target change.
  io.clear()
  w.now = w.now + 5000
  w.spell = function() return { gem = 1, ready = true, range = 0, self_only = true } end
  engine.tick(e, w, s, io)
  check(io.has("/cast 1") and not io.has("/target id 1"), "self only: just cast")
end)

case("engine: a Self AA and a group buff on me cast without changing the target, while an unknown ability keeps the switch", function()
  -- A self-only AA (Blade Guardian) is cast on the caster without the player's selected target changing.
  local s, e, io = setup({ abilities = { { name = "Blade Guardian", kind = "aa", target = "self", phase = "combat" } } })
  local s2, e2, io2 = setup({ spells = { { name = "Group Buff", target = "self", phase = "combat" } } })
  local s3, e3, io3 = setup({ spells = { { name = "Heal", target = "self", phase = "combat" } } })
  local s4, e4, io4 = setup({ abilities = { { name = "Old AA", kind = "aa", target = "self", phase = "combat" } } })
  local mob = fake.spawn({ id = 9 })
  local w = fake.world({ haters = { mob }, target = mob, me = { combat = true },
    ready = { ["aa:Blade Guardian"] = true },
    abilities = { ["aa:Blade Guardian"] = { target_type = "Self", needs_target = false } } })
  engine.tick(e, w, s, io)
  eq(io.used[1], "aa:Blade Guardian", "uses the AA")
  check(not io.has("/target id 1"), "Self AA: no target switch to me")
  check(not io.has("/attack off"), "Self AA: attack stays on")
  check(not io.has("/attack on"), "Self AA: not re-enabled")
  local w2 = fake.world({ haters = { mob }, target = mob, me = { combat = true },
    spells = { ["Group Buff"] = { gem = 1, ready = true, range = 0, target_type = "Group v2", needs_target = false } } })
  engine.tick(e2, w2, s2, io2)
  check(io2.has("/cast 1"), "group buff casts")
  check(not io2.has("/target id 1") and not io2.has("/attack off"), "group buff: no target switch or attack off")
  local w3 = fake.world({ haters = { mob }, target = mob, me = { combat = true },
    spells = { Heal = { gem = 2, ready = true, range = 100, target_type = "Single", needs_target = true } } })
  engine.tick(e3, w3, s3, io3)
  local seq = table.concat(io3.lines, "|")
  check(seq:find("/attack off|/target id 1|/cast 2|/target id 9|/attack on", 1, true) ~= nil, "heal sequence: " .. seq)
  local w4 = fake.world({ haters = { mob }, target = mob, me = { combat = true }, ready = { ["aa:Old AA"] = true } })
  engine.tick(e4, w4, s4, io4)
  check(io4.has("/target id 1"), "unknown ability keeps the safe target switch")
  eq(io4.used[1], "aa:Old AA", "and still uses the ability")
end)

case("engine: manual partial fights only the NPC you target once you attack or it is on you, and never moves you", function()
  local s, e, io = setup({ style = "partial" })
  local mob = fake.spawn({ id = 9 })
  engine.tick(e, fake.world({ target = mob }), s, io)
  eq(#io.lines, 0, "not yet")
  eq(e.status, "Waiting for your target", "status")
  -- Another mob on me is not chosen in partial.
  engine.tick(e, fake.world({ target = mob, haters = { fake.spawn({ id = 11 }) } }), s, io)
  eq(e.fight_id, 0, "not the other")
  engine.tick(e, fake.world({ target = mob, me = { combat = true } }), s, io)
  eq(e.fight_id, 9, "fights once you attack")
  check(io.has("/face fast"), "faces")
  for _, l in ipairs(io.lines) do check(not l:find("^/stick") and not l:find("^/nav") and not l:find("^/target"), "no moving: " .. l) end
end)

case("engine: a fight ends, then it rests and stands up", function()
  local s, e, io = setup({})
  local mob = fake.spawn({ id = 9 })
  engine.tick(e, fake.world({ haters = { mob }, target = mob }), s, io)
  io.clear()
  engine.tick(e, fake.world({ me = { combat = true, mana = 20 } }), s, io)
  check(io.has("/stick off"), "unstick")
  check(io.has("/attack off"), "attack off")
  check(io.has("/sit"), "sits for mana")
  eq(e.status, "Resting", "resting")
  -- Not sitting yet (no answer): no /sit every tick, and one log line.
  io.clear()
  engine.tick(e, fake.world({ me = { mana = 20 }, now = 100100 }), s, io)
  eq(#io.lines, 0, "no /sit again at once")
  engine.tick(e, fake.world({ me = { mana = 20 }, now = 104000 }), s, io)
  check(io.has("/sit"), "/sit again later")
  local n = 0
  for _, l in ipairs(e.log) do if l == "Resting" then n = n + 1 end end
  eq(n, 1, "logged once")
  io.clear()
  engine.tick(e, fake.world({ me = { sitting = true, mana = 60 } }), s, io)
  eq(#io.lines, 0, "keeps sitting")
  engine.tick(e, fake.world({ me = { sitting = true, mana = 96 } }), s, io)
  check(io.has("/stand"), "stands when full")
end)

case("engine: pauses on death, low health, and a mode the server turned off", function()
  local s, e, io = setup({ rest = { stop_hp = 20 } })
  engine.tick(e, fake.world({ me = { hp = 10 } }), s, io)
  check(not e.running, "paused on health")
  check(io.said[1]:find("below 20%%") ~= nil, "said why")
  engine.start(e, io)
  engine.tick(e, fake.world({ me = { dead = true } }), s, io)
  check(not e.running, "paused on death")
  engine.start(e, io)
  engine.tick(e, fake.world({ allowed = { manual = false } }), s, io)
  check(not e.running, "paused: not allowed")
end)

case("engine: hunter roams to a mob over the mesh, engages it in reach, and gives up on one it cannot reach", function()
  local s, e, io = setup({ mode = "hunter" })
  local mob = fake.spawn({ id = 20, name = "a bat", x = 100, y = 0, distance = 100, level = 10 })
  local w = fake.world({ hunt = { mob }, spawns = { mob }, paths = { [20] = 120 } })
  engine.tick(e, w, s, io)
  eq(e.hunt and e.hunt.id, 20, "chose it")
  engine.tick(e, w, s, io)
  check(io.has("/nav id 20 distance=10"), "walks there")
  mob.distance = 20
  engine.tick(e, w, s, io)
  eq(e.engage_id, 20, "engages in reach")
  io.clear()
  engine.tick(e, w, s, io)
  check(io.has("/target id 20"), "targets it to fight")
  -- One it cannot reach is skipped; one it walks to for too long is given up.
  local s2, e2, io2 = setup({ mode = "hunter" })
  local far = fake.spawn({ id = 30, x = 50, y = 0, distance = 50 })
  local w2 = fake.world({ hunt = { far }, spawns = { far }, paths = { [30] = 5000 } })
  engine.tick(e2, w2, s2, io2)
  eq(e2.hunt, nil, "path too long")
  check(e2.skip[30] ~= nil, "skipped")
  local s3, e3, io3 = setup({ mode = "hunter", hunter = { give_up = 10 } })
  local slow = fake.spawn({ id = 40, x = 50, y = 0, distance = 50 })
  local w3 = fake.world({ hunt = { slow }, spawns = { slow }, paths = { [40] = 60 } })
  engine.tick(e3, w3, s3, io3)
  engine.tick(e3, w3, s3, io3)
  check(io3.has("/nav id 40 distance=10"), "walking")
  w3.now = w3.now + 11000
  engine.tick(e3, w3, s3, io3)
  eq(e3.hunt, nil, "given up")
  check(io3.has("/nav stop"), "walk stopped")
end)

case("engine: pet hunt sends the pet from 135, stops at 75 in sight, and fights from there without stick", function()
  local s, e, io = setup({ mode = "hunter", hunter = { pet_hunt = true },
    spells = { { name = "Flame Lick", target = "enemy" } } })
  local pet = fake.spawn({ id = 50, npc = false })
  local mob = fake.spawn({ id = 20, name = "a bat", x = 100, distance = 200 })
  local w = fake.world({ hunt = { mob }, spawns = { mob }, paths = { [20] = 220 }, pet = pet,
    spells = { ["Flame Lick"] = { gem = 2, ready = true, range = 200 } } })
  engine.tick(e, w, s, io)
  eq(e.hunt and e.hunt.id, 20, "chose it")
  engine.tick(e, w, s, io)
  check(io.has("/nav id 20 distance=10"), "walks there")
  check(not io.has("/target id 20"), "not targeted yet")
  -- 130: target it, then send the pet, and walk on.
  mob.distance = 130
  io.clear()
  engine.tick(e, w, s, io)
  check(io.has("/target id 20"), "targets it from 135")
  w.target, w.target_id = mob, 20
  engine.tick(e, w, s, io)
  check(io.has("/pet attack"), "the pet is sent")
  check(not io.has("/nav stop"), "walks on")
  -- 70 without sight: walk on.
  mob.distance, mob.los = 70, false
  engine.tick(e, w, s, io)
  eq(e.engage_id, 0, "no stop without sight")
  -- In sight: stop and fight from there.
  mob.los = true
  engine.tick(e, w, s, io)
  check(io.has("/nav stop"), "stops")
  eq(e.engage_id, 20, "engages it")
  io.clear()
  w.now = w.now + 100
  engine.tick(e, w, s, io)
  eq(e.fight_id, 20, "fighting it")
  check(not io.has("/stick id 20"), "no stick")
  check(not io.has("/nav id 20 distance=10"), "stays where it stopped")
  check(io.has("/cast 2"), "the rows fire")
end)

case("engine: pet hunt walks up during a fight that starts far off, and waits with no pet", function()
  local s, e, io = setup({ mode = "hunter", hunter = { pet_hunt = true },
    spells = { { name = "Flame Lick", target = "enemy" } } })
  local pet = fake.spawn({ id = 50, npc = false })
  local mob = fake.spawn({ id = 20, name = "a bat", distance = 120 })
  local spells = { ["Flame Lick"] = { gem = 2, ready = true, range = 200 } }
  local w = fake.world({ haters = { mob }, target = mob, pet = pet, spells = spells })
  engine.tick(e, w, s, io)
  check(io.has("/nav id 20 distance=10"), "walks up")
  check(not io.has("/stick id 20"), "no stick")
  check(not io.has("/cast 2"), "no cast while walking")
  check(io.has("/pet attack"), "the pet is sent")
  mob.distance = 74
  io.clear()
  engine.tick(e, w, s, io)
  check(io.has("/nav stop"), "stops at 75")
  check(io.has("/cast 2"), "and casts")
  -- A little further off is not a reason to walk again.
  mob.distance = 90
  io.clear()
  w.now = w.now + 5000
  engine.tick(e, w, s, io)
  check(not io.has("/nav id 20 distance=10"), "stays within the margin")

  -- No pet: stand and wait.
  local s2, e2, io2 = setup({ mode = "hunter", hunter = { pet_hunt = true } })
  local mob2 = fake.spawn({ id = 21, distance = 200 })
  local w2 = fake.world({ hunt = { mob2 }, spawns = { mob2 }, paths = { [21] = 220 } })
  engine.tick(e2, w2, s2, io2)
  eq(e2.hunt, nil, "no hunt")
  eq(e2.status, "Pet hunt: waiting for your pet", "says why")

  -- With the general pet setting off, pet hunt still sends it, once per mob.
  local s4, e4, io4 = setup({ mode = "hunter", hunter = { pet_hunt = true }, general = { pet_attack = false } })
  local mob4 = fake.spawn({ id = 23, distance = 120 })
  local w4 = fake.world({ haters = { mob4 }, target = mob4, pet = fake.spawn({ id = 51, npc = false }) })
  engine.tick(e4, w4, s4, io4)
  w4.now = w4.now + 5000
  engine.tick(e4, w4, s4, io4)
  local orders = 0
  for _, l in ipairs(io4.lines) do if l == "/pet attack" then orders = orders + 1 end end
  eq(orders, 1, "sent once, with the general pet setting off")

  -- Out of sight inside the stop distance: it walks on.
  local s5, e5, io5 = setup({ mode = "hunter", hunter = { pet_hunt = true } })
  local mob5 = fake.spawn({ id = 24, distance = 40, los = false })
  engine.tick(e5, fake.world({ haters = { mob5 }, target = mob5, pet = fake.spawn({ id = 52, npc = false }) }), s5, io5)
  check(io5.has("/nav id 24 distance=10"), "walks on without sight")

  -- Camp keeps its own pull: pet hunt does not apply there.
  local s3, e3, io3 = setup({ mode = "hunter", hunter = { pet_hunt = true, style = "camp" } })
  local mob3 = fake.spawn({ id = 22, distance = 10 })
  engine.tick(e3, fake.world({ haters = { mob3 }, target = mob3 }), s3, io3)
  check(io3.has("/stick id 22"), "camp sticks as before")
end)

case("engine: hunter roaming looks past the search radius when nothing is near", function()
  local s, e, io = setup({ mode = "hunter" })
  local far = fake.spawn({ id = 50, name = "a far wolf", x = 3000, y = 0, distance = 3000 })
  local w = fake.world({ hunt = { far }, spawns = { far }, paths = { [50] = 3500 } })
  engine.tick(e, w, s, io)
  eq(e.hunt and e.hunt.id, 50, "chose the far one, however long the walk")
  -- A camp keeps to its leash.
  local s2, e2, io2 = setup({ mode = "hunter", hunter = { style = "camp", camp = { x = 0, y = 0, z = 0, zone = "testzone" } } })
  local w2 = fake.world({ hunt = { far }, spawns = { far }, paths = { [50] = 3500 } })
  engine.tick(e2, w2, s2, io2)
  eq(e2.hunt, nil, "camp: not past the leash")
end)

case("engine: hunter waits for the mesh instead of skipping mobs for long, and says why it finds none", function()
  local s, e, io = setup({ mode = "hunter" })
  local mob = fake.spawn({ id = 60, x = 80, y = 0, distance = 80 })
  local w = fake.world({ hunt = { mob }, spawns = { mob }, paths = {},
    mesh = { loaded = true, complete = false, built = 3, total = 10 } })
  engine.tick(e, w, s, io)
  eq(e.hunt, nil, "no path yet")
  eq(e.status, "Waiting for the navigation mesh (3/10)", "status")
  w.now = w.now + 100
  engine.tick(e, w, s, io)
  eq(e.status, "Waiting for the navigation mesh (3/10)", "the reason stays between looks")
  check(e.last:find("NPCs 1", 1, true), "logged with counts: " .. e.last)
  check(e.skip[60] and e.skip[60] - w.now <= 20000, "tried again soon")
  -- Once the mesh has its path, it goes.
  w.now = w.now + 21000
  w.path_length = function() return 90 end
  engine.tick(e, w, s, io)
  eq(e.hunt and e.hunt.id, 60, "chose it once there is a path")
  -- All left out by the Targeting page.
  local s2, e2, io2 = setup({ mode = "hunter" })
  local grey = fake.spawn({ id = 70, x = 50, y = 0, distance = 50, con = "grey" })
  engine.tick(e2, fake.world({ hunt = { grey }, spawns = { grey }, paths = { [70] = 60 } }), s2, io2)
  eq(e2.status, "No mobs to hunt: the Targeting page leaves out all 1 NPCs", "filtered status")
  local s3, e3, io3 = setup({ mode = "hunter" })
  engine.tick(e3, fake.world({ hunt = {} }), s3, io3)
  eq(e3.status, "No NPCs in the zone", "empty zone")
end)

case("engine: hunter at a camp pulls with a spell and walks back", function()
  local s, e, io = setup({ mode = "hunter", hunter = { style = "camp", camp = { x = 0, y = 0, z = 0, zone = "testzone" },
    pull_kind = "spell", pull_name = "Pull" } })
  local mob = fake.spawn({ id = 20, x = 80, y = 0, distance = 80 })
  local w = fake.world({ hunt = { mob }, spawns = { mob }, paths = { [20] = 90 },
    spells = { Pull = { gem = 4, ready = true, range = 200 } } })
  engine.tick(e, w, s, io)
  eq(e.hunt and e.hunt.id, 20, "chose it")
  engine.tick(e, w, s, io)
  check(io.has("/target id 20"), "targets it from range")
  w.target, w.target_id = mob, 20
  engine.tick(e, w, s, io)
  check(io.has("/cast 4"), "pulls")
  check(io.has("/nav loc 0.0 0.0 0.0"), "back to camp")
  check(e.hunt.pulled, "pulled")
  -- A camp in another zone does not count.
  local s2, e2, io2 = setup({ mode = "hunter", hunter = { style = "camp", camp = { x = 500, y = 0, z = 0, zone = "elsewhere" } } })
  engine.tick(e2, fake.world({}), s2, io2)
  check(not io2.has("/nav loc 0.0 500.0 0.0"), "no walk to another zone's camp")
end)

case("engine: assist asks the assist's target, joins it once low enough, follows between fights", function()
  local s, e, io = setup({ mode = "assist", assist = { engage_pct = 90, follow_distance = 20 } })
  local ma = fake.spawn({ id = 2, name = "Tank", npc = false, pc = true, distance = 60 })
  engine.tick(e, fake.world({ assist = ma }), s, io)
  check(io.has("/assist Tank"), "assists")
  check(io.has("/nav id 2 distance=20"), "follows")
  local mob = fake.spawn({ id = 9, hp = 95 })
  io.clear()
  engine.tick(e, fake.world({ assist = ma, target = mob, haters = { fake.spawn({ id = 12 }) } }), s, io)
  eq(e.fight_id, 0, "waits at 95%, and ignores what is on me")
  mob.hp = 85
  engine.tick(e, fake.world({ assist = ma, target = mob }), s, io)
  eq(e.fight_id, 9, "joins at 85%")
  check(io.has("/stick id 9"), "sticks")
  local s2, e2, io2 = setup({ mode = "assist" })
  engine.tick(e2, fake.world({}), s2, io2)
  eq(e2.status, "No assist", "no assist")
end)

case("engine: Full and Hunter fight only the extended target's mobs and Hunter's own pick, never a target merely selected", function()
  for _, mode in ipairs({ "manual", "hunter" }) do
    local s, e, io = setup({ mode = mode })
    engine.start(e, io)
    -- My animated corpse targeted, auto attack on, nothing on me.
    local corpse = fake.spawn({ id = 30, name = "Gennro`s animated corpse", owned = true })
    engine.tick(e, fake.world({ target = corpse, me = { combat = true }, pet = fake.spawn({ id = 2, npc = false }) }), s, io)
    eq(e.fight_id, 0, mode .. ": not fought")
    check(not io.has("/pet attack"), mode .. ": the pet is not sent")
    -- An ordinary NPC targeted with attack on but not on me: not Auto Combat's fight either.
    io.clear()
    local bystander = fake.spawn({ id = 31 })
    engine.tick(e, fake.world({ target = bystander, me = { combat = true } }), s, io)
    eq(e.fight_id, 0, mode .. ": a bystander is not fought")
  end
  -- Partial: the player's pick, but never someone's pet.
  local s, e, io = setup({ style = "partial" })
  engine.start(e, io)
  local corpse = fake.spawn({ id = 30, owned = true })
  engine.tick(e, fake.world({ target = corpse, me = { combat = true } }), s, io)
  eq(e.fight_id, 0, "partial: not a pet")
end)

case("engine: pause calls the pet back and turns off the attack Auto Combat started", function()
  local s, e, io = setup({})
  engine.start(e, io)
  local mob = fake.spawn({ id = 9, distance = 5 })
  local pet = fake.spawn({ id = 2, npc = false })
  engine.tick(e, fake.world({ haters = { mob }, target = mob, pet = pet }), s, io)
  check(io.has("/attack on"), "attacking")
  eq(io.pet_attacks, 1, "pet sent")
  io.clear()
  engine.pause(e, io)
  check(io.has("/pet back off"), "pet called back")
  check(io.has("/attack off"), "attack off")
  -- Paused with nothing started: nothing said to the pet or the attack.
  local s2, e2, io2 = setup({})
  engine.start(e2, io2)
  engine.pause(e2, io2)
  check(not io2.has("/pet back off") and not io2.has("/attack off"), "nothing to undo")
  -- The pet's mob died: nothing to call it back from.
  local s3, e3, io3 = setup({})
  engine.start(e3, io3)
  engine.tick(e3, fake.world({ haters = { mob }, target = mob, pet = pet }), s3, io3)
  eq(io3.pet_attacks, 1, "pet sent")
  local dead = fake.spawn({ id = 9, dead = true })
  engine.tick(e3, fake.world({ spawns = { dead }, pet = pet, now = 100100 }), s3, io3)
  io3.clear()
  engine.pause(e3, io3)
  check(not io3.has("/pet back off"), "not after the mob died")
  -- A mob dropped alive (ignored) may still hold the pet: pause calls it back.
  local s5, e5, io5 = setup({})
  engine.start(e5, io5)
  engine.tick(e5, fake.world({ haters = { mob }, target = mob, pet = pet }), s5, io5)
  e5.ignore[9] = true
  engine.tick(e5, fake.world({ haters = { mob }, spawns = { mob }, pet = pet, now = 100100 }), s5, io5)
  eq(e5.fight_id, 0, "no longer fought")
  io5.clear()
  engine.pause(e5, io5)
  check(io5.has("/pet back off"), "called back from a live mob")
  -- io.pet_back_off, where given, is the call back (every pet on Triune).
  local s4, e4, io4 = setup({})
  local backed = 0
  io4.pet_back_off = function() backed = backed + 1 end
  engine.start(e4, io4)
  engine.tick(e4, fake.world({ haters = { mob }, target = mob, pet = pet }), s4, io4)
  engine.pause(e4, io4)
  eq(backed, 1, "io.pet_back_off used")
  check(not io4.has("/pet back off"), "not the plain line")
end)

case("engine: burn mode ends once the extended target list is clear after a fight", function()
  local e = engine.new()
  local io = fake.io()
  engine.set_burn(e, true, io)
  check(e.burn, "on")
  check(not engine.burn_tick(e, 0, io), "on before the pull: it waits for a fight")
  check(e.burn, "still on")
  check(not engine.burn_tick(e, 2, io), "mobs on me")
  check(not engine.burn_tick(e, 1, io), "one left")
  check(engine.burn_tick(e, 0, io), "all gone: over")
  check(not e.burn, "off")
  check(not engine.burn_tick(e, 0, io), "stays off")
  -- Turned off by hand mid-fight; on again forgets the last fight.
  engine.set_burn(e, true, io)
  engine.burn_tick(e, 3, io)
  engine.set_burn(e, false, io)
  check(not e.burn, "off by hand")
  engine.set_burn(e, true, io)
  check(not engine.burn_tick(e, 0, io), "a fresh burn waits for its own fight")
  -- Pausing Auto Combat leaves it alone.
  engine.start(e, io)
  engine.pause(e, io)
  check(e.burn, "pause keeps burn mode")
end)

case("engine: a forced mob is fought first in every mode until it dies; an ignored one is left alone", function()
  local a = fake.spawn({ id = 9, name = "a gnoll", hp = 30 })
  local b = fake.spawn({ id = 10, name = "a gnoll pup", hp = 90 })
  local c = fake.spawn({ id = 11, name = "a gnoll scout", hp = 60 })
  local s, e, io = setup({ targeting = { priority = "lowest_hp" } })
  engine.tick(e, fake.world({ haters = { a, b, c } }), s, io)
  check(io.has("/target id 9"), "lowest health first")
  -- Force the healthiest one: it is fought now.
  io.clear()
  engine.force(e, 10, "a gnoll pup", io)
  engine.tick(e, fake.world({ haters = { a, b, c }, target = a }), s, io)
  check(io.has("/target id 10"), "the forced one")
  -- Ignore it instead: the force goes; ignore the next best too: the third.
  io.clear()
  engine.ignore(e, 10, "a gnoll pup", io)
  eq(e.force_id, 0, "ignoring the forced one unforces it")
  engine.ignore(e, 9, "a gnoll", io)
  engine.tick(e, fake.world({ haters = { a, b, c }, target = b }), s, io)
  check(io.has("/target id 11"), "the one not ignored")
  -- Forcing an ignored mob takes the ignore off.
  engine.force(e, 9, "a gnoll", io)
  check(not e.ignore[9], "unignored by force")
  engine.force(e, 9, "a gnoll", io)
  eq(e.force_id, 0, "force again: unforced")

  -- Assist and Partial: the force wins over the assist's or the player's pick.
  for _, mode in ipairs({ { mode = "assist" }, { mode = "manual", style = "partial" } }) do
    local s2, e2, io2 = setup(mode)
    engine.force(e2, 11, "a gnoll scout", io2)
    engine.tick(e2, fake.world({ haters = { a, b, c }, target = a, assist = fake.spawn({ id = 70, pc = true, npc = false }),
      me = { combat = true } }), s2, io2)
    check(io2.has("/target id 11"), mode.mode .. ": the forced one")
  end
  -- Partial: an ignored target is not fought even when the player attacks it.
  local s3, e3, io3 = setup({ mode = "manual", style = "partial" })
  engine.ignore(e3, 9, "a gnoll", io3)
  engine.tick(e3, fake.world({ haters = { a }, target = a, me = { combat = true } }), s3, io3)
  eq(e3.fight_id, 0, "partial leaves the ignored target alone")
end)

case("engine: a force ends when its mob dies; ignores end when nothing else is on the list", function()
  local e = engine.new()
  local io = fake.io()
  local living = { [9] = true, [10] = true, [11] = true }
  local function alive(id) return living[id] == true end
  engine.force(e, 9, "a gnoll", io)
  engine.ignore(e, 10, "a pup", io)
  engine.update_marks(e, { 9, 10, 11 }, alive, io)
  eq(e.force_id, 9, "kept while it lives")
  living[9] = nil
  engine.update_marks(e, { 10, 11 }, alive, io)
  eq(e.force_id, 0, "dead: the force is over")
  check(e.ignore[10], "the ignore stays while 11 is on the list")
  engine.update_marks(e, { 10 }, alive, io)
  check(not e.ignore[10], "only the ignored one left: ignores cleared")
  -- An ignored mob that dies is forgotten; one off the list is kept while others are on it.
  engine.ignore(e, 10, "a pup", io)
  engine.ignore(e, 11, "a scout", io)
  living[11] = nil
  engine.update_marks(e, { 10, 12 }, function(id) return id == 10 or id == 12 end, io)
  check(e.ignore[10] and not e.ignore[11], "the dead one forgotten")
  engine.update_marks(e, {}, function() return true end, io)
  check(not e.ignore[10], "an empty list clears them")
end)

case("engine: an Items row clicks the item where it is (/useitem slot and bag place), on the fight target", function()
  local s, e, io = setup({ items = { { name = "Wand of Testing", kind = "item", target = "enemy" } } })
  local mob = fake.spawn({ id = 9, distance = 40 })
  local w = fake.world({ haters = { mob }, target = mob, me = { combat = true },
    items = { ["Wand of Testing"] = { slot = 24, sub = 3, cast_time = 0, range = 200 } } })
  engine.tick(e, w, s, io)
  check(io.has("/useitem 24 3"), "clicked in its bag: " .. table.concat(io.lines, "|"))
  check(not io.has("/target id 1"), "no target change for the fight target")
  eq(e.last, "Clicked Wand of Testing on mob9", "noted")
  -- Not again within the item gap, though the server has not started its recast yet.
  io.clear()
  w.now = w.now + 1000
  engine.tick(e, w, s, io)
  check(not io.has("/useitem 24 3"), "not clicked again at once")
  w.now = w.now + 3000
  engine.tick(e, w, s, io)
  check(io.has("/useitem 24 3"), "clicked again after the gap")
end)

case("engine: a worn click item on yourself mid-fight targets you and goes back; one on its recast waits", function()
  local s, e, io = setup({ items = { { name = "Mask of Mending", kind = "item", target = "self", phase = "always",
    conditions = { { who = "me", what = "hp", op = "<", value = 50 } } } } })
  local mob = fake.spawn({ id = 9 })
  local items = { ["Mask of Mending"] = { slot = 3, cast_time = 1500, range = 0, ready_in = 40 } }
  local w = fake.world({ haters = { mob }, target = mob, me = { hp = 30, combat = true }, items = items })
  engine.tick(e, w, s, io)
  check(not io.has("/useitem 3"), "on its recast: waits")
  items["Mask of Mending"].ready_in = 0
  w.now = w.now + 5000
  engine.tick(e, w, s, io)
  local seq = table.concat(io.lines, "|")
  check(seq:find("/attack off|/target id 1|/useitem 3|/target id 9|/attack on", 1, true) ~= nil, "sequence: " .. seq)
end)

case("engine: every fight mode keeps attacking at zero percent until the NPC becomes a corpse", function()
  for _, mode in ipairs({ "full", "partial", "assist", "forced", "engage" }) do
    local s, e, io = setup({ mode = mode == "engage" and "hunter" or mode == "assist" and "assist" or "manual",
      style = mode == "partial" and "partial" or "full",
      abilities = { { name = "Kick", kind = "skill", target = "enemy" } } })
    local mob = fake.spawn({ id = 9, hp = 1 })
    local next_mob = fake.spawn({ id = 10, distance = 100, x = 100 })
    local assist = fake.spawn({ id = 2, npc = false, pc = true })
    local haters = (mode == "full" or mode == "partial") and { mob } or {}
    if mode == "forced" then engine.force(e, mob.id, mob.name, io) end
    if mode == "engage" then e.engage_id = mob.id end
    local function snapshot(now)
      return fake.world({ now = now, target = mob, haters = haters, assist = assist,
        me = { combat = now > 100000 }, ready = { ["skill:Kick"] = true },
        hunt = { next_mob }, spawns = { mob, next_mob }, paths = { [10] = 100 } })
    end
    engine.tick(e, snapshot(100000), s, io)
    eq(e.fight_id, 9, mode .. ": began fighting")
    check(io.has("/attack on"), mode .. ": attack started")
    mob.hp = 0
    io.clear()
    engine.tick(e, snapshot(105000), s, io)
    eq(e.fight_id, 9, mode .. ": retained the zero-percent target")
    eq(io.used[1], "skill:Kick", mode .. ": ability still fires")
    check(not io.has("/attack off") and not io.has("/stick off"), mode .. ": combat continues")
    check(not io.has("/target id 10") and not io.has("/nav id 10 distance=10"), mode .. ": no next mob")
    check(e.hunt == nil, mode .. ": no new hunt")
    mob.npc, mob.dead, mob.hp = false, true, 100 -- death is independent of the last health update
    haters = {}
    io.clear()
    engine.tick(e, snapshot(110000), s, io)
    eq(e.fight_id, 0, mode .. ": corpse ends the fight")
    eq(#io.used, 0, mode .. ": no ability against a corpse")
    check(io.has("/attack off"), mode .. ": stops attacking after death")
    if mode == "engage" then eq(e.hunt and e.hunt.id, 10, "hunter chooses the next mob after death") end
  end
end)

case("engine: assist can acquire a target already at zero percent and keeps it when the assist changes targets", function()
  local s, e, io = setup({ mode = "assist", abilities = { { name = "Kick", kind = "skill", target = "enemy" } } })
  local mob = fake.spawn({ id = 9, hp = 0 })
  local other = fake.spawn({ id = 10 })
  local assist = fake.spawn({ id = 2, npc = false, pc = true })
  engine.tick(e, fake.world({ target = mob, assist = assist, ready = { ["skill:Kick"] = true } }), s, io)
  eq(e.fight_id, 9, "acquires the living target at zero percent")
  check(io.has("/attack on"), "starts attacking")
  eq(io.used[1], "skill:Kick", "uses its ability")
  io.clear()
  engine.tick(e, fake.world({ now = 105000, target = other, assist = assist, spawns = { mob } }), s, io)
  eq(e.fight_id, 9, "keeps the original living target")
  check(io.has("/target id 9"), "retargets it instead of following the assist's new target")
  io.clear()
  engine.tick(e, fake.world({ now = 110000, me = { combat = true } }), s, io)
  eq(e.fight_id, 0, "despawn ends the fight")
  check(io.has("/attack off"), "despawn stops attacking")
end)

case("engine: a pending hunt survives zero percent and is replaced after despawn", function()
  local s, e, io = setup({ mode = "hunter" })
  local mob = fake.spawn({ id = 9, hp = 1, x = 100, distance = 100 })
  local other = fake.spawn({ id = 10, x = 200, distance = 200 })
  local w = fake.world({ hunt = { mob, other }, spawns = { mob, other }, paths = { [9] = 100, [10] = 200 } })
  engine.tick(e, w, s, io)
  eq(e.hunt and e.hunt.id, 9, "chooses the first mob")
  mob.hp = 0
  io.clear()
  engine.tick(e, w, s, io)
  eq(e.hunt and e.hunt.id, 9, "keeps the pending hunt at zero percent")
  check(io.has("/nav id 9 distance=10"), "continues walking to it")
  io.clear()
  local gone = fake.world({ now = 105000, hunt = { other }, spawns = { other }, paths = { [10] = 200 } })
  engine.tick(e, gone, s, io)
  eq(e.hunt and e.hunt.id, 10, "chooses a replacement after despawn")
  engine.tick(e, gone, s, io)
  check(io.has("/nav id 10 distance=10"), "walks to the replacement")
end)

case("engine: an NPC's pet on you is fought, even at zero percent", function()
  local s, e, io = setup({})
  local pet = fake.spawn({ id = 30, name = "a gnoll's warder", npc = false, hp = 0 })
  engine.tick(e, fake.world({ haters = { pet } }), s, io)
  check(io.has("/target id 30"), "targets the pet on us")
end)

case("engine: a pet record from another zone is not kept for a reused mob number", function()
  local s, e, io = setup({})
  local pet = fake.spawn({ id = 2, npc = false, target_known = true, target_id = 0 })
  local mob = fake.spawn({ id = 9 })
  local function at(now, zone) return fake.world({ haters = { mob }, target = mob, pet = pet, now = now, zone = zone }) end
  for now = 100000, 160000, 100 do engine.tick(e, at(now, "zonea"), s, io) end
  eq(io.pet_attacks, 4, "the tries used up in the old zone")
  engine.tick(e, at(160100, "zoneb"), s, io)
  eq(io.pet_attacks, 5, "sent at once in the new zone")
end)

case("engine: pet hunt sends the pet again at the stop, and gives up on a mob that never comes to a fight", function()
  local s, e, io = setup({ mode = "hunter", hunter = { pet_hunt = true, give_up = 30 } })
  local pet = fake.spawn({ id = 50, npc = false })
  local mob = fake.spawn({ id = 20, name = "a bat", distance = 130 })
  local w = fake.world({ hunt = { mob }, spawns = { mob }, paths = { [20] = 150 }, pet = pet })
  engine.tick(e, w, s, io)
  w.target, w.target_id = mob, 20
  engine.tick(e, w, s, io)
  local function orders()
    local n = 0
    for _, l in ipairs(io.lines) do if l == "/pet attack" then n = n + 1 end end
    return n
  end
  eq(orders(), 1, "sent from 135")
  mob.distance = 70
  engine.tick(e, w, s, io)
  eq(e.engage_id, 20, "stopped at it")
  w.now = w.now + 100
  engine.tick(e, w, s, io)
  eq(orders(), 2, "sent once more at the stop, the pet near now")
  w.now = w.now + 5000
  engine.tick(e, w, s, io)
  eq(orders(), 2, "and no more")
  -- The mob never comes on me: given up after give_up seconds.
  w.now = w.now + 30 * 1000
  engine.tick(e, w, s, io)
  eq(e.engage_id, 0, "given up")
  check(e.skip[20] ~= nil, "left for a while")
end)

case("engine: pet hunt stops the walk-up when the mob dies on the way", function()
  local s, e, io = setup({ mode = "hunter", hunter = { pet_hunt = true } })
  local mob = fake.spawn({ id = 20, name = "a bat", distance = 120 })
  local w = fake.world({ haters = { mob }, target = mob, pet = fake.spawn({ id = 50, npc = false }) })
  engine.tick(e, w, s, io)
  check(io.has("/nav id 20 distance=10"), "walks up")
  io.clear()
  mob.dead = true
  w.haters = {}
  engine.tick(e, w, s, io)
  check(io.has("/nav stop"), "the walk stops")
  eq(e.nav, nil, "no walk left")
end)

case("engine: losing the pet after stopping cancels a pending pull", function()
  local s, e, io = setup({ mode = "hunter", hunter = { pet_hunt = true },
    spells = { { name = "Flame Lick", target = "enemy" } } })
  local mob = fake.spawn({ id = 20, x = 70, distance = 70 })
  local w = fake.world({ hunt = { mob }, spawns = { mob }, paths = { [20] = 70 },
    pet = fake.spawn({ id = 50, npc = false }), spells = { ["Flame Lick"] = { gem = 2, ready = true, range = 200 } } })
  engine.tick(e, w, s, io)
  engine.tick(e, w, s, io)
  eq(e.engage_id, 20, "stopped at the mob")
  w.pet, w.target, w.target_id = nil, mob, 20
  io.clear()
  engine.tick(e, w, s, io)
  eq(e.engage_id, 0, "pull cancelled")
  eq(e.fight_id, 0, "no fight")
  check(not io.has("/cast 2"), "no pull spell")
end)

-- A bard singing a song that repeats: the client calls it casting the whole time. (The engine marks a repeat in the
-- snapshot, which the client reads afresh each tick: a test sets it again before each tick.)
local function singing(w, name, ms)
  w.me.bard, w.me.casting, w.me.casting_name, w.me.casting_ms, w.me.song = true, true, name, ms, nil
end

case("engine: a bard's repeating song stops nothing after its own cast time", function()
  local s, e, io = setup({ mode = "hunter" })
  local mob = fake.spawn({ id = 20, name = "a bat", x = 100, y = 0, distance = 100, level = 10 })
  local w = fake.world({ hunt = { mob }, spawns = { mob }, paths = { [20] = 120 } })
  singing(w, "Selo's Accelerando", 3000)
  engine.tick(e, w, s, io)
  eq(e.hunt, nil, "the song's own cast: waits")
  w.now = w.now + 3000
  singing(w, "Selo's Accelerando", 3000)
  engine.tick(e, w, s, io)
  eq(e.hunt, nil, "still within the settle")
  w.now = w.now + 600
  singing(w, "Selo's Accelerando", 3000)
  engine.tick(e, w, s, io)
  eq(e.hunt and e.hunt.id, 20, "the song repeats: Hunter goes on")
  -- A new song (another twist): its own cast time counts again.
  io.clear()
  singing(w, "Chant of Battle", 3000)
  w.now = w.now + 100
  engine.tick(e, w, s, io)
  check(not io.has("/nav id 20 distance=10"), "waits for the new song's cast")
end)

local function count(io, line)
  local n = 0
  for _, l in ipairs(io.lines) do if l == line then n = n + 1 end end
  return n
end

-- A fight on mob 9 with the stick on; the first tick sticks. `stick` is what the client says of the stick after.
local function stuck_fight(stick, given)
  local s, e, io = setup(given or {})
  local mob = fake.spawn({ id = 9, name = "a gnoll", distance = 17 })
  local w = fake.world({ haters = { mob }, target = mob, me = { combat = true } })
  engine.tick(e, w, s, io)
  check(io.has("/stick id 9"), "sticks")
  check(not io.has("/face fast"), "no face on the tick it sticks")
  w.stick = stick
  io.clear()
  return s, e, io, w
end

local FACE_MS = 1000 -- engine.lua FACE_MS

case("engine: a stick the client ended by itself: the mob is faced once a second, never stuck again here", function()
  local s, e, io, w = stuck_fight({ active = false, target = 0 })
  w.now = w.now + 100
  engine.tick(e, w, s, io)
  eq(count(io, "/face fast"), 1, "faced")
  io.clear()
  w.now = w.now + FACE_MS - 1
  engine.tick(e, w, s, io)
  eq(count(io, "/face fast"), 0, "not again within the gap")
  w.now = w.now + 1
  engine.tick(e, w, s, io)
  eq(count(io, "/face fast"), 1, "again after it")
  for _, l in ipairs(io.lines) do check(not l:find("^/stick"), "no /stick from the fight: " .. l) end
  -- Moving or casting: not faced.
  io.clear()
  w.now = w.now + FACE_MS
  w.me.moving = true
  engine.tick(e, w, s, io)
  w.me.moving, w.me.casting = false, true
  engine.tick(e, w, s, io)
  eq(count(io, "/face fast"), 0, "not while moving or casting")
end)

case("engine: a stick on another spawn counts as gone; a running or unknown stick is not faced", function()
  local s, e, io, w = stuck_fight({ active = true, target = 12 })
  w.now = w.now + 100
  engine.tick(e, w, s, io)
  eq(count(io, "/face fast"), 1, "on another spawn: faced")
  local function quiet(stick, what)
    local s2, e2, io2, w2 = stuck_fight(stick)
    for _ = 1, 3 do
      w2.now = w2.now + FACE_MS
      engine.tick(e2, w2, s2, io2)
    end
    eq(count(io2, "/face fast"), 0, what)
  end
  quiet({ active = true, target = 9 }, "running on the mob: not faced")
  quiet({ active = true }, "running, target unknown: not faced")
  quiet({}, "nothing known: not faced")
  quiet(nil, "no Stick TLO: not faced")
end)

case("engine: a stick gone while held for a cast is not faced; Manual partial faces as before, nothing more", function()
  local s, e, io, w = stuck_fight({ active = false, target = 0 })
  e.held, e.held_at = true, w.now
  w.now = w.now + 100
  engine.tick(e, w, s, io)
  eq(count(io, "/face fast"), 0, "held: not faced")
  -- Partial never sticks: its own face, once a second, whatever the client says of a stick.
  local sp, ep, iop = setup({ style = "partial" })
  local mob = fake.spawn({ id = 9 })
  local wp = fake.world({ target = mob, me = { combat = true }, stick = { active = false, target = 0 } })
  engine.tick(ep, wp, sp, iop)
  wp.now = wp.now + FACE_MS - 1
  engine.tick(ep, wp, sp, iop)
  eq(count(iop, "/face fast"), 1, "once within the gap")
  for _, l in ipairs(iop.lines) do check(not l:find("^/stick"), "partial: no stick: " .. l) end
end)

case("engine: a cast holds the stick until it is over, then lets it go on", function()
  local s, e, io = setup({ spells = { { name = "Flame Lick", target = "enemy" } } })
  local mob = fake.spawn({ id = 9, distance = 12 })
  local w = fake.world({ haters = { mob }, target = mob,
    spells = { ["Flame Lick"] = { gem = 2, ready = true, range = 200, cast_time = 2000 } } })
  w.can_hold = true
  engine.tick(e, w, s, io)
  check(io.has("/stick id 9"), "sticks")
  check(io.has("/cast 2"), "casts")
  local pause_at, cast_at
  for k, l in ipairs(io.lines) do
    if l == "/stick pause" then pause_at = k elseif l == "/cast 2" then cast_at = k end
  end
  check(pause_at and cast_at and pause_at < cast_at, "held before the cast")
  -- Casting: still held, no new stick on a new target meanwhile.
  io.clear()
  w.me.casting = true
  local other = fake.spawn({ id = 10, distance = 12, hp = 10 })
  w.haters = { mob, other }
  mob.dead = true
  w.now = w.now + 500
  engine.tick(e, w, s, io)
  check(not io.has("/stick unpause"), "held while casting")
  check(not io.has("/stick id 10"), "no new stick while held")
  -- Over: let go.
  io.clear()
  w.me.casting = false
  w.now = w.now + 1500
  engine.tick(e, w, s, io)
  eq(count(io, "/stick unpause"), 1, "let go once")
end)

case("engine: no hold for an instant cast, a bard, an older client, the setting off, or nothing moving", function()
  local function try(opts)
    local s, e, io = setup({ general = { still_to_cast = opts.setting ~= false, stick = opts.stick ~= false },
      spells = { { name = "Nuke", target = "enemy" } } })
    local mob = fake.spawn({ id = 9, distance = 12 })
    local w = fake.world({ haters = { mob }, target = mob,
      spells = { Nuke = { gem = 1, ready = true, range = 200, cast_time = opts.cast_time or 2000 } } })
    w.can_hold = opts.can_hold ~= false
    w.me.bard = opts.bard == true
    engine.tick(e, w, s, io)
    check(io.has("/cast 1"), "casts")
    return io.has("/stick pause")
  end
  check(try({}), "held normally")
  check(not try({ cast_time = 0 }), "instant: no hold")
  check(not try({ bard = true }), "a bard: no hold")
  check(not try({ can_hold = false }), "older client: no hold")
  check(not try({ setting = false }), "setting off: no hold")
  check(not try({ stick = false }), "no stick, no walk: nothing to hold")
end)

case("engine: a clicky with a cast time holds too", function()
  local s, e, io = setup({ items = { { name = "Wand of Fire", kind = "item", target = "enemy" } } })
  local mob = fake.spawn({ id = 9, distance = 12 })
  local w = fake.world({ haters = { mob }, target = mob,
    items = { ["Wand of Fire"] = { slot = 23, cast_time = 1500, range = 200 } } })
  w.can_hold = true
  engine.tick(e, w, s, io)
  check(io.has("/useitem 23"), "clicks it")
  check(io.has("/stick pause"), "held for it")
end)

case("engine: a cast that never starts is let go after the grace; the setting off still lets go", function()
  local s, e, io = setup({ spells = { { name = "Nuke", target = "enemy" } } })
  local mob = fake.spawn({ id = 9, distance = 12 })
  local nuke = { gem = 1, ready = true, range = 200, cast_time = 2000 }
  local w = fake.world({ haters = { mob }, target = mob, spells = { Nuke = nuke } })
  w.can_hold = true
  engine.tick(e, w, s, io)
  check(io.has("/stick pause"), "held")
  nuke.ready = false
  io.clear()
  w.now = w.now + 500
  engine.tick(e, w, s, io)
  check(not io.has("/stick unpause"), "the cast may still show: held through the grace")
  s.general.still_to_cast = false
  w.now = w.now + 1500
  engine.tick(e, w, s, io)
  eq(count(io, "/stick unpause"), 1, "let go once, the setting off or not")
  eq(e.held, false, "no hold left")
end)

case("engine: a stick started mid-cast is held at once; a fight's /nav stop ends a walk's hold", function()
  -- The player casts with nothing of Auto Combat's moving; then a mob comes.
  local s, e, io = setup({})
  local mob = fake.spawn({ id = 9, distance = 40 })
  local w = fake.world({ haters = { mob }, target = mob })
  w.can_hold = true
  w.me.casting = true
  engine.tick(e, w, s, io)
  local stick_at, pause_at
  for k, l in ipairs(io.lines) do
    if l == "/stick id 9" then stick_at = k elseif l == "/stick pause" then pause_at = k end
  end
  check(stick_at and pause_at and stick_at < pause_at, "the stick, then held")

  -- Hunter walking to a mob, the player casting: held; the mob comes on, the fight stops the walk and sticks.
  local s2, e2, io2 = setup({ mode = "hunter" })
  local w2 = fake.world({})
  w2.can_hold = true
  e2.nav = "mob"
  w2.me.casting = true
  engine.tick(e2, w2, s2, io2)
  check(io2.has("/stick pause"), "the walk is held")
  io2.clear()
  local mob2 = fake.spawn({ id = 11, distance = 30 })
  w2.haters, w2.target, w2.target_id = { mob2 }, mob2, 11
  w2.now = w2.now + 200
  engine.tick(e2, w2, s2, io2)
  check(io2.has("/nav stop"), "the walk stops")
  check(io2.has("/stick id 11"), "the stick starts, not skipped for a stale hold")
  check(io2.has("/stick pause"), "and is held again for the cast")
  -- The cast over: let go.
  io2.clear()
  w2.me.casting = false
  w2.now = w2.now + 1500
  engine.tick(e2, w2, s2, io2)
  eq(count(io2, "/stick unpause"), 1, "let go")
end)

case("engine: the player's own cast holds the walk too; a pause ends the hold", function()
  local s, e, io = setup({ mode = "assist", assist = { follow = true } })
  local w = fake.world({})
  w.can_hold = true
  e.nav = "assist"
  w.me.casting = true
  engine.tick(e, w, s, io)
  check(io.has("/stick pause"), "held for the player's cast")
  io.clear()
  engine.pause(e, io)
  check(io.has("/nav stop"), "the walk stops")
  eq(e.held, false, "no hold left")
end)

local function bard_rows(given)
  given.spells = {
    { name = "Chant of Battle", target = "self", phase = "always", recast = 30 },
    { name = "Selo's Accelerando", target = "self", phase = "always" } }
  local s, e, io = setup(given)
  local spells = { ["Selo's Accelerando"] = { gem = 1, ready = true, range = 0, cast_time = 3000 },
    ["Chant of Battle"] = { gem = 2, ready = true, range = 0, cast_time = 3000 } }
  return s, e, io, fake.world({ spells = spells })
end

case("engine: a bard's Spells rows wait while a song repeats (the twist goes on); a singing bard does not sit", function()
  local s, e, io, w = bard_rows({ rest = { sit_mana = 50 } })
  singing(w, "Selo's Accelerando", 3000)
  w.me.mana = 10
  engine.tick(e, w, s, io)
  w.now = w.now + 3600
  singing(w, "Selo's Accelerando", 3000)
  engine.tick(e, w, s, io)
  check(not io.has("/cast 1") and not io.has("/cast 2"), "no /cast: it would stop the twist")
  check(not io.has("/sit"), "a bard singing does not sit")
end)

case("engine: with 'Let spell rows stop my song' a row stops the song, then casts; the stop is not a cast", function()
  local s, e, io, w = bard_rows({ general = { song_rows_stop = true } })
  singing(w, "Selo's Accelerando", 3000)
  engine.tick(e, w, s, io)
  w.now = w.now + 3600
  singing(w, "Selo's Accelerando", 3000)
  engine.tick(e, w, s, io)
  check(not io.has("/cast 1"), "not the song that repeats")
  eq(count(io, "/cast 2"), 1, "the click that stops the song")
  eq(e.last, "Stopped the song for Chant of Battle", "said so")
  -- The song stopped: the next tick casts for real, and only that counts (the recast starts now).
  w.me.casting, w.me.song, w.me.casting_name = false, nil, nil
  w.now = w.now + 100
  engine.tick(e, w, s, io)
  eq(count(io, "/cast 2"), 2, "cast")
  eq(e.last, "Cast Chant of Battle on Tester", "a real cast")
  w.now = w.now + 1000
  engine.tick(e, w, s, io)
  eq(count(io, "/cast 2"), 2, "the recast holds it: the stop did not burn it")
end)

case("engine: a bard's song: the client's bar decides when its own cast is over; a song sung again counts again", function()
  local s, e, io = setup({ mode = "hunter" })
  local mob = fake.spawn({ id = 20, x = 100, distance = 100 })
  local w = fake.world({ hunt = { mob }, spawns = { mob }, paths = { [20] = 120 } })
  local function bar(left)
    singing(w, "Selo's Accelerando", 3000)
    w.me.cast_left = left
  end
  bar(2000)
  engine.tick(e, w, s, io)
  w.now = w.now + 5000
  bar(100) -- a slow bar (no haste, or a lag): still its own cast, past the table's cast time
  engine.tick(e, w, s, io)
  eq(e.hunt, nil, "the bar still runs")
  w.now = w.now + 200
  bar(0)
  engine.tick(e, w, s, io)
  eq(e.hunt, nil, "the bar is done: the settle")
  w.now = w.now + 600
  bar(0)
  engine.tick(e, w, s, io)
  eq(e.hunt and e.hunt.id, 20, "the song repeats: Hunter goes on")
  -- Stopped and sung again between two ticks: the same name, a new bar.
  e.hunt = nil
  w.now = w.now + 100
  bar(2500)
  engine.tick(e, w, s, io)
  eq(e.hunt, nil, "its own cast again")
end)

case("engine: a bard's camp pull with a spell stops the song first; that is not a pull", function()
  local s, e, io = setup({ mode = "hunter", hunter = { style = "camp", pull_kind = "spell", pull_name = "Lute Slap",
    camp = { x = 0, y = 0, z = 0, zone = "testzone" } } })
  local mob = fake.spawn({ id = 20, name = "a bat", x = 50, distance = 50 })
  local w = fake.world({ hunt = { mob }, spawns = { mob }, paths = { [20] = 60 },
    spells = { ["Lute Slap"] = { gem = 3, ready = true, range = 200, cast_time = 1000 } } })
  w.zone = "testzone"
  engine.tick(e, w, s, io)
  eq(e.hunt and e.hunt.id, 20, "chose it")
  w.target, w.target_id = mob, 20
  singing(w, "Selo's Accelerando", 3000)
  e.song = { name = "selo's accelerando", seen = w.now - 5000, ended = w.now - 1000 }
  io.clear()
  engine.tick(e, w, s, io)
  check(io.has("/cast 3"), "the click that stops the song")
  check(not e.hunt.pulled, "not pulled")
  check(not io.has("/nav loc 0.0 0.0 0.0"), "not back to camp")
  -- Next tick, the song stopped: the real pull.
  w.me.casting, w.me.song, w.me.casting_name = false, nil, nil
  w.now = w.now + 100
  engine.tick(e, w, s, io)
  check(e.hunt.pulled, "pulled now")
end)

case("engine: a non-bard's cast still waits, however long it goes", function()
  local s, e, io = setup({ mode = "hunter" })
  local mob = fake.spawn({ id = 20, x = 100, distance = 100 })
  local w = fake.world({ hunt = { mob }, spawns = { mob }, paths = { [20] = 120 } })
  w.me.casting, w.me.casting_name, w.me.casting_ms = true, "Gate", 3000
  engine.tick(e, w, s, io)
  w.now = w.now + 60000
  engine.tick(e, w, s, io)
  eq(e.hunt, nil, "waits")
end)

case("engine: auto attack goes on by the 3D distance, so a mob far up a hill is not near", function()
  local function attacks(me, mob, no_my_z)
    local s, e, io = setup({})
    local w = fake.world({ me = me, haters = { mob }, target = mob })
    if no_my_z then w.me.z = nil end
    engine.tick(e, w, s, io)
    return io.has("/attack on")
  end
  -- Flat 10 away, 60 above: within MaxRangeTo + slack on the flat, far out of it in 3D.
  check(not attacks({ z = 0 }, fake.spawn({ id = 9, distance = 10, z = 60 })), "no attack on the hill")
  -- Flat 10 away, 5 above: near in 3D too.
  check(attacks({ z = 0 }, fake.spawn({ id = 9, distance = 10, z = 5 })), "attacks when near in 3D")
  -- Flat 20 away on the same floor: the edge of 14 + 10 still holds.
  check(attacks({ z = 100 }, fake.spawn({ id = 9, distance = 20, z = 100 })), "same floor, flat range")
  -- No height known for the player: the flat distance as before.
  check(attacks({}, fake.spawn({ id = 9, distance = 10, z = 60 }), true), "no player z: flat distance")
end)

case("engine: auto attack without a height for the target keeps the flat distance", function()
  local s, e, io = setup({})
  local mob = fake.spawn({ id = 9, distance = 10 })
  mob.z = nil
  engine.tick(e, fake.world({ me = { z = 60 }, haters = { mob }, target = mob }), s, io)
  check(io.has("/attack on"), "attacks on the flat distance")
  local far = fake.spawn({ id = 9, distance = 30 })
  far.z = nil
  local s2, e2, io2 = setup({})
  engine.tick(e2, fake.world({ me = { z = 60 }, haters = { far }, target = far }), s2, io2)
  check(not io2.has("/attack on"), "no attack past the flat range")
end)

-- ---------------------------------------------------------------- the reach watchdog (general.reposition)

local reach_ladder = require('lib.reach_ladder')
local watchdog = require('lib.reach')

local REACH_TICK_MS = 500      -- the tests tick the watchdog this often
local REACH_AFTER_MS = 4000    -- general.reposition_after (4 s) in ms
local REACH_GRACE_MS = 3000    -- the verdict judges nothing in a fight younger than this
local REACH_FIRST_MS = REACH_GRACE_MS + REACH_AFTER_MS -- the first action after the fight began
local REACH_LONG_MS = 60000

-- Ticks for `ms` more milliseconds, REACH_TICK_MS apart. `each(w)` runs before every tick when given.
local function run_for(e, w, s, io, ms, each)
  for _ = 1, ms // REACH_TICK_MS do
    w.now = w.now + REACH_TICK_MS
    if each then each(w) end
    engine.tick(e, w, s, io)
  end
end

-- Ticks until `done()` holds, at most `max_ms` more milliseconds; true when it held.
local function run_until(e, w, s, io, max_ms, done)
  for _ = 1, max_ms // REACH_TICK_MS do
    w.now = w.now + REACH_TICK_MS
    engine.tick(e, w, s, io)
    if done() then return true end
  end
  return false
end

local function sticks(io)
  local found = {}
  for _, l in ipairs(io.lines) do
    if l:find("^/stick") or l:find("^/nav") then found[#found + 1] = l end
  end
  return found
end

local function logged(e, text)
  for _, l in ipairs(e.log) do
    if l:find(text, 1, true) then return true end
  end
  return false
end

-- A fight on mob 9 with auto attack on; the first tick sticks. `mob` and `given` add to the defaults.
local function reach_fight(given, mob_opts, world_opts)
  given = given or {}
  given.general = given.general or { reposition = true }
  local s, e, io = setup(given)
  local o = { id = 9, name = "a gnoll", distance = 10 }
  for k, v in pairs(mob_opts or {}) do o[k] = v end
  local mob = fake.spawn(o)
  local wo = { haters = { mob }, target = mob, me = { combat = true } }
  for k, v in pairs(world_opts or {}) do wo[k] = v end
  local w = fake.world(wo)
  engine.tick(e, w, s, io)
  return s, e, io, w, mob
end

-- A mob out of reach (25 away: past its melee range), stepped in to, then hit: the closer stick is the fix.
local function reach_fixed()
  local s, e, io, w, mob = reach_fight(nil, { distance = 25, x = 25 })
  run_for(e, w, s, io, REACH_FIRST_MS)
  check(io.has("/stick id 9 3"), "stepped closer")
  w.reach = { known = true, swing = {}, told_far = {} }
  run_for(e, w, s, io, REACH_TICK_MS, function(x) x.reach.swing[9] = x.now end)
  eq(reach_ladder.fix(e.reach.ladder) and reach_ladder.fix(e.reach.ladder).distance, 3, "the closer stick is kept")
  io.clear()
  return s, e, io, w, mob
end

local function check_reach_clean(e, what)
  eq(reach_ladder.fix(e.reach.ladder), nil, what .. ": no kept fix")
  eq(e.reach.ladder.round, 0, what .. ": no round used")
  eq(e.reach.busy, false, what .. ": not repositioning")
end

case("engine: reposition off, a mob out of sight for a minute: no extra command", function()
  local s, e, io, w = reach_fight({ general = {} }, { los = false })
  check(io.has("/stick id 9"), "the normal stick")
  io.clear()
  run_for(e, w, s, io, REACH_LONG_MS)
  eq(#io.lines, 0, "nothing more: " .. table.concat(io.lines, ", "))
  check(not logged(e, "Cannot hit"), "no watchdog note")
end)

-- A self heal that fires on every tick it may, to see whether the rows run.
local REACH_HEAL = { { name = "Heal", target = "self", phase = "always",
  conditions = { { who = "me", what = "hp", op = "<", value = 50 } } } }
local REACH_HEAL_SPELLS = { Heal = { gem = 1, ready = true, range = 0, self_only = true } }

-- A mob round a corner (no sight), with the heal row; ticks until the watchdog's walk round has just been sent.
-- `given` adds to the settings; `idle` leaves the client's walk reported as not running.
local function reach_corner_walk(given, idle)
  given = given or {}
  given.general, given.spells = { reposition = true }, REACH_HEAL
  local s, e, io, w = reach_fight(given, { los = false },
    { me = { combat = true, hp = 30 }, spells = REACH_HEAL_SPELLS })
  io.clear()
  run_for(e, w, s, io, REACH_FIRST_MS - REACH_TICK_MS)
  check(io.has("/cast 1"), "the rows fire before the walk")
  io.clear()
  run_for(e, w, s, io, REACH_TICK_MS)
  eq(table.concat(sticks(io), ", "), "/nav id 9 distance=" .. reach_ladder.WALK_DISTANCE, "walks round first")
  w.nav_active = not idle
  io.clear()
  return s, e, io, w
end

case("engine: a stick gone while the watchdog's walk round runs: the walk is not fought with a face", function()
  local s, e, io, w = reach_corner_walk()
  w.stick = { active = false, target = 0 }
  run_for(e, w, s, io, REACH_TICK_MS * 3)
  check(e.reach.walk ~= nil and e.nav ~= nil, "the walk still runs")
  eq(count(io, "/face fast"), 0, "no face during the walk")
end)

case("engine: reposition, a mob round a corner: a walk round after the wait, the stick again, then the other side",
  function()
  local s, e, io, w = reach_fight(nil, { los = false })
  io.clear()
  run_for(e, w, s, io, REACH_FIRST_MS - REACH_TICK_MS)
  eq(#sticks(io), 0, "nothing before reposition_after")
  run_for(e, w, s, io, REACH_TICK_MS)
  eq(table.concat(sticks(io), ", "), "/nav id 9 distance=" .. reach_ladder.WALK_DISTANCE, "walks round first")
  check(logged(e, "Cannot hit a gnoll (not in sight): walking round over the mesh"), "says why: " .. e.last)
  eq(e.status, "Fighting a gnoll (repositioning)", "the status")

  s, e, io, w = reach_corner_walk()
  run_for(e, w, s, io, reach_ladder.WALK_MS - REACH_TICK_MS)
  eq(#sticks(io), 0, "the walk once, no stick while walking: " .. table.concat(sticks(io), ", "))
  check(not io.has("/cast 1"), "the rows wait while walking")
  eq(e.status, "Fighting a gnoll (repositioning)", "the status while walking")
  -- The client ends the walk: the stick again at the close distance, and the rows run on.
  w.nav_active = false
  run_for(e, w, s, io, REACH_TICK_MS)
  eq(table.concat(sticks(io), ", "), "/stick id 9 3", "the stick again on arrival")
  check(logged(e, "the walk is over, sticking again"), "says so: " .. e.last)
  io.clear()
  run_for(e, w, s, io, REACH_TICK_MS)
  check(io.has("/cast 1"), "the rows fire again")
  -- Still no sight: the other side after the retry gap, no step closer.
  io.clear()
  run_for(e, w, s, io, reach_ladder.RETRY_MS - REACH_TICK_MS)
  eq(table.concat(sticks(io), ", "), "/stick id 9 3 behind", "the other side")
  check(logged(e, "Cannot hit a gnoll (not in sight): trying the other side"), "says so: " .. e.last)
  -- Then it gives up: nothing moves any more, so no "(repositioning)".
  local gave_up = run_until(e, w, s, io, REACH_LONG_MS, function() return logged(e, "giving up for now") end)
  check(gave_up, "gives up after the last rung")
  eq(e.status, "Cannot reach a gnoll", "the status after giving up")
  eq(table.concat(io.said, ", "), "Auto Combat: Cannot reach a gnoll (not in sight)", "tells the player")
end)

case("engine: reposition, a walk round that runs out stops the walk and sticks again", function()
  local s, e, io, w = reach_corner_walk()
  run_for(e, w, s, io, reach_ladder.WALK_MS)
  eq(table.concat(sticks(io), ", "), "/nav stop, /stick id 9 3", "stops the walk and sticks")
  eq(e.nav, nil, "no walk of ours")
end)

case("engine: reposition, a walk round ends as soon as the player is within the close distance", function()
  local s, e, io, w = reach_corner_walk()
  w.haters[1].distance = reach_ladder.WALK_DISTANCE
  run_for(e, w, s, io, REACH_TICK_MS)
  eq(table.concat(sticks(io), ", "), "/nav stop, /stick id 9 3", "stops the walk and sticks")
end)

-- The client never reports the walk running (no path, or the snapshot lags): it counts as over this long after it was
-- sent (lib/reach.lua's WALK_START_MS).
local REACH_WALK_START_MS = watchdog.WALK_START_MS

case("engine: reposition, a walk round never seen running ends after its start allowance with one stick", function()
  local s, e, io, w = reach_corner_walk(nil, true)
  run_for(e, w, s, io, REACH_WALK_START_MS - REACH_TICK_MS)
  eq(#sticks(io), 0, "not over before the allowance: " .. table.concat(sticks(io), ", "))
  run_for(e, w, s, io, REACH_TICK_MS)
  eq(table.concat(sticks(io), ", "), "/stick id 9 3", "over at the allowance: the stick, no /nav stop")
  io.clear()
  run_for(e, w, s, io, reach_ladder.RETRY_MS - REACH_TICK_MS)
  eq(#sticks(io), 0, "no second stick: " .. table.concat(sticks(io), ", "))
end)

-- A walk round the ladder no longer drives (`change(s, w)`) stops at once and the rows run again.
local function check_walk_dropped(what, given, change)
  local s, e, io, w = reach_corner_walk(given)
  change(s, w)
  run_for(e, w, s, io, REACH_TICK_MS)
  check(io.has("/nav stop"), what .. ": the walk stops")
  eq(e.nav, nil, what .. ": no walk of ours")
  eq(e.reach.walk, nil, what .. ": the walk is forgotten")
  run_for(e, w, s, io, REACH_TICK_MS)
  check(io.has("/cast 1"), what .. ": the rows fire again")
end

case("engine: a walk round stops when stick or reposition goes off, pet hunt comes on or Manual goes partial", function()
  check_walk_dropped("stick off", nil, function(s) s.general.stick = false end)
  check_walk_dropped("Manual partial", nil, function(s) s.style = "partial" end)
  check_walk_dropped("reposition off", nil, function(s) s.general.reposition = false end)
  -- In sight and near: pet hunt has no walk of its own to make.
  check_walk_dropped("pet hunt on", { mode = "hunter" }, function(s, w)
    s.hunter.pet_hunt = true
    w.haters[1].los = true
  end)
  -- Out of sight: pet hunt takes the walk over at its own distance.
  local s, e, io, w = reach_corner_walk({ mode = "hunter" })
  s.hunter.pet_hunt = true
  run_for(e, w, s, io, REACH_TICK_MS)
  eq(table.concat(sticks(io), ", "), "/nav stop, /nav id 9 distance=10", "pet hunt walks on at 10")
  eq(e.reach.walk, nil, "the watchdog's walk is forgotten")
end)

case("engine: reposition, a mob far beyond stick range: the walk over the mesh comes first", function()
  local far = reach_ladder.FAR_WALK_DISTANCE + 10
  local s, e, io, w = reach_fight(nil, { distance = far, x = far })
  io.clear()
  run_for(e, w, s, io, REACH_FIRST_MS)
  eq(table.concat(sticks(io), ", "), "/nav id 9 distance=" .. reach_ladder.WALK_DISTANCE, "walks first")
  check(logged(e, "Cannot hit a gnoll (too far): walking round over the mesh"), "says so: " .. e.last)
end)

case("engine: a walk round ends on a new fight target, the mob's death, a pause and a profile switch", function()
  local function stopped(e, io, what)
    check(io.has("/nav stop"), what .. ": the walk stops")
    eq(e.nav, nil, what .. ": no walk of ours")
  end
  local other = fake.spawn({ id = 12, name = "a rat", distance = 10 })
  local s, e, io, w = reach_corner_walk()
  w.haters[#w.haters + 1] = other
  local spawn = w.spawn
  w.spawn = function(id) return id == other.id and other or spawn(id) end
  engine.force(e, 12, "a rat", io)
  w.target, w.target_id = other, 12
  run_for(e, w, s, io, REACH_TICK_MS)
  stopped(e, io, "new target")
  eq(e.reach.walk, nil, "new target: the walk is forgotten")
  check(io.has("/stick id 12"), "new target: the normal stick")

  -- A tick on another mob that only targets it, then back to the first (the other died): the old walk stays over.
  s, e, io, w = reach_corner_walk()
  local rat = fake.spawn({ id = 12, name = "a rat", distance = 10 })
  w.haters[#w.haters + 1] = rat
  local spawn2 = w.spawn
  w.spawn = function(id) return id == rat.id and rat or spawn2(id) end
  engine.force(e, 12, "a rat", io)
  run_for(e, w, s, io, REACH_TICK_MS)
  check(io.has("/target id 12"), "flip: targets the other")
  rat.dead = true
  w.haters = { w.haters[1] }
  io.clear()
  run_for(e, w, s, io, REACH_TICK_MS)
  check(not io.has("/nav id 9 distance=" .. reach_ladder.WALK_DISTANCE), "flip back: no walk again")
  check(io.has("/stick id 9"), "flip back: the stick")

  s, e, io, w = reach_corner_walk()
  w.haters[1].dead = true
  w.haters = {}
  run_for(e, w, s, io, REACH_TICK_MS)
  stopped(e, io, "death")

  s, e, io, w = reach_corner_walk()
  engine.pause(e, io, "test")
  stopped(e, io, "pause")
  eq(e.reach.walk, nil, "pause: the walk is forgotten")

  s, e, io, w = reach_corner_walk()
  engine.change_profile(e, io)
  stopped(e, io, "profile switch")
  eq(e.reach.walk, nil, "profile switch: the walk is forgotten")
  io.clear()
  run_for(e, w, s, io, REACH_TICK_MS)
  check(not io.has("/nav id 9 distance=" .. reach_ladder.WALK_DISTANCE), "profile switch: no walk again")
end)

-- A mob on the player, out of sight, MOB_SIDE east of the player (at 0, 0, 0) and within its melee reach: sunk into
-- the ground, say. Ticks until the watchdog's first action. `mob_opts` and `world_opts` add to it.
local REACH_MOB_SIDE = 10
local function reach_sunk(mob_opts, world_opts, given)
  given = given or {}
  given.general, given.spells = { reposition = true }, REACH_HEAL
  local o = { los = false, distance = REACH_MOB_SIDE, x = REACH_MOB_SIDE, y = 0, z = 0 }
  for k, v in pairs(mob_opts or {}) do o[k] = v end
  local wo = { me = { combat = true, hp = 30 }, spells = REACH_HEAL_SPELLS }
  for k, v in pairs(world_opts or {}) do wo[k] = v end
  local s, e, io, w = reach_fight(given, o, wo)
  io.clear()
  run_for(e, w, s, io, REACH_FIRST_MS)
  return s, e, io, w
end

-- The step back from the mob in reach_sunk: BACK_DISTANCE west of the player, on the far side from the mob.
local REACH_BACK_NAV = string.format("/nav locxyz %.1f 0.0 0.0", -reach_ladder.BACK_DISTANCE)

case("engine: reposition, a mob on the player in reach but out of sight: a step back, a wait, the stick again",
  function()
  local s, e, io, w = reach_sunk()
  eq(table.concat(sticks(io), ", "), REACH_BACK_NAV, "steps back away from the mob")
  check(logged(e, "Cannot hit a gnoll (not in sight): stepping back"), "says so: " .. e.last)
  eq(e.status, "Fighting a gnoll (repositioning)", "the status")
  -- The client walks it: the rows wait, and nothing is sent again.
  w.nav_active = true
  io.clear()
  run_for(e, w, s, io, 2 * REACH_TICK_MS)
  eq(#sticks(io), 0, "sent once: " .. table.concat(sticks(io), ", "))
  check(not io.has("/cast 1"), "the rows wait while stepping back")
  -- At the point: the mob gets RETRY_MS to follow, then the stick again.
  w.nav_active = false
  run_for(e, w, s, io, reach_ladder.RETRY_MS)
  eq(#sticks(io), 0, "no stick while the mob follows: " .. table.concat(sticks(io), ", "))
  check(not io.has("/cast 1"), "the rows wait for the mob too")
  run_for(e, w, s, io, REACH_TICK_MS)
  eq(table.concat(sticks(io), ", "), "/stick id 9 3", "the stick again")
  eq(e.nav, nil, "no walk of ours")
  io.clear()
  run_for(e, w, s, io, REACH_TICK_MS)
  check(io.has("/cast 1"), "the rows fire again")
end)

case("engine: reposition, ripostes on a mob out of sight do not count as hitting it", function()
  local s, e, io, w = reach_fight({ general = { reposition = true } },
    { los = false, distance = REACH_MOB_SIDE, x = REACH_MOB_SIDE },
    { reach = { known = true, swing = {}, told_far = {} } })
  io.clear()
  run_for(e, w, s, io, REACH_FIRST_MS, function(x) x.reach.swing[9] = x.now end)
  eq(table.concat(sticks(io), ", "), REACH_BACK_NAV, "steps back all the same")
end)

case("engine: a retreat stops on arrival or timeout before waiting for the mob", function()
  for _, arrived in ipairs({ false, true }) do
    local s, e, io, w = reach_sunk()
    w.nav_active = true
    io.clear()
    if arrived then
      w.me.x = -reach_ladder.BACK_DISTANCE
    else
      run_for(e, w, s, io, reach_ladder.WALK_MS - REACH_TICK_MS)
      eq(#sticks(io), 0, "keeps walking until the deadline")
    end
    run_for(e, w, s, io, REACH_TICK_MS)
    eq(table.concat(sticks(io), ", "), "/nav stop", "stop before waiting")
    eq(e.nav, nil, "no active navigation during the wait")
    io.clear()
    run_for(e, w, s, io, reach_ladder.RETRY_MS - REACH_TICK_MS)
    eq(#sticks(io), 0, "no restart during the wait")
    check(not io.has("/cast 1"), "rows still wait")
    run_for(e, w, s, io, REACH_TICK_MS)
    eq(table.concat(sticks(io), ", "), "/stick id 9 3", "stick once without stopping another walk")
  end
end)

case("engine: Manual partial cancels a follow wait without resuming or stopping navigation", function()
  local s, e, io, w = reach_sunk()
  w.nav_active = true
  w.me.x = -reach_ladder.BACK_DISTANCE
  run_for(e, w, s, io, REACH_TICK_MS)
  check(io.has("/nav stop"), "retreat ended")
  io.clear()
  s.style = "partial"
  run_for(e, w, s, io, reach_ladder.RETRY_MS + REACH_TICK_MS)
  eq(e.reach.walk, nil, "wait discarded")
  eq(#sticks(io), 0, "no delayed stick or extra navigation command")
  check(io.has("/cast 1"), "rows resume after cancellation")
end)

case("engine: sight returns during a re-stick, so no retreat for silent swings or too far", function()
  for _, far in ipairs({ false, true }) do
    local s, e, io, w = reach_sunk(nil, { stick = { active = false, target = 0 } })
    check(io.has("/stick id 9"), "the lost stick was tried first")
    io.clear()
    w.target.los = true
    w.stick = { active = true, target = 9 }
    w.reach = { known = true, swing = {}, told_far = {} }
    run_for(e, w, s, io, reach_ladder.RETRY_MS, function(x)
      if far then x.reach.told_far[9] = x.now end
    end)
    eq(table.concat(sticks(io), ", "), "/stick id 9 3", "steps closer for the current reason")
    eq(e.reach.ladder.round, 1, "same round")
  end
end)

case("engine: reposition, no step back for a mob not on the player, out of reach, on one spot, rooted or in Assist",
  function()
  local walk_round = "/nav id 9 distance=" .. reach_ladder.WALK_DISTANCE
  local function first(mob_opts, world_opts, given)
    local _, _, io = reach_sunk(mob_opts, world_opts, given)
    return table.concat(sticks(io), ", ")
  end
  -- Not on the player: the mob forced, the player's target, with nothing on the extended target list.
  local s, e, io, w = reach_fight({ general = { reposition = true } },
    { los = false, distance = REACH_MOB_SIDE, x = REACH_MOB_SIDE }, { haters = {} })
  engine.force(e, 9, "a gnoll", io)
  io.clear()
  check(run_until(e, w, s, io, REACH_LONG_MS, function() return io.has(walk_round) end), "not on the player: walks")
  check(not table.concat(sticks(io), ", "):find("locxyz"), "not on the player: no step back")
  local reach_verdict = require('lib.reach_verdict')
  local far = reach_verdict.MIN_MELEE_RANGE + reach_verdict.RANGE_PAD + 1
  eq(first({ distance = far, x = far }), walk_round, "beyond its reach: the walk round")
  eq(first({ x = 0 }), walk_round, "on the player's spot: the walk round")
  eq(first({ rooted = true }), walk_round, "rooted, it cannot follow: the walk round")
  eq(first({ rooted = false }), REACH_BACK_NAV, "known not rooted: the step back")
  local tank = fake.spawn({ id = 3, name = "Tank", npc = false })
  eq(first({ hp = 40 }, { assist = tank }, { mode = "assist" }), walk_round, "Assist: the walk round")
end)

case("engine: a step back stops on a pause, a mode change and the mob's death", function()
  local function stopped(e, io, what)
    check(io.has("/nav stop"), what .. ": the walk stops")
    eq(e.nav, nil, what .. ": no walk of ours")
    eq(e.reach.walk, nil, what .. ": the walk is forgotten")
  end
  local s, e, io, w = reach_sunk()
  io.clear()
  engine.pause(e, io, "test")
  stopped(e, io, "pause")

  s, e, io, w = reach_sunk()
  io.clear()
  s.style = "partial"
  s.mode = "manual"
  run_for(e, w, s, io, REACH_TICK_MS)
  stopped(e, io, "Manual partial")

  s, e, io, w = reach_sunk()
  io.clear()
  w.haters[1].dead = true
  w.haters = {}
  run_for(e, w, s, io, REACH_TICK_MS)
  stopped(e, io, "death")
end)

case("engine: reposition sticks again once when its stick is gone, with the kept placement", function()
  local s, e, io, w = reach_fixed()
  w.stick = { active = false, target = 0 }
  local acted = run_until(e, w, s, io, REACH_LONG_MS, function() return #sticks(io) > 0 end)
  check(acted, "acts once the swings stop")
  eq(table.concat(sticks(io), ", "), "/stick id 9 3", "the stick again, at the kept placement")
  check(logged(e, "Cannot hit a gnoll (too far): sticking again"), "says so: " .. e.last)
  io.clear()
  run_for(e, w, s, io, reach_ladder.RETRY_MS - REACH_TICK_MS)
  eq(#sticks(io), 0, "not again within the retry gap")
end)

case("engine: reposition waits while the player moves by hand, and starts its clock over after", function()
  local s, e, io, w = reach_fight(nil, { los = false }, { stick = { active = false, target = 0 } })
  w.me.moving = true
  io.clear()
  run_for(e, w, s, io, REACH_LONG_MS)
  eq(#sticks(io), 0, "no action while the player moves: " .. table.concat(sticks(io), ", "))
  w.me.moving = false
  run_for(e, w, s, io, REACH_AFTER_MS - REACH_TICK_MS)
  eq(#sticks(io), 0, "the full wait again after the player stops")
  run_for(e, w, s, io, REACH_TICK_MS)
  eq(table.concat(sticks(io), ", "), "/stick id 9", "then sticks again")
end)

case("engine: reposition counts a stick the client does not report on as its own, so moving is not by hand", function()
  local s, e, io, w = reach_fight(nil, { los = false }, { stick = { target = 9 } })
  check(e.stick_id ~= 0, "our stick was sent")
  w.me.moving = true
  io.clear()
  run_for(e, w, s, io, REACH_FIRST_MS)
  eq(table.concat(sticks(io), ", "), "/nav id 9 distance=" .. reach_ladder.WALK_DISTANCE,
    "acts while moving with the stick")
end)

case("engine: reposition is bounded on a flapping mob; a forced mob gets the ladder and is never dropped", function()
  local other = fake.spawn({ id = 12, name = "a rat" })
  local s, e, io, w = reach_fight(nil, { distance = 25, x = 25 },
    { stick = { active = true, target = 0 } })
  w.haters[#w.haters + 1] = other
  engine.force(e, 9, "a gnoll", io)
  w.reach = { known = true, swing = {}, told_far = {} }
  io.clear()
  local FLAP_MS, SWING_MS = 20000, 2000 -- a swing lands for 2 s out of every 20 s
  local FLAP_RUN_MS = 5 * 60 * 1000       -- five minutes of fighting
  local dropped = false
  run_for(e, w, s, io, FLAP_RUN_MS, function(x)
    if x.now % FLAP_MS < SWING_MS then x.reach.swing[9] = x.now end
    if e.fight_id ~= 9 then dropped = true end
  end)
  check(not dropped, "the forced mob is never dropped")
  eq(e.fight_id, 9, "still fighting it")
  check(io.has("/stick id 9 3"), "the forced mob gets the ladder")
  -- Per round: a re-stick may come before each of the 3 rungs and before the give-up, one line per rung, and the
  -- walk's end may stop the walk and stick again; the give-up sends nothing.
  local RUNGS, WALK_END_LINES = 3, 2
  local bound = reach_ladder.MAX_ROUNDS * (2 * RUNGS + 1 + WALK_END_LINES)
  check(#sticks(io) <= bound, string.format("at most %d stick lines, got %d", bound, #sticks(io)))
  io.clear()
  run_for(e, w, s, io, REACH_LONG_MS, function(x)
    if x.now % FLAP_MS < SWING_MS then x.reach.swing[9] = x.now end
  end)
  eq(#sticks(io), 0, "silent once the rounds are used up")
end)

case("engine: reposition, a mob too far that stays out of reach: closer, then the other side", function()
  local s, e, io, w = reach_fight(nil, { distance = 25, x = 25 })
  run_for(e, w, s, io, REACH_FIRST_MS)
  check(io.has("/stick id 9 3"), "closer")
  io.clear()
  run_for(e, w, s, io, reach_ladder.RETRY_MS)
  eq(table.concat(sticks(io), ", "), "/stick id 9 3 behind", "the other side")
  check(logged(e, "Cannot hit a gnoll (too far): trying the other side"), "says so: " .. e.last)
end)

-- A mob high up a steep hill: close on the flat, but the 3D distance is past the attack range, so a fight that starts
-- with auto attack off does not turn it on by itself.
local REACH_HILL = { distance = 10, x = 10, z = 30 }

case("engine: reposition, a cold start on a steep hill: closer after the wait, then auto attack goes on", function()
  local s, e, io, w = reach_fight(nil, REACH_HILL, { me = { combat = false } })
  check(not io.has("/attack on"), "no auto attack out of the attack range")
  io.clear()
  run_for(e, w, s, io, REACH_FIRST_MS - REACH_TICK_MS)
  eq(#sticks(io), 0, "nothing before reposition_after")
  check(not io.has("/attack on"), "still no auto attack")
  run_for(e, w, s, io, REACH_TICK_MS)
  eq(table.concat(sticks(io), ", "), "/stick id 9 3", "steps closer")
  check(logged(e, "Cannot hit a gnoll (too far above or below): moving closer"), "says why: " .. e.last)
  io.clear()
  run_for(e, w, s, io, REACH_TICK_MS)
  check(io.has("/attack on"), "auto attack while repositioning")
  -- The swings land: the closer stick is the fix, and it keeps auto attack allowed after the repositioning.
  w.me.combat = true
  w.reach = { known = true, swing = {}, told_far = {} }
  run_for(e, w, s, io, REACH_TICK_MS, function(x) x.reach.swing[9] = x.now end)
  eq(reach_ladder.fix(e.reach.ladder) and reach_ladder.fix(e.reach.ladder).distance, 3, "the closer stick is kept")
  eq(e.reach.busy, false, "no longer repositioning")
  w.me.combat = false
  io.clear()
  run_for(e, w, s, io, REACH_TICK_MS, function(x) x.reach.swing[9] = x.now end)
  check(io.has("/attack on"), "auto attack again with the fix")
end)

case("engine: reposition, a cold start far beyond stick range: the walk first, with auto attack", function()
  local far = reach_ladder.FAR_WALK_DISTANCE + 10
  local s, e, io, w = reach_fight(nil, { distance = far, x = far }, { me = { combat = false } })
  io.clear()
  run_for(e, w, s, io, REACH_FIRST_MS)
  eq(table.concat(sticks(io), ", "), "/nav id 9 distance=" .. reach_ladder.WALK_DISTANCE, "walks first")
  check(not io.has("/attack on"), "no auto attack before the walk")
  io.clear()
  run_for(e, w, s, io, REACH_TICK_MS)
  check(io.has("/attack on"), "auto attack while walking up")
end)

case("engine: reposition off, a cold start on a steep hill: no auto attack and no watchdog", function()
  local s, e, io, w = reach_fight({ general = {} }, REACH_HILL, { me = { combat = false } })
  run_for(e, w, s, io, REACH_LONG_MS)
  check(not io.has("/attack on"), "no auto attack out of the attack range")
  eq(table.concat(sticks(io), ", "), "/stick id 9", "only the normal stick")
  check(not logged(e, "Cannot hit"), "no watchdog note")
end)

case("engine: reposition, a swing after the closer stick ends it and keeps that stick for the mob", function()
  local s, e, io, w = reach_fixed()
  run_for(e, w, s, io, reach_ladder.RETRY_MS * 2, function(x) x.reach.swing[9] = x.now end)
  eq(#sticks(io), 0, "no further command")
  eq(e.status, "Fighting a gnoll", "no longer repositioning")
  -- The engine sends its stick again (as after it lost it): the kept one, not the setting's.
  e.stick_id = 0
  run_for(e, w, s, io, REACH_TICK_MS, function(x) x.reach.swing[9] = x.now end)
  eq(table.concat(sticks(io), ", "), "/stick id 9 3", "the kept stick")
end)

case("engine: reposition never moves the player in Manual partial", function()
  local s, e, io, w = reach_fight({ style = "partial", general = { reposition = true } }, { los = false })
  run_for(e, w, s, io, REACH_LONG_MS)
  eq(#sticks(io), 0, "no stick and no walk: " .. table.concat(sticks(io), ", "))
  check(not logged(e, "Cannot hit"), "no watchdog note")
end)

case("engine: reposition leaves pet hunt to its own approach", function()
  local s, e, io, w = reach_fight({ mode = "hunter", hunter = { pet_hunt = true }, general = { reposition = true } },
    { distance = 25, x = 25 })
  run_for(e, w, s, io, REACH_LONG_MS)
  eq(#sticks(io), 0, "no watchdog command: " .. table.concat(sticks(io), ", "))
  check(not logged(e, "Cannot hit"), "no watchdog note")
end)

case("engine: reposition in Assist steps closer but never tries the other side", function()
  local assist = fake.spawn({ id = 2, name = "Tank", npc = false, pc = true })
  local s, e, io, w = reach_fight({ mode = "assist", general = { reposition = true } },
    { distance = 25, x = 25, hp = 50 }, { assist = assist })
  eq(e.fight_id, 9, "fighting the assist's mob")
  run_for(e, w, s, io, REACH_LONG_MS)
  check(io.has("/stick id 9 3"), "closer")
  for _, l in ipairs(sticks(io)) do check(not l:find("behind", 1, true), "no other side: " .. l) end
end)

case("engine: pause, a profile switch and the mob's death start the watchdog over", function()
  local s, e, io = reach_fixed()
  engine.pause(e, io, "test")
  check_reach_clean(e, "pause")
  eq(e.reach.id, 0, "pause: no mob")

  local s3, e3, io3, w3 = reach_fixed()
  engine.change_profile(e3, io3)
  check_reach_clean(e3, "profile switch")
  io3.clear()
  w3.now = w3.now + REACH_TICK_MS
  engine.tick(e3, w3, s3, io3)
  check(io3.has("/stick id 9"), "profile switch: the setting's stick again, not the old fix")
  check(not io3.has("/stick id 9 3"), "profile switch: not the old fix")

  local s4, e4, io4, w4, mob4 = reach_fixed()
  mob4.dead = true
  w4.haters = {}
  w4.now = w4.now + REACH_TICK_MS
  engine.tick(e4, w4, s4, io4)
  check_reach_clean(e4, "death")
  eq(e4.reach.id, 0, "death: no mob")
end)

case("engine: reposition sends nothing while the stick is held for a cast", function()
  local s, e, io, w = reach_fight(nil, { distance = 25, x = 25 })
  io.clear()
  -- A hold that does not end within the run (release waits until the hold is old enough).
  e.held, e.held_at = true, w.now + REACH_LONG_MS
  run_for(e, w, s, io, REACH_LONG_MS)
  eq(#sticks(io), 0, "no watchdog stick while held: " .. table.concat(sticks(io), ", "))
  check(not logged(e, "Cannot hit"), "no watchdog note")
end)

-- engine.lua: a hold for a cast stays at least this long.
local HOLD_GRACE_MS = 1500

case("engine: a walk round held for a cast goes on after the cast; the rows wait for the walk's end", function()
  local s, e, io, w = reach_corner_walk()
  w.can_hold = true
  w.me.casting = true
  run_for(e, w, s, io, REACH_TICK_MS)
  check(io.has("/stick pause"), "the walk is held for the cast")
  -- While held, the client reads the walk as stopped; it still does on the tick the hold is let go.
  w.nav_active = false
  run_for(e, w, s, io, HOLD_GRACE_MS)
  w.me.casting = false
  io.clear()
  run_for(e, w, s, io, REACH_TICK_MS)
  check(io.has("/stick unpause"), "let go after the cast")
  check(not io.has("/stick id 9 3") and not io.has("/nav stop"), "no early end of the walk: "
    .. table.concat(sticks(io), ", "))
  check(not logged(e, "the walk is over"), "the walk is not over")
  check(watchdog.walks_to(e.reach, 9), "still walking round")
  -- The walk runs again: the rows keep waiting.
  w.nav_active = true
  io.clear()
  run_for(e, w, s, io, REACH_TICK_MS * 5)
  eq(#sticks(io), 0, "walking on: " .. table.concat(sticks(io), ", "))
  check(not io.has("/cast 1"), "the rows wait while walking")
  -- The client ends the walk: the stick again, then the rows.
  w.nav_active = false
  run_for(e, w, s, io, REACH_TICK_MS)
  eq(table.concat(sticks(io), ", "), "/stick id 9 3", "the stick again on arrival")
  io.clear()
  run_for(e, w, s, io, REACH_TICK_MS)
  check(io.has("/cast 1"), "the rows fire again")
end)

case("engine: pet hunt's walk-up sends what it did without the watchdog", function()
  -- Another walk of ours (to camp) is stopped first; a walk of ours to the mob already (the pull's) goes on.
  local s, e, io = setup({ mode = "hunter", hunter = { pet_hunt = true } })
  local mob = fake.spawn({ id = 9, name = "a gnoll", distance = 200 })
  local w = fake.world({ haters = { mob }, target = mob, me = { combat = true } })
  e.nav = "camp"
  engine.tick(e, w, s, io)
  eq(table.concat(sticks(io), ", "), "/nav stop, /nav id 9 distance=10", "stop, then the walk-up")
  eq(e.stick_id, 0, "no stick")
  local s2, e2, io2 = setup({ mode = "hunter", hunter = { pet_hunt = true } })
  e2.nav, e2.nav_mob = "mob", 9
  engine.tick(e2, w, s2, io2)
  eq(#sticks(io2), 0, "the pull's walk goes on: " .. table.concat(sticks(io2), ", "))
end)

-- ---------------------------------------------------------------- the reach watchdog gives up

local UNREACHABLE_MS = watchdog.UNREACHABLE_MS -- how long a mob given up on is left while others are on the player
local REACH_GIVE_UP_MS = 3 * REACH_LONG_MS -- room for every round the ladder has

local function gave_up(e, w, s, io)
  return run_until(e, w, s, io, REACH_LONG_MS, function() return logged(e, "giving up for now") end)
end

-- Mob 9 round a corner (no sight, the lowest health, so fought first) and mob 12 in sight, both on the player.
local function reach_two(given)
  local s, e, io, w, mob = reach_fight(given, { los = false, hp = 40 })
  local rat = fake.spawn({ id = 12, name = "a rat", distance = 10, hp = 90 })
  w.haters[#w.haters + 1] = rat
  local spawn = w.spawn
  w.spawn = function(id) return id == rat.id and rat or spawn(id) end
  eq(e.fight_id, 9, "fights the gnoll first")
  return s, e, io, w, mob, rat
end

case("engine: reposition gives up with another mob on the player: that one next, the first again after", function()
  local s, e, io, w, mob, rat = reach_two()
  check(gave_up(e, w, s, io), "gives up")
  eq(table.concat(io.said, ", "), "Auto Combat: Cannot reach a gnoll (not in sight)", "tells the player once")
  check(e.reach.unreachable[9], "the gnoll is left for now")
  run_for(e, w, s, io, REACH_TICK_MS)
  eq(e.fight_id, 12, "fights the rat next")
  check(io.has("/target id 12"), "targets the rat")
  -- The rat dies: the gnoll is the only one left and is fought again, the mark or not.
  rat.dead = true
  w.haters = { mob }
  run_for(e, w, s, io, REACH_TICK_MS)
  eq(e.fight_id, 9, "the gnoll again once the rat is dead")

  -- The mark runs out: the gnoll can be chosen again while the rat lives (mezzed: the rat is not kept).
  s, e, io, w, mob, rat = reach_two()
  check(gave_up(e, w, s, io), "gives up (2)")
  run_for(e, w, s, io, REACH_TICK_MS)
  eq(e.fight_id, 12, "fights the rat (2)")
  rat.mezzed = true
  run_for(e, w, s, io, REACH_TICK_MS)
  eq(e.fight_id, 12, "a mezzed rat still beats the gnoll left for now")
  run_for(e, w, s, io, UNREACHABLE_MS)
  eq(e.reach.unreachable[9], nil, "the mark is over")
  eq(e.fight_id, 9, "the gnoll is chosen again")
  eq(#io.said, 1, "told once per mob, not again on its new fight")
end)

-- The client takes the last /target the engine sent, as the fake world does not.
local function follow_target(w, io)
  for i = #io.lines, 1, -1 do
    local id = tonumber(io.lines[i]:match("^/target id (%d+)$"))
    if id then
      w.target, w.target_id = w.spawn(id), id
      return
    end
  end
end

-- Ticks until the watchdog gives up on the fight target, the client following each /target; true when it did.
local function gave_up_following(e, w, s, io)
  e.log = {}
  for _ = 1, REACH_LONG_MS // REACH_TICK_MS do
    w.now = w.now + REACH_TICK_MS
    follow_target(w, io)
    engine.tick(e, w, s, io)
    if logged(e, "giving up for now") then return true end
  end
  return false
end

-- At most this many /target lines per UNREACHABLE_MS while every mob on the player is out of reach: one when a mark
-- runs out and the other mob may be chosen again.
local REACH_TARGETS_PER_MARK = 1

case("engine: reposition gives up on two mobs on the player: it stays on one, no bounce between them", function()
  local s, e, io, w, _, rat = reach_two()
  rat.los = false
  check(gave_up_following(e, w, s, io), "gives up on the gnoll")
  check(e.reach.unreachable[9], "the gnoll is left for now")
  check(gave_up_following(e, w, s, io), "gives up on the rat")
  eq(e.fight_id, 12, "fought the rat")
  eq(e.reach.unreachable[12], nil, "the rat is kept: the only mob not left")
  io.clear()
  local targets, strayed = 0, false
  for _ = 1, REACH_LONG_MS // REACH_TICK_MS do
    w.now = w.now + REACH_TICK_MS
    follow_target(w, io)
    local before = #io.lines
    engine.tick(e, w, s, io)
    for i = before + 1, #io.lines do
      if io.lines[i]:find("^/target") then targets = targets + 1 end
    end
    strayed = strayed or not (e.fight_id == 9 or e.fight_id == 12)
  end
  check(not strayed, "fights one of them throughout")
  local bound = REACH_TARGETS_PER_MARK * (REACH_LONG_MS // UNREACHABLE_MS + 1)
  check(targets <= bound, string.format("at most %d /target lines, got %d", bound, targets))
end)

case("engine: reposition gives up on the only mob: fights on, says it once, stops moving after its rounds", function()
  local s, e, io, w = reach_fight(nil, { los = false })
  check(gave_up(e, w, s, io), "gives up")
  eq(e.fight_id, 9, "still fights it")
  eq(next(e.reach.unreachable), nil, "not left: nothing else to fight")
  eq(e.status, "Cannot reach a gnoll", "the status")
  run_for(e, w, s, io, REACH_GIVE_UP_MS)
  eq(e.reach.ladder.state, "done", "every round used")
  eq(#io.said, 1, "said once over all the rounds")
  eq(e.running, true, "never pauses by itself")
  io.clear()
  run_for(e, w, s, io, REACH_LONG_MS)
  eq(#sticks(io), 0, "no more movement: " .. table.concat(sticks(io), ", "))
  eq(e.status, "Cannot reach a gnoll", "the status stays")
end)

case("engine: reposition gives up in Hunter on the mob it walked to: skipped, engage cleared", function()
  local s, e, io = setup({ mode = "hunter", general = { reposition = true } })
  local mob = fake.spawn({ id = 9, name = "a gnoll", distance = 10, los = false })
  local w = fake.world({ haters = {}, target = mob, me = { combat = true } })
  e.engage_id = 9
  engine.tick(e, w, s, io)
  eq(e.fight_id, 9, "fights the mob it walked to")
  check(gave_up(e, w, s, io), "gives up")
  eq(e.engage_id, 0, "engage cleared")
  check(e.skip[9] and e.skip[9] > w.now, "skipped for now")
  eq(next(e.reach.unreachable), nil, "not marked unreachable")
  run_for(e, w, s, io, REACH_TICK_MS)
  eq(e.fight_id, 0, "no longer fought")
end)

case("engine: reposition never drops a forced mob or Assist's mob", function()
  local s, e, io, w = reach_two()
  engine.force(e, 9, "a gnoll", io)
  check(gave_up(e, w, s, io), "forced: gives up")
  eq(e.status, "Cannot reach a gnoll", "forced: the status")
  run_for(e, w, s, io, REACH_LONG_MS)
  eq(e.fight_id, 9, "forced: still the gnoll")
  eq(next(e.reach.unreachable), nil, "forced: not left")

  local assist = fake.spawn({ id = 3, name = "Tank", npc = false })
  s, e, io, w = reach_fight({ mode = "assist" }, { los = false, hp = 40 }, { assist = assist })
  local rat = fake.spawn({ id = 12, name = "a rat", distance = 10, hp = 20 })
  w.haters[#w.haters + 1] = rat
  eq(e.fight_id, 9, "assist: fights the gnoll")
  check(gave_up(e, w, s, io), "assist: gives up")
  run_for(e, w, s, io, REACH_LONG_MS)
  eq(e.fight_id, 9, "assist: still the gnoll")
  eq(next(e.reach.unreachable), nil, "assist: not left")
end)

case("engine: Manual partial never moves; the status says why it cannot hit", function()
  local s, e, io, w = reach_fight({ style = "partial" }, { los = false })
  io.clear()
  run_for(e, w, s, io, REACH_LONG_MS)
  eq(#sticks(io), 0, "no stick, no walk: " .. table.concat(sticks(io), ", "))
  eq(e.status, "Fighting a gnoll (not in sight)", "the status")
end)

case("engine: the unreachable marks go on a pause, a zone, a profile switch and the mob's death", function()
  local function marked()
    local s, e, io, w, _, rat = reach_two()
    check(gave_up(e, w, s, io), "gives up")
    check(e.reach.unreachable[9] and e.reach.told[9], "marked and told")
    return s, e, io, w, rat
  end
  local s, e, io, w = marked()
  engine.pause(e, io, "test")
  eq(next(e.reach.unreachable), nil, "pause: no marks")
  eq(next(e.reach.told), nil, "pause: nothing told")

  s, e, io, w = marked()
  w.zone = "otherzone"
  run_for(e, w, s, io, REACH_TICK_MS)
  eq(next(e.reach.unreachable), nil, "zone: no marks")

  s, e, io, w = marked()
  engine.change_profile(e, io)
  eq(next(e.reach.unreachable), nil, "profile switch: no marks")
  eq(next(e.reach.told), nil, "profile switch: nothing told")

  s, e, io, w = marked()
  w.haters[1].dead = true
  run_for(e, w, s, io, REACH_TICK_MS)
  eq(next(e.reach.unreachable), nil, "death: the mark is dropped")
  eq(next(e.reach.told), nil, "death: the told mark is dropped")

  eq(next(engine.new().reach.unreachable), nil, "a new engine starts clean")
end)

case("engine: a zone change forgets the watchdog's state and marks, and stops its walk", function()
  local s, e, io, w = reach_corner_walk()
  -- Marks on a mob that is alive (they would stay in the old zone until their time is up).
  e.reach.unreachable[9], e.reach.told[9] = w.now + UNREACHABLE_MS, true
  w.zone = "otherzone"
  run_for(e, w, s, io, REACH_TICK_MS)
  check(io.has("/nav stop"), "the walk round stops")
  eq(e.nav, nil, "no walk of ours")
  eq(e.reach.walk, nil, "the walk is forgotten")
  eq(e.reach.ladder.round, 0, "the ladder starts over")
  eq(next(e.reach.unreachable), nil, "no marks")
  eq(next(e.reach.told), nil, "nothing told")
  eq(e.reach.since, w.now, "the mob is watched afresh from the new zone")
end)

-- ---------------------------------------------------------------- the player's stance

local STANCE_TICK_MS = 100     -- the normal tick
local STANCE_RETRY_MS = 1000   -- ATTACK_RETRY_MS and STAND_RETRY_MS in lib/engine.lua
local STANCE_LONG_MS = 3000

local function count(io, line)
  local n = 0
  for _, l in ipairs(io.lines) do if l == line then n = n + 1 end end
  return n
end

-- A fight on mob 9 in melee range with auto attack off and the player as `me` says; ticks for `ms` (the first tick at
-- once) with auto attack staying off, as the client keeps it while the player is not standing.
local function stance_fight(me, ms, given)
  local s, e, io = setup(given or {})
  local mob = fake.spawn({ id = 9, name = "a gnoll", distance = 10 })
  local w = fake.world({ haters = { mob }, target = mob, me = me })
  engine.tick(e, w, s, io)
  for _ = 1, (ms or 0) // STANCE_TICK_MS - 1 do
    w.now = w.now + STANCE_TICK_MS
    engine.tick(e, w, s, io)
  end
  return s, e, io, w
end

case("engine: ducking, no auto attack; /stand at once and again only after the retry gap", function()
  local _, e, io = stance_fight({ standing = false, ducking = true }, STANCE_LONG_MS)
  eq(count(io, "/attack on"), 0, "no /attack on while not standing")
  eq(io.lines[1], "/stand", "/stand at once, the first thing")
  eq(count(io, "/stand"), STANCE_LONG_MS // STANCE_RETRY_MS, "/stand once per retry gap")
  eq(e.status, "Fighting a gnoll (not standing)", "the status says why")
end)

case("engine: sitting in a fight, /stand once per retry gap", function()
  local _, _, io = stance_fight({ standing = false, sitting = true }, STANCE_RETRY_MS)
  eq(count(io, "/stand"), 1, "one /stand within the gap")
  eq(count(io, "/attack on"), 0, "no /attack on while sitting")
end)

case("engine: feigning, stunned or not standing for another reason: no /stand and no /attack on", function()
  for what, me in pairs({ feigned = { standing = false, feigned = true },
      stunned = { standing = false, ducking = true, stunned = true },
      looting = { standing = false, stand_state = 105 },
      ["feigned, standing unknown"] = { feigned = true } }) do
    local _, e, io = stance_fight(me, STANCE_LONG_MS)
    eq(count(io, "/stand"), 0, what .. ": no /stand")
    eq(count(io, "/attack on"), 0, what .. ": no /attack on")
    eq(e.status, "Fighting a gnoll (not standing)", what .. ": status")
  end
end)

case("engine: a feign that broke and left the player standing: /attack on at once", function()
  local s, e, io, w = stance_fight({ standing = false, feigned = true }, STANCE_LONG_MS)
  io.clear()
  w.me.standing, w.me.feigned = true, false
  w.now = w.now + STANCE_TICK_MS
  engine.tick(e, w, s, io)
  check(io.has("/attack on"), "attacks at once")
  check(not io.has("/stand"), "no /stand needed")
end)

case("engine: standing unknown and auto attack refused: /attack on at once, then once per retry gap", function()
  local _, _, io = stance_fight({}, STANCE_LONG_MS)
  eq(io.lines[2], "/attack on", "the first /attack on at once")
  eq(count(io, "/attack on"), STANCE_LONG_MS // STANCE_RETRY_MS, "once per retry gap, not every tick")
  eq(count(io, "/stand"), 0, "no /stand")
end)

case("engine: Auto Combat's own /attack off lets the next /attack on go at once", function()
  local s, e, io, w = stance_fight({ standing = true }, STANCE_TICK_MS)
  check(io.has("/attack on"), "attacks")
  -- The mob dies and nothing is left on the player: attack off.
  w.me.combat = true
  w.haters, w.target, w.target_id = {}, nil, 0
  w.now = w.now + STANCE_TICK_MS
  engine.tick(e, w, s, io)
  check(io.has("/attack off"), "attack off after the fight")
  io.clear()
  local mob = fake.spawn({ id = 10, name = "an orc", distance = 10 })
  local w2 = fake.world({ haters = { mob }, target = mob, me = { standing = true }, now = w.now + STANCE_TICK_MS })
  engine.tick(e, w2, s, io)
  check(io.has("/attack on"), "the next fight attacks at once")
end)

case("engine: reposition, a mob out of reach while the player is ducked: not judged, nothing moves", function()
  local s, e, io, w = reach_fight(nil, { distance = 25, x = 25 }, { me = { standing = false, ducking = true } })
  io.clear()
  run_for(e, w, s, io, REACH_LONG_MS)
  eq(#sticks(io), 0, "no stick or walk: " .. table.concat(sticks(io), ", "))
  check(not logged(e, "Cannot hit"), "no watchdog note")
  check_reach_clean(e, "ducked")
  -- Up again: the grace starts from then, not from the fight's start.
  w.me.standing, w.me.ducking = true, false
  run_for(e, w, s, io, REACH_GRACE_MS)
  eq(#sticks(io), 0, "nothing within the grace after standing up")
end)

case("engine: a new fight target within the retry gap gets /attack on at once", function()
  local s, e, io = setup({})
  local a = fake.spawn({ id = 9, name = "a gnoll", distance = 10 })
  local b = fake.spawn({ id = 10, name = "an orc", distance = 10 })
  local w = fake.world({ haters = { a, b }, target = a, me = { standing = true } })
  engine.tick(e, w, s, io)
  check(io.has("/attack on"), "attacks the first")
  io.clear()
  -- The first dies with the other still on the player (no /attack off); the client turned auto attack off.
  local w2 = fake.world({ haters = { b }, target = b, me = { standing = true }, now = w.now + STANCE_TICK_MS })
  engine.tick(e, w2, s, io)
  check(not io.has("/attack off"), "no /attack off with a hater left")
  check(io.has("/attack on"), "the new target: /attack on at once")
end)

case("engine: switching to Assist discards the other side planned in Manual", function()
  local s, e, io, w = reach_fight(nil, { distance = 25, x = 25 })
  run_for(e, w, s, io, REACH_FIRST_MS)
  check(io.has("/stick id 9 3"), "Manual stepped closer")
  io.clear()
  s.mode = "assist"
  run_for(e, w, s, io, REACH_LONG_MS)
  eq(e.fight_id, 9, "still fighting the same mob")
  check(io.has("/stick id 9 3"), "Assist can still step closer")
  for _, line in ipairs(sticks(io)) do check(not line:find("behind", 1, true), "Assist sent " .. line) end
end)

case("engine: disabling reposition removes unreachable marks before picking the next target", function()
  local s, e, io, w = reach_two()
  check(gave_up_following(e, w, s, io), "gave up on the gnoll")
  check(e.reach.unreachable[9], "the gnoll was marked")
  io.clear()
  s.general.reposition = false
  run_for(e, w, s, io, REACH_TICK_MS)
  eq(e.fight_id, 9, "keeps fighting the gnoll")
  check(not io.has("/target id 12"), "no switch to the rat")
  eq(e.reach.unreachable[9], nil, "mark cleared")
end)

case("engine: re-enabling reposition cannot complete a cancelled walk", function()
  local s, e, io, w = reach_corner_walk()
  s.general.reposition = false
  w.target.los, w.me.hp = true, 100
  run_for(e, w, s, io, REACH_TICK_MS)
  check(io.has("/nav stop"), "walk cancelled")
  w.nav_active = false
  run_for(e, w, s, io, reach_ladder.WALK_MS)
  io.clear()
  s.general.reposition = true
  w.reach = { known = true, swing = {}, told_far = {} }
  run_for(e, w, s, io, REACH_TICK_MS, function(x) x.reach.swing[9] = x.now end)
  eq(#sticks(io), 0, "no stale movement: " .. table.concat(sticks(io), ", "))
end)

case("engine: switching to Manual Partial stops a successful reposition without starting another", function()
  local s, e, io, w = reach_fixed()
  s.style = "partial"
  run_for(e, w, s, io, REACH_FIRST_MS)
  check(io.has("/stick off"), "stopped the closer stick")
  eq(e.stick_id, 0, "no new stick")
  check_reach_clean(e, "Partial")
end)

case("engine: on Triune a new target gets one attack all even when the focused pet is already on it, also with one pet", function()
  local s, e, io = triune_setup({})
  local focused = fake.spawn({ id = 2, npc = false, target_known = true, target_id = 9 })
  local other = fake.spawn({ id = 3, npc = false })
  local mob = fake.spawn({ id = 9 })
  engine.tick(e, fake.world({ haters = { mob }, target = mob, pet = focused, pets = { focused, other }, now = 100000 }), s, io)
  eq(io.pet_attacks, 1, "one order on the new target even though the focused pet is on it")
  engine.tick(e, fake.world({ haters = { mob }, target = mob, pet = focused, pets = { focused, other }, now = 100100 }), s, io)
  eq(io.pet_attacks, 1, "not again for the same target")

  local s2, e2, io2 = setup({})
  engine.tick(e2, fake.world({ haters = { mob }, target = mob, pet = focused, pets = { focused }, now = 100000 }), s2, io2)
  eq(io2.pet_attacks, 0, "another server keeps the old single-pet behavior")

  local s3, e3, io3 = triune_setup({})
  engine.tick(e3, fake.world({ haters = { mob }, target = mob, pet = focused, pets = { focused }, now = 100000 }), s3, io3)
  eq(io3.pet_attacks, 1, "Triune with exactly one pet uses the group path")
  engine.tick(e3, fake.world({ haters = { mob }, target = mob, pet = focused, pets = { focused }, now = 100100 }), s3, io3)
  eq(io3.pet_attacks, 1, "and does not repeat while it is on the target")
end)

case("engine: on Triune far pets get one order when they come within reach and a vanished far pet gives none", function()
  local s, e, io = triune_setup({})
  local focused = fake.spawn({ id = 2, npc = false, target_known = true, target_id = 9 })
  local other = fake.spawn({ id = 3, npc = false, x = 200 })
  local mob = fake.spawn({ id = 9 })
  local function tick(now, pets)
    engine.tick(e, fake.world({ haters = { mob }, target = mob, pet = focused, pets = pets, now = now }), s, io)
  end
  tick(100000, { focused, other })
  eq(io.pet_attacks, 1, "first order")
  eq(e.pet_sent[9].far_ids[3], true, "far pet remembered")
  other.x = 100
  tick(100100, { focused, other })
  eq(io.pet_attacks, 2, "one resend when it comes near")
  eq(next(e.pet_sent[9].far_ids), nil, "no far pets left")
  tick(100200, { focused, other })
  eq(io.pet_attacks, 2, "not again")

  local s2, e2, io2 = triune_setup({})
  local f2 = fake.spawn({ id = 2, npc = false, target_known = true, target_id = 9 })
  local a = fake.spawn({ id = 3, npc = false, x = 200 })
  local b = fake.spawn({ id = 4, npc = false, x = 200 })
  local m2 = fake.spawn({ id = 9 })
  local function tick2(now, pets)
    engine.tick(e2, fake.world({ haters = { m2 }, target = m2, pet = f2, pets = pets, now = now }), s2, io2)
  end
  tick2(100000, { f2, a, b })
  eq(io2.pet_attacks, 1, "both far: still the first order")
  eq(e2.pet_sent[9].far_ids[3] and e2.pet_sent[9].far_ids[4], true, "both far pets remembered")
  a.x = 100
  tick2(100100, { f2, a, b })
  eq(io2.pet_attacks, 2, "one comes near: one resend")
  eq(e2.pet_sent[9].far_ids[4], true, "the other still far")
  eq(e2.pet_sent[9].tries, 2, "two tries")
  tick2(100200, { f2, a, b })
  eq(io2.pet_attacks, 2, "the other still far: no more")
  tick2(100300, { f2, a })
  eq(io2.pet_attacks, 2, "a vanished far pet gives no order")
  eq(next(e2.pet_sent[9].far_ids), nil, "and leaves far_ids")
  eq(e2.pet_sent[9].tries, 2, "tries kept")
  b.x = 100
  tick2(100400, { f2, a, b })
  eq(io2.pet_attacks, 2, "a known pet returning gives no order")
  eq(e2.pet_sent[9].tries, 2, "tries still kept")
end)

case("engine: on Triune focus changes keep the record, while added or returning pets give no extra order", function()
  local s, e, io = triune_setup({})
  local p2 = fake.spawn({ id = 2, npc = false, target_known = true, target_id = 0 })
  local p3 = fake.spawn({ id = 3, npc = false, target_known = true, target_id = 0 })
  local p4 = fake.spawn({ id = 4, npc = false, target_known = true, target_id = 0 })
  local mob = fake.spawn({ id = 9 })
  local function at(now, pet, pets)
    return fake.world({ haters = { mob }, target = mob, pet = pet, pets = pets or { p2, p3 }, now = now })
  end
  engine.tick(e, at(100000, p2), s, io)
  eq(io.pet_attacks, 1, "first order")
  eq(e.pet_sent[9].tries, 1, "one try")
  engine.tick(e, at(100100, p3), s, io)
  eq(io.pet_attacks, 1, "focus switch does not send")
  eq(e.pet_sent[9].tries, 1, "nor reset tries")
  p2.target_id, p3.target_id, p4.target_id = 9, 9, 9
  engine.tick(e, at(100200, p3), s, io)
  eq(e.pet_sent[9].confirmed, true, "confirmed on the focused pet")
  engine.tick(e, at(100300, p3, { p2, p3, p4 }), s, io)
  eq(io.pet_attacks, 1, "a newly added pet gives no separate order")
  eq(e.pet_sent[9].tries, 1, "tries unchanged")
  engine.tick(e, at(110000, p3, { p2, p3, p4 }), s, io)
  eq(io.pet_attacks, 1, "and no order later while the focused pet is on the target")

  local s2, e2, io2 = triune_setup({})
  local q2 = fake.spawn({ id = 2, npc = false, target_known = true, target_id = 9 })
  local q3 = fake.spawn({ id = 3, npc = false })
  local m2 = fake.spawn({ id = 9 })
  local function tick2(now, pets)
    engine.tick(e2, fake.world({ haters = { m2 }, target = m2, pet = q2, pets = pets, now = now }), s2, io2)
  end
  tick2(100000, { q2, q3 })
  eq(io2.pet_attacks, 1, "first order")
  tick2(100100, { q2 })
  eq(io2.pet_attacks, 1, "disappearing pet gives no order")
  eq(e2.pet_sent[9].tries, 1, "tries kept")
  tick2(100200, { q2, q3 })
  eq(io2.pet_attacks, 1, "returning pet gives no order")
  eq(e2.pet_sent[9].tries, 1, "tries still kept")
end)

case("engine: on Triune the order retries 5/10/20/40 s at most 4 times with multiple pets and notes gave up once about the focused pet", function()
  local s, e, io = triune_setup({})
  local pet = fake.spawn({ id = 2, npc = false, target_known = true, target_id = 0 })
  local other = fake.spawn({ id = 3, npc = false })
  local mob = fake.spawn({ id = 9, name = "a gnoll" })
  local function at(now)
    engine.tick(e, fake.world({ haters = { mob }, target = mob, pet = pet, pets = { pet, other }, now = now }), s, io)
  end
  at(100000)
  eq(io.pet_attacks, 1, "first")
  at(104900)
  eq(io.pet_attacks, 1, "inside the first gap")
  at(105000)
  eq(io.pet_attacks, 2, "after 5 s")
  at(114900)
  eq(io.pet_attacks, 2, "inside the second gap")
  at(115000)
  eq(io.pet_attacks, 3, "after 10 s")
  at(134900)
  eq(io.pet_attacks, 3, "inside the third gap")
  at(135000)
  eq(io.pet_attacks, 4, "after 20 s")
  at(174900)
  eq(io.pet_attacks, 4, "inside the last gap")
  at(175000)
  eq(io.pet_attacks, 4, "gave up after 40 s")
  eq(e.pet_sent[9].gave_up, true, "gave up flagged")
  at(300000)
  eq(io.pet_attacks, 4, "never more")
  local said = 0
  for _, l in ipairs(e.log) do
    if l:find("The pet in the pet window does not take the order on a gnoll", 1, true) then said = said + 1 end
  end
  eq(said, 1, "noted once about the pet in the pet window")
end)

case("engine: on Triune an older client gets one order on a new target, and one more when a far pet comes near", function()
  local s, e, io = triune_setup({})
  local pet = fake.spawn({ id = 2, npc = false, target_known = false, target_id = 0, x = 200 })
  local mob = fake.spawn({ id = 9 })
  local function at(now)
    engine.tick(e, fake.world({ haters = { mob }, target = mob, pet = pet, pets = { pet }, now = now }), s, io)
  end
  at(100000)
  eq(io.pet_attacks, 1, "sent")
  at(500000)
  eq(io.pet_attacks, 1, "no timed retry without target_known")
  pet.x = 100
  at(500100)
  eq(io.pet_attacks, 2, "one far->near resend")
  at(600000)
  eq(io.pet_attacks, 2, "no more")
end)

case("engine: on Triune a pet moving around the reach limit gets at most four orders", function()
  local s, e, io = triune_setup({})
  local pet = fake.spawn({ id = 2, npc = false, target_known = true, target_id = 0, x = 200 })
  local mob = fake.spawn({ id = 9 })
  local function at(now)
    engine.tick(e, fake.world({ haters = { mob }, target = mob, pet = pet, pets = { pet }, now = now }), s, io)
  end
  at(100000)
  eq(io.pet_attacks, 1, "first far")
  pet.x = 100
  at(100100)
  eq(io.pet_attacks, 2, "near resend")
  pet.x = 200
  at(100200)
  eq(io.pet_attacks, 2, "far again does not send by itself")
  at(110100)
  eq(io.pet_attacks, 3, "timed retry sees the pet far")
  pet.x = 100
  at(110200)
  eq(io.pet_attacks, 4, "near resend counts as the fourth order")
  pet.x = 200
  at(120200)
  eq(io.pet_attacks, 4, "no fifth order")
  pet.x = 100
  at(120300)
  eq(io.pet_attacks, 4, "near again gives no fifth")
  pet.x = 200
  at(200000)
  eq(io.pet_attacks, 4, "never a fifth")
  eq(e.pet_sent[9].tries, 4, "cap of four orders")
end)

case("engine: on Triune target switches keep one record and wait 2 s between group orders, while zone change and pause start fresh", function()
  local s, e, io = triune_setup({})
  local pet = fake.spawn({ id = 2, npc = false, target_known = true, target_id = 0 })
  local a = fake.spawn({ id = 9 })
  local b = fake.spawn({ id = 10 })
  local function at(now, target, zone, pet_target)
    pet.target_id = pet_target or 0
    return fake.world({ haters = { a, b }, target = target, pet = pet, pets = { pet }, now = now,
      zone = zone or "testzone" })
  end
  engine.tick(e, at(100000, a), s, io)
  eq(io.pet_attacks, 1, "first target order")
  e.force_id = 10
  engine.tick(e, at(100100, b), s, io)
  eq(io.pet_attacks, 1, "a new target waits for the 2 s group gap")
  eq(e.pet_sent[9], nil, "the old target record is removed")
  eq(e.pet_sent[10], nil, "no B record before its order")
  e.force_id = 9
  engine.tick(e, at(100200, a), s, io)
  eq(io.pet_attacks, 1, "switching back inside the gap sends nothing")
  engine.tick(e, at(101900, a), s, io)
  eq(io.pet_attacks, 1, "still inside the 2 s gap")
  engine.tick(e, at(102000, a), s, io)
  eq(io.pet_attacks, 2, "the current target gets its order after 2 s")
  eq(e.pet_sent[9].tries, 1, "fresh record and tries after target switches")
  e.force_id = 10
  engine.tick(e, at(102100, b), s, io)
  eq(io.pet_attacks, 2, "B still waits inside the gap")
  eq(e.pet_sent[9], nil, "A record removed on B")
  engine.tick(e, at(103900, b), s, io)
  eq(io.pet_attacks, 2, "B still waits at 1.8 s")
  engine.tick(e, at(104000, b), s, io)
  eq(io.pet_attacks, 3, "B gets its order after 2 s")
  eq(e.pet_sent[10].tries, 1, "B fresh")
  e.force_id = 9
  engine.tick(e, at(104100, a, "otherzone"), s, io)
  eq(io.pet_attacks, 4, "zone change starts fresh immediately")
  eq(e.pet_sent[9].zone, "otherzone", "new zone record")
  eq(e.pet_sent[9].tries, 1, "fresh tries")
  engine.pause(e, io)
  engine.start(e, io)
  io.clear()
  engine.tick(e, at(104200, a, "otherzone"), s, io)
  eq(io.pet_attacks, 1, "after pause a new order goes immediately")
  eq(e.pet_sent[9].tries, 1, "fresh tries after pause")
end)

case("engine: on Triune a parked far pet does not block timed retries while the focused pet is near", function()
  local s, e, io = triune_setup({})
  local focused = fake.spawn({ id = 2, npc = false, target_known = true, target_id = 0 })
  local parked = fake.spawn({ id = 3, npc = false, x = 200 })
  local mob = fake.spawn({ id = 9 })
  local function at(now)
    engine.tick(e, fake.world({ haters = { mob }, target = mob, pet = focused, pets = { focused, parked },
      now = now }), s, io)
  end
  at(100000)
  eq(io.pet_attacks, 1, "initial order includes the far pet")
  eq(e.pet_sent[9].far_ids[3], true, "parked pet remembered")
  at(104900)
  eq(io.pet_attacks, 1, "not before the retry gap")
  at(105000)
  eq(io.pet_attacks, 2, "timed retry continues despite the parked far pet")
  eq(e.pet_sent[9].far_ids[3], true, "parked pet still remembered after that order")
  at(110000)
  eq(io.pet_attacks, 2, "still waits its next gap")
  parked.x = 100
  at(110100)
  eq(io.pet_attacks, 3, "far->near resend for the parked pet")
  eq(next(e.pet_sent[9].far_ids), nil, "no far pets left")
end)

case("engine: on Triune pause calls pet_back_off once and feign or mez blocks the group order", function()
  local s, e, io = triune_setup({})
  local backed = 0
  io.pet_back_off = function() backed = backed + 1 end
  local pet = fake.spawn({ id = 2, npc = false, target_known = true, target_id = 9 })
  local mob = fake.spawn({ id = 9 })
  engine.tick(e, fake.world({ haters = { mob }, target = mob, pet = pet, pets = { pet }, now = 100000 }), s, io)
  eq(io.pet_attacks, 1, "sent")
  engine.pause(e, io)
  eq(backed, 1, "back off once")
  engine.pause(e, io)
  eq(backed, 1, "not again when already paused")

  local s2, e2, io2 = triune_setup({})
  engine.tick(e2, fake.world({ haters = { mob }, target = mob, pet = pet, pets = { pet }, me = { feigned = true },
    now = 100000 }), s2, io2)
  eq(io2.pet_attacks, 0, "no order while feigned")
  local s3, e3, io3 = triune_setup({})
  local mez = fake.spawn({ id = 9, mezzed = true })
  engine.tick(e3, fake.world({ haters = { mez }, target = mez, pet = pet, pets = { pet }, now = 100000 }), s3, io3)
  eq(io3.pet_attacks, 0, "no order at a mezzed mob")
end)

case("engine: on Triune a confirmed pet that keeps leaving is sent back at most three times and noted once", function()
  local s, e, io = triune_setup({})
  local pet = fake.spawn({ id = 2, npc = false, target_known = true, target_id = 9 })
  local mob = fake.spawn({ id = 9, name = "a gnoll" })
  local function at(now, target_id)
    pet.target_id = target_id
    engine.tick(e, fake.world({ haters = { mob }, target = mob, pet = pet, pets = { pet }, now = now }), s, io)
  end
  at(100000, 9)
  eq(io.pet_attacks, 1, "new target order")
  eq(e.pet_sent[9].confirmed, true, "confirmed")
  at(100100, 0)
  at(104900, 0)
  eq(io.pet_attacks, 1, "not before the 5 s drift gap")
  at(105000, 0)
  eq(io.pet_attacks, 2, "first drift order")
  eq(e.pet_sent[9].rounds, 1, "first round")
  eq(e.pet_sent[9].tries, 2, "drift order counts in tries")
  at(105100, 9)
  eq(e.pet_sent[9].confirmed, true, "confirmed again")
  at(105200, 0)
  at(109900, 0)
  eq(io.pet_attacks, 2, "second round not before 5 s")
  at(110000, 0)
  eq(io.pet_attacks, 3, "second drift order")
  eq(e.pet_sent[9].rounds, 2, "second round counted")
  eq(e.pet_sent[9].tries, 3, "tries keep counting")
  at(110100, 9)
  at(110200, 0)
  at(114900, 0)
  eq(io.pet_attacks, 3, "third round not before 5 s")
  at(115000, 0)
  eq(io.pet_attacks, 4, "third drift order")
  eq(e.pet_sent[9].rounds, 3, "third round counted")
  eq(e.pet_sent[9].tries, 4, "four-order cap reached")
  at(115100, 9)
  at(115200, 0)
  at(125000, 0)
  eq(io.pet_attacks, 4, "no fourth drift order after the cap")
  eq(e.pet_sent[9].rounds, 3, "still three rounds")
  local noted = 0
  for _, l in ipairs(e.log) do
    if l:find("The pet in the pet window keeps leaving a gnoll", 1, true) then noted = noted + 1 end
  end
  eq(noted, 1, "noted once")
  at(130000, 0)
  eq(io.pet_attacks, 4, "still no more orders")
  noted = 0
  for _, l in ipairs(e.log) do
    if l:find("The pet in the pet window keeps leaving a gnoll", 1, true) then noted = noted + 1 end
  end
  eq(noted, 1, "still noted once")
end)

case("engine: on Triune a confirmed pet that leaves after the order cap is noted once without another order", function()
  local s, e, io = triune_setup({})
  local pet = fake.spawn({ id = 2, npc = false, target_known = true, target_id = 0 })
  local mob = fake.spawn({ id = 9, name = "a gnoll" })
  local function at(now, target_id)
    pet.target_id = target_id
    engine.tick(e, fake.world({ haters = { mob }, target = mob, pet = pet, pets = { pet }, now = now }), s, io)
  end
  at(100000, 0)
  at(105000, 0)
  at(115000, 0)
  at(135000, 0)
  eq(io.pet_attacks, 4, "cap reached")
  at(135100, 9)
  eq(e.pet_sent[9].confirmed, true, "confirmed")
  at(135200, 0)
  eq(io.pet_attacks, 4, "no drift order at the cap")
  at(137000, 0)
  eq(io.pet_attacks, 4, "still no order")
  local noted = 0
  for _, l in ipairs(e.log) do
    if l:find("The pet in the pet window keeps leaving a gnoll", 1, true) then noted = noted + 1 end
  end
  eq(noted, 1, "keeps-leaving note once even before three rounds")
end)

local function slow_packet(id)
  return string.pack("<I4I4I4", id or 242, 0, 0)
end

local function slow_world(mob, opts)
  opts = opts or {}
  local w = fake.world({ haters = { mob }, target = mob, me = { combat = true }, now = opts.now or 100000,
    zone = opts.zone or "testzone",
    spells = { Slow = { gem = 1, ready = true, range = 200, cast_time = opts.cast_ms or 2000, slow = true },
      Nuke = { gem = 2, ready = true, range = 200, slow = false } } })
  return w
end

case("engine: a slow cast's immunity message marks the target, notes once, and skips slow rows", function()
  local s, e, io = setup({ spells = {
    { name = "Slow", target = "enemy", phase = "combat", recast = 30 },
    { name = "Nuke", target = "enemy", phase = "combat" },
  } })
  local mob = fake.spawn({ id = 9, name = "a boss" })
  local w = slow_world(mob)
  engine.tick(e, w, s, io)
  check(io.has("/cast 1"), "slow cast goes")
  eq(#e.slow_casts, 1, "pending slow cast kept")
  eq(e.slow_casts[1].id, 9, "for the target")
  -- Before the cast time, less the slack, a 242 message is not for this cast.
  check(engine.read_slow_packet(e, reach_evidence.MESSAGE_OPCODE, slow_packet(), 101000), "packet recognized")
  w.now = 101100
  engine.tick(e, w, s, io)
  eq(e.memory.slow_immune[9], nil, "too-early message does not mark")
  -- After the cast time it marks 9 and the slow row is blocked, while the nuke still fires.
  check(engine.read_slow_packet(e, reach_evidence.MESSAGE_OPCODE, slow_packet(), 101600), "second message")
  w.now = 101700
  io.clear()
  engine.tick(e, w, s, io)
  check(e.memory.slow_immune[9] ~= nil, "target marked slow immune")
  eq(rules.blocker("spells", 1, s.spells[1], w, e.memory), "slow immune", "slow row blocked")
  check(not io.has("/cast 1"), "slow not cast")
  check(io.has("/cast 2"), "nuke cast instead")
  local said = 0
  for _, l in ipairs(e.log) do
    if l:find("a boss is immune to slow", 1, true) then said = said + 1 end
  end
  eq(said, 1, "noted once")
  -- A second message without a pending cast changes nothing.
  check(engine.read_slow_packet(e, reach_evidence.MESSAGE_OPCODE, slow_packet(), 101800), "late duplicate")
  w.now = 102500
  engine.tick(e, w, s, io)
  said = 0
  for _, l in ipairs(e.log) do
    if l:find("a boss is immune to slow", 1, true) then said = said + 1 end
  end
  eq(said, 1, "still noted once")
end)

case("engine: wrong or stale immunity messages are ignored; two targets are ambiguous", function()
  -- Wrong string id is not recognized.
  local s, e, io = setup({ spells = { { name = "Slow", target = "enemy", phase = "combat", recast = 30 } } })
  local mob = fake.spawn({ id = 9, name = "a boss" })
  local w = slow_world(mob, { cast_ms = 0 })
  engine.tick(e, w, s, io)
  check(not engine.read_slow_packet(e, reach_evidence.MESSAGE_OPCODE, slow_packet(241), 100100), "241 ignored")
  w.now = 100200
  engine.tick(e, w, s, io)
  eq(e.memory.slow_immune[9], nil, "wrong id does not mark")

  -- Expired pending cast: message after the window does not mark.
  local s2, e2, io2 = setup({ spells = { { name = "Slow", target = "enemy", phase = "combat", recast = 30 } } })
  local w2 = slow_world(mob, { cast_ms = 0 })
  engine.tick(e2, w2, s2, io2)
  check(engine.read_slow_packet(e2, reach_evidence.MESSAGE_OPCODE, slow_packet(), 105100), "expired message")
  w2.now = 105200
  engine.tick(e2, w2, s2, io2)
  eq(e2.memory.slow_immune[9], nil, "expired cast not marked")

  -- Two slow casts on different targets still inside the window: ambiguous, mark nothing.
  local s3, e3, io3 = setup({ spells = { { name = "Slow", target = "enemy", phase = "combat" } } })
  local a = fake.spawn({ id = 9, name = "mob a" })
  local b = fake.spawn({ id = 10, name = "mob b" })
  local wa = fake.world({ haters = { a }, target = a, me = { combat = true }, now = 100000,
    spells = { Slow = { gem = 1, ready = true, range = 200, cast_time = 0, slow = true } } })
  engine.tick(e3, wa, s3, io3)
  eq(#e3.slow_casts, 1, "cast on a")
  local wb = fake.world({ haters = { b }, target = b, me = { combat = true }, now = 100500,
    spells = { Slow = { gem = 1, ready = true, range = 200, cast_time = 0, slow = true } } })
  engine.tick(e3, wb, s3, io3)
  eq(#e3.slow_casts, 2, "cast on b while a still pending")
  check(engine.read_slow_packet(e3, reach_evidence.MESSAGE_OPCODE, slow_packet(), 100600), "ambiguous message")
  wb.now = 100700
  engine.tick(e3, wb, s3, io3)
  eq(e3.memory.slow_immune[9], nil, "a not marked")
  eq(e3.memory.slow_immune[10], nil, "b not marked")
end)

case("engine: consider precheck skips slow from the first cast; dead, renamed, gone or zone-changed marks clear", function()
  local s, e, io = setup({ spells = {
    { name = "Slow", target = "enemy", phase = "combat" },
    { name = "Nuke", target = "enemy", phase = "combat" },
  } })
  local mob = fake.spawn({ id = 9, name = "a boss" })
  local function at(now, opts)
    opts = opts or {}
    local w = slow_world(mob, opts)
    w.now = now
    w.mob_slow = opts.mob_slow
    return w
  end
  local w = at(100000, { mob_slow = function(id, name) return id == 9 and name == "a boss" end })
  engine.tick(e, w, s, io)
  check(e.memory.slow_immune[9] ~= nil, "precheck marked target")
  check(not io.has("/cast 1"), "slow skipped on first tick")
  check(io.has("/cast 2"), "other row fires")
  local said = 0
  for _, l in ipairs(e.log) do
    if l:find("a boss is immune to slow", 1, true) then said = said + 1 end
  end
  eq(said, 1, "noted once")
  w = at(100600, { mob_slow = function() return true end })
  engine.tick(e, w, s, io)
  said = 0
  for _, l in ipairs(e.log) do
    if l:find("a boss is immune to slow", 1, true) then said = said + 1 end
  end
  eq(said, 1, "still noted once")
  -- Same id, another name: old mark cleared by liveness check.
  local other = fake.spawn({ id = 9, name = "another mob" })
  local w2 = slow_world(other)
  w2.now = 100700
  engine.tick(e, w2, s, io)
  eq(e.memory.slow_immune[9], nil, "renamed spawn clears mark")
  -- Re-mark then zone change clears it.
  local w3 = at(100800, { mob_slow = function() return true end })
  engine.tick(e, w3, s, io)
  check(e.memory.slow_immune[9] ~= nil, "marked again")
  local w4 = at(100900, { zone = "otherzone" })
  engine.tick(e, w4, s, io)
  eq(e.memory.slow_immune[9], nil, "zone change clears mark")
  -- Gone spawn clears too.
  local w5 = at(101000, { mob_slow = function() return true end })
  engine.tick(e, w5, s, io)
  check(e.memory.slow_immune[9] ~= nil, "marked before despawn")
  local w6 = fake.world({ now = 101100, spells = {} })
  engine.tick(e, w6, s, io)
  eq(e.memory.slow_immune[9], nil, "despawned mob clears mark")
end)

case("engine: pause clears a pending slow cast; an immunity message after resume marks nothing", function()
  local s, e, io = setup({ spells = { { name = "Slow", target = "enemy", phase = "combat", recast = 30 } } })
  local mob = fake.spawn({ id = 9, name = "a boss" })
  local w = slow_world(mob, { cast_ms = 0 })
  engine.tick(e, w, s, io)
  eq(#e.slow_casts, 1, "cast pending")
  engine.pause(e, io)
  eq(#e.slow_casts, 0, "pause drops pending")
  engine.start(e, io)
  check(engine.read_slow_packet(e, reach_evidence.MESSAGE_OPCODE, slow_packet(), 100600), "message recorded")
  w.now = 100700
  engine.tick(e, w, s, io)
  eq(e.memory.slow_immune[9], nil, "no pending cast, no mark")
end)
