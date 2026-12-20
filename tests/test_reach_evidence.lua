local evidence = require('lib.reach_evidence')

local ME = 21
local OTHER = 33
local MOB = 7
local DAMAGE_TYPE = evidence.DAMAGE_TYPE.SLASH
local SPELL_NONE = 0
local DAMAGE = 12
local SPELL_ID = 93
local MISS = 0
local BLOCK = -1
local ENV_FALL = 0xfc
local ABOVE_SPELL = 232
local DAMAGE_HEAD = "<I2I2I1I4i4" -- target, source, type, spell id, amount
local DAMAGE_WIRE_SIZE = 30         -- RoF2 OP_Damage on the wire
local TAIL = string.rep("\0", DAMAGE_WIRE_SIZE - string.packsize(DAMAGE_HEAD)) -- the rest of the packet, zeroed
local OTHER_MESSAGE = 125
local MESSAGE_COLOR = 15

local function damage(target, source, kind, spell_id, amount)
  return string.pack(DAMAGE_HEAD, target, source, kind or DAMAGE_TYPE, spell_id or SPELL_NONE, amount or DAMAGE) .. TAIL
end

local function message(string_id)
  return string.pack("<I4I4I4", string_id, MESSAGE_COLOR, 0)
end

local function count(t)
  local n = 0
  for _ in pairs(t) do n = n + 1 end
  return n
end

case("reach_evidence: new table shape and opcodes", function()
  local ev = evidence.new()
  eq(count(ev.swing), 0, "no swings")
  eq(count(ev.told_far), 0, "no too far messages")
  eq(ev.known, false, "handlers not known yet")
  eq(evidence.DAMAGE_OPCODE, 0x6f15, "RoF2 OP_Damage")
  eq(evidence.MESSAGE_OPCODE, 0x213f, "RoF2 OP_SimpleMessage")
  eq(evidence.TOO_FAR_ID, 124, "too far string id")
  eq(#damage(MOB, ME), DAMAGE_WIRE_SIZE, "test packet has the wire size")
end)

case("reach_evidence: only my own damage packets set the swing time", function()
  local ev = evidence.new()
  check(evidence.record_damage(ev, damage(MOB, OTHER), ME, 1000) ~= true, "other source passes through")
  eq(ev.swing[MOB], nil, "other source ignored")
  check(evidence.record_damage(ev, damage(MOB, ME), ME, 2000) ~= true, "own swing passes through")
  eq(ev.swing[MOB], 2000, "own swing recorded")
  evidence.record_damage(ev, damage(MOB, ME), ME, 2500)
  eq(ev.swing[MOB], 2500, "later swing updates")
  evidence.record_damage(ev, damage(0, ME), ME, 2600)
  eq(ev.swing[0], nil, "zero target ignored")
end)

-- The whole packet: the head, force, heading, pitch, secondary and special (1 wild rampage, 2 rampage).
local DAMAGE_FULL = "<I2I2I1I4i4fffI1I4"
local WILD_RAMPAGE, RAMPAGE = 1, 2

local function special_damage(special)
  return string.pack(DAMAGE_FULL, MOB, ME, DAMAGE_TYPE, SPELL_NONE, DAMAGE, 0, 0, 0, 0, special)
end

case("reach_evidence: a Rampage blow of mine is not a swing at the target", function()
  eq(string.packsize(DAMAGE_FULL), DAMAGE_WIRE_SIZE, "the whole packet has the wire size")
  local ev = evidence.new()
  evidence.record_damage(ev, special_damage(RAMPAGE), ME, 1000)
  evidence.record_damage(ev, special_damage(WILD_RAMPAGE), ME, 1100)
  eq(ev.swing[MOB], nil, "rampage and wild rampage ignored")
  evidence.record_damage(ev, special_damage(0), ME, 1200)
  eq(ev.swing[MOB], 1200, "no special: a swing")
end)

case("reach_evidence: short, nil and bad packets are ignored", function()
  local ev = evidence.new()
  check(evidence.record_damage(ev, nil, ME, 1000) ~= true, "nil damage")
  check(evidence.record_damage(ev, string.pack("<I2I2", MOB, ME), ME, 1000) ~= true, "short damage")
  check(evidence.record_damage(ev, damage(MOB, ME), nil, 1000) ~= true, "unknown own id")
  eq(count(ev.swing), 0, "nothing recorded")
  check(evidence.record_message(ev, nil, MOB, 1000) ~= true, "nil message")
  check(evidence.record_message(ev, "ab", MOB, 1000) ~= true, "short message")
  eq(count(ev.told_far), 0, "nothing recorded")
end)

case("reach_evidence: too far message marks the current target", function()
  local ev = evidence.new()
  check(evidence.record_message(ev, message(OTHER_MESSAGE), MOB, 1000) ~= true, "other message passes")
  eq(ev.told_far[MOB], nil, "other message ignored")
  check(evidence.record_message(ev, message(evidence.TOO_FAR_ID), MOB, 2000) ~= true, "too far passes")
  eq(ev.told_far[MOB], 2000, "too far recorded")
  evidence.record_message(ev, message(evidence.TOO_FAR_ID), 0, 3000)
  eq(ev.told_far[0], nil, "no target ignored")
  evidence.record_message(ev, message(evidence.TOO_FAR_ID), nil, 3000)
  eq(count(ev.told_far), 1, "nil target ignored")
end)

case("reach_evidence: forget drops ids that are not alive", function()
  local ev = evidence.new()
  evidence.record_damage(ev, damage(MOB, ME), ME, 1000)
  evidence.record_damage(ev, damage(OTHER, ME), ME, 1000)
  evidence.record_message(ev, message(evidence.TOO_FAR_ID), MOB, 1000)
  evidence.record_message(ev, message(evidence.TOO_FAR_ID), OTHER, 1000)
  evidence.forget(ev, { [MOB] = true })
  eq(ev.swing[MOB], 1000, "alive swing kept")
  eq(ev.told_far[MOB], 1000, "alive too far kept")
  eq(ev.swing[OTHER], nil, "dead swing dropped")
  eq(ev.told_far[OTHER], nil, "dead too far dropped")
  evidence.forget(ev, {})
  eq(count(ev.swing) + count(ev.told_far), 0, "empty alive set clears all")
end)

case("reach_evidence: tables stay bounded and evict the oldest", function()
  local ev = evidence.new()
  local total = evidence.MAX_ENTRIES + 5
  for id = 1, total do
    evidence.record_damage(ev, damage(id, ME), ME, 1000 + id)
    evidence.record_message(ev, message(evidence.TOO_FAR_ID), id, 1000 + id)
  end
  eq(count(ev.swing), evidence.MAX_ENTRIES, "swing bounded")
  eq(count(ev.told_far), evidence.MAX_ENTRIES, "too far bounded")
  eq(ev.swing[1], nil, "oldest swing evicted")
  eq(ev.told_far[1], nil, "oldest too far evicted")
  eq(ev.swing[total], 1000 + total, "newest swing kept")
  eq(ev.told_far[total], 1000 + total, "newest too far kept")
end)

case("reach_evidence: live_ids holds the haters and the target", function()
  local alive = evidence.live_ids({ haters = { { id = MOB }, { id = 0 } }, target_id = OTHER })
  eq(alive[MOB], true, "hater kept")
  eq(alive[OTHER], true, "target kept")
  eq(alive[0], nil, "no spawn is not an ID")
  eq(count(alive), 2, "only live IDs")
  eq(count(evidence.live_ids({ haters = {}, target_id = 0 })), 0, "nothing live")
  eq(count(evidence.live_ids(nil)), 0, "no snapshot")
  local ev = evidence.new()
  evidence.record_damage(ev, damage(MOB, ME), ME, 1000)
  evidence.record_damage(ev, damage(OTHER + 1, ME), ME, 1000)
  evidence.forget(ev, evidence.live_ids({ haters = { { id = MOB } }, target_id = 0 }))
  eq(ev.swing[MOB], 1000, "hater swing kept")
  eq(ev.swing[OTHER + 1], nil, "gone spawn forgotten")
end)

case("reach_evidence: every melee type counts, hit, miss or avoided", function()
  local at = 1000
  for kind in pairs(evidence.MELEE_TYPES) do
    for _, amount in ipairs({ DAMAGE, MISS, BLOCK }) do
      local ev = evidence.new()
      at = at + 1
      check(evidence.record_damage(ev, damage(MOB, ME, kind, SPELL_NONE, amount), ME, at) ~= true, "passes through")
      eq(ev.swing[MOB], at, "melee type " .. kind .. " damage " .. amount .. " recorded")
    end
  end
  local T = evidence.DAMAGE_TYPE
  for _, kind in ipairs({ T.CRUSH, T.SLASH, T.HAND_TO_HAND, T.BACKSTAB, T.BASH, T.STRIKE, T.STRIKE_ALT,
                          T.KICK, T.PIERCE, T.FRENZY }) do
    eq(evidence.MELEE_TYPES[kind], true, "melee set holds " .. kind)
  end
end)

case("reach_evidence: spells, DoTs, damage shields and ranged do not count", function()
  local T = evidence.DAMAGE_TYPE
  local ev = evidence.new()
  local packets = {
    { damage(MOB, ME, T.SPELL, SPELL_ID, DAMAGE), "nuke landing" },
    { damage(MOB, ME, T.SPELL, SPELL_ID, MISS), "detrimental or DoT landing for zero" },
    { damage(MOB, ME, T.SPELL, SPELL_ID, BLOCK), "negative spell damage" },
    { damage(MOB, ME, T.ARCHERY), "archery" },
    { damage(MOB, ME, T.THROW), "throw" },
    { damage(MOB, ME, ENV_FALL), "environmental" },
    { damage(MOB, ME, ABOVE_SPELL), "type above spell" },
  }
  for _, p in ipairs(packets) do
    check(evidence.record_damage(ev, p[1], ME, 1000) ~= true, p[2] .. " passes through")
  end
  eq(count(ev.swing), 0, "none of them recorded")
  eq(evidence.MELEE_TYPES[T.SPELL], nil, "spell excluded")
  eq(evidence.MELEE_TYPES[T.ARCHERY], nil, "archery excluded")
  eq(evidence.MELEE_TYPES[T.THROW], nil, "throw excluded")
end)
