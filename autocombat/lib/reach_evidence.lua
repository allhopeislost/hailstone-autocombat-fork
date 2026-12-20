-- Reach evidence from packets, not chat text: when did I last swing at a mob in
-- melee (OP_Damage), and when did the client last say my target is too far
-- away (OP_SimpleMessage). Pure module; init.lua registers the handlers.
local M = {}

M.DAMAGE_OPCODE = 0x6f15  -- RoF2 OP_Damage (Hailstone src/net/opcodes_rof2.inc)
M.MESSAGE_OPCODE = 0x213f -- RoF2 OP_SimpleMessage
M.TOO_FAR_ID = 124        -- "Your target is too far away, get closer!"
M.MAX_ENTRIES = 64

-- RoF2 OP_Damage is 30 bytes: u16 target, u16 source, u8 type, u32 spell_id,
-- i32 damage, ... (little endian). OP_SimpleMessage starts with u32 string_id.
local DAMAGE_SIZE = 30
local DAMAGE_HEADER = "<I2I2"
local MESSAGE_MIN_SIZE = 4
local MESSAGE_HEADER = "<I4"
local DAMAGE_TYPE_OFFSET = 5 -- 1-based position of the u8 type after u16 target, u16 source
local DAMAGE_TYPE_FORMAT = "<I1"
-- 1-based position of the u32 special after type, spell, damage, force, heading, pitch and secondary.
local DAMAGE_SPECIAL_OFFSET = 27
local DAMAGE_SPECIAL_FORMAT = "<I4"
local SPECIAL_NONE = 0 -- 1 wild rampage, 2 rampage (zone_packets.h CombatDamage)

-- The OP_Damage types that prove a melee swing of mine reached the target from
-- where I stand. Values: eq_constants.h SkillDamageTypes as listed in Hailstone
-- src/net/zone_packets.h (CombatDamage) and docs/protocol/rof2-packets.md note 2;
-- the same melee set as Hailstone-headless tools/headless/attack_evidence.h
-- kMeleeDamageTypes. Hit (> 0), miss (0) and avoidance (-1 block .. -6 rune)
-- all count: the server only resolves a swing that is in range.
M.DAMAGE_TYPE = {
  CRUSH = 0,
  SLASH = 1,
  HAND_TO_HAND = 4,
  ARCHERY = 7,
  BACKSTAB = 8,
  BASH = 10,
  STRIKE = 21,
  STRIKE_ALT = 23,
  KICK = 30,
  PIERCE = 36,
  THROW = 51,
  FRENZY = 74,
  SPELL = 231,
}
local T = M.DAMAGE_TYPE
M.MELEE_TYPES = {
  [T.CRUSH] = true, [T.SLASH] = true, [T.HAND_TO_HAND] = true, [T.BACKSTAB] = true,
  [T.BASH] = true, [T.STRIKE] = true, [T.STRIKE_ALT] = true, [T.KICK] = true,
  [T.PIERCE] = true, [T.FRENZY] = true,
}
-- Not counted:
-- * ARCHERY and THROW: ranged, they land far beyond melee reach.
-- * SPELL (231): the packet cannot tell a fresh cast from anything else. A cast
--   lands as {type 231, the spell id, damage 0 for a detrimental landing}
--   (rof2-packets.md, the cast sequence), so neither spell_id nor the damage
--   sign marks a nuke apart from a DoT landing; and even a true nuke proves
--   spell range and line of sight, not melee reach.
-- * A blow with a special (Rampage, Wild Rampage): an area attack the server
--   rolls on every mob about, not a swing at the fight target.
-- * Anything else, among it the environmental types 0xf3..0xfd (Hailstone
--   docs/mechanics.md "Environmental hits") and types above 231.
-- Assumptions, not verifiable from the client sources: stock EQEmu sends no
-- OP_Damage for a DoT tick (Mob::CommonDamage skips it for buff ticks), and a
-- damage shield arrives with a spell (casting skill) type, never a melee type.
-- Should either arrive as a melee type it would still count.

function M.new() return { swing = {}, told_far = {}, known = false } end

local function valid_id(id) return type(id) == "number" and id > 0 end

-- Store a time per spawn ID. When a new ID would exceed MAX_ENTRIES, drop the
-- oldest entry so a raid cannot grow the table without limit.
local function store(times, id, now)
  if times[id] == nil then
    local count, oldest_id, oldest_at = 0, nil, math.huge
    for key, at in pairs(times) do
      count = count + 1
      if at < oldest_at then oldest_id, oldest_at = key, at end
    end
    if count >= M.MAX_ENTRIES then times[oldest_id] = nil end
  end
  times[id] = now
end

-- Whether an OP_Damage is a melee swing of mine at target: my melee type (M.MELEE_TYPES), no special.
local function my_swing(data, my_id)
  local target, source = string.unpack(DAMAGE_HEADER, data)
  if source ~= my_id or not valid_id(target) then return nil end
  if not M.MELEE_TYPES[string.unpack(DAMAGE_TYPE_FORMAT, data, DAMAGE_TYPE_OFFSET)] then return nil end
  if string.unpack(DAMAGE_SPECIAL_FORMAT, data, DAMAGE_SPECIAL_OFFSET) ~= SPECIAL_NONE then return nil end
  return target
end

-- Called for every OP_Damage. Only my melee swings count (my_swing); hits,
-- misses and avoided blows alike. A riposte cannot be told apart here; the
-- verdict deals with it (reach_verdict.lua, proven_hit). Always returns false:
-- true would drop the packet in the client.
function M.record_damage(ev, data, my_id, now)
  if type(data) ~= "string" or #data < DAMAGE_SIZE or not valid_id(my_id) then return false end
  local target = my_swing(data, my_id)
  if target then store(ev.swing, target, now) end
  return false
end

-- Called for every OP_SimpleMessage with my current target ID. Always returns
-- false so the client still shows the message.
function M.record_message(ev, data, target_id, now)
  if type(data) ~= "string" or #data < MESSAGE_MIN_SIZE or not valid_id(target_id) then return false end
  local string_id = string.unpack(MESSAGE_HEADER, data)
  if string_id == M.TOO_FAR_ID then store(ev.told_far, target_id, now) end
  return false
end

local function keep_only(times, alive)
  for id in pairs(times) do
    if not alive[id] then times[id] = nil end
  end
end

-- alive is a set {[id] = true}; every other ID is dropped.
function M.forget(ev, alive)
  alive = alive or {}
  keep_only(ev.swing, alive)
  keep_only(ev.told_far, alive)
end

-- The IDs a snapshot already holds as live: the mobs on me (w.haters) and my target. Evidence on any other spawn
-- cannot matter for the fight target, so forget(ev, M.live_ids(w)) keeps only these.
function M.live_ids(w)
  local alive = {}
  for _, s in ipairs(w and w.haters or {}) do
    if valid_id(s.id) then alive[s.id] = true end
  end
  if w and valid_id(w.target_id) then alive[w.target_id] = true end
  return alive
end

return M
