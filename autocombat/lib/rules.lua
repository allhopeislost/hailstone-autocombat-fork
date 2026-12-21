-- Auto Combat: which row of the Spells, Abilities or Items page fires next. Pure: the snapshot (lib/world.lua) answers
-- what needs the game (world.ready(row), world.spell(name)), and `memory` keeps when each row last fired.
--
-- A row fires when it is enabled (and, marked "only during burn", while burn mode is on), its phase holds, the one it acts on is there (and for the fight target in sight),
-- it is ready (a memorized, ready spell with the mana; a ready ability; a carried item whose click has recast),
-- within range, its recast has passed and every condition holds. Rows are tried in order: the first that may fire is
-- the one.
--
-- An item is not clicked again within ITEM_GAP seconds of its last click: the item's own recast comes from the
-- server's answer, and a click the server refuses (a worn-only item in a bag, a level too low) starts none.
local conditions = require('lib.conditions')

local M = {}

M.ITEM_GAP = 3

-- The table a row acts on: the fight target, me, the pet, the lowest group member or the assist.
function M.recipient(row, world)
  if row.target == "enemy" then return world.target end
  if row.target == "self" then return world.me end
  if row.target == "pet" then return world.pet end
  if row.target == "group" then return world.group end
  if row.target == "assist" then return world.assist end
  return nil
end

function M.phase_holds(row, world)
  if row.phase == "combat" then return world.fighting == true end
  if row.phase == "rest" then return not world.fighting and (world.me.haters or 0) == 0 end
  return true
end

local function key(list, i, row) return list .. ":" .. i .. ":" .. row.kind .. ":" .. row.name end

function M.recast_passed(row, memory, k, now, target_id)
  if (row.recast or 0) <= 0 then return true end
  local last
  if row.per_target then
    last = memory.per_target[k] and memory.per_target[k][target_id or 0]
  else
    last = memory.last[k]
  end
  return not last or now - last >= row.recast * 1000
end

-- A damage over time or a debuff: a row on the fight target with a per-mob recast and "Target lacks <my buff>" naming
-- the row's own spell (an item's: its click spell). When the server sends the target's buffs, that check decides: the
-- spell goes again as soon as mine is off (resisted, run out), DOT_GAP seconds after its cast at the soonest, and at
-- most DOT_TRIES times within one recast on the same mob (a mob that never keeps it: immune, a stronger one of
-- another's, a buff named otherwise). When it does not, the recast decides and that one check is left out (it cannot
-- be known); the row's other conditions still count.
M.DOT_GAP = 3
M.DOT_TRIES = 3

-- The row's watched condition, or nil.
function M.watches_debuff(row, world)
  if row.target ~= "enemy" or not row.per_target or (row.recast or 0) <= 0 then return nil end
  local own
  if row.kind == "spell" then own = row.name
  elseif row.kind == "item" then
    local it = world.item(row.name)
    own = it and it.spell
  end
  if not own or own == "" then return nil end
  for _, c in ipairs(row.conditions or {}) do
    -- With an "or" alternative it is not required, so not the watched check.
    if c.enabled ~= false and c.who == "target" and c.what == "mybuff" and c.op == "lacks"
        and tostring(c.value or ""):lower() == own:lower() and not conditions.has_alternative(c) then
      return c
    end
  end
  return nil
end

-- How many times the row went on this mob within its recast.
local function casts_within(memory, k, id, now, recast)
  local at = memory.casts and memory.casts[k] and memory.casts[k][id or 0]
  local n = 0
  for _, t in ipairs(at or {}) do
    if now - t < recast * 1000 then n = n + 1 end
  end
  return n
end

-- Whether a row's action slows the target's attack speed (world.slows reads Spell.SlowPct).
function M.slows(row, world)
  return world.slows ~= nil and world.slows(row) == true
end

-- Slow immunity learned from the server for a target (same spawn, same zone). Cleared by the engine when the spawn
-- is gone, dead or the zone changes.
function M.slow_immune(memory, id, zone, name)
  local rec = id and memory.slow_immune and memory.slow_immune[id]
  if not rec or rec.zone ~= zone then return false end
  return name == nil or rec.name == name
end

function M.mark_slow_immune(memory, id, name, zone)
  if not id or not zone then return false end
  memory.slow_immune = memory.slow_immune or {}
  local rec = memory.slow_immune[id]
  if rec and rec.name == name and rec.zone == zone then return false end
  memory.slow_immune[id] = { name = name, zone = zone }
  return true
end

function M.clear_slow_immune(memory)
  memory.slow_immune = {}
end

-- Why a row cannot fire now ("" when it can), for the window's "why not" column and the tests.
function M.blocker(list, i, row, world, memory)
  if not row.enabled then return "off" end
  if row.burn and not world.burn then return "burn only" end
  if world.me.casting then return "casting" end
  -- A bard whose song repeats: a /cast would stop the song (and a twist), and so would a clicky with a cast time (the
  -- server ends the song). They wait (world.me.song_waits), and the song that already goes is never cast again.
  if world.me.song then
    if row.kind == "spell" and (world.me.song_waits or row.name:lower() == world.me.song) then return "singing" end
    if row.kind == "item" and world.me.song_waits then
      local it = world.item(row.name)
      if it and (it.cast_time or 0) > 0 then return "singing" end
    end
  end
  if not M.phase_holds(row, world) then return "phase" end
  local to = M.recipient(row, world)
  if not to then return "no " .. row.target end
  if row.target == "enemy" and to.los == false then return "not in sight" end
  if row.target == "enemy" and to.id and M.slow_immune(memory, to.id, world.zone, to.name)
      and M.slows(row, world) then return "slow immune" end
  local ready, why = world.ready(row)
  if not ready then return why or "not ready" end
  if row.kind == "spell" or row.kind == "item" then
    -- a spell's range and cast time; an item's are its click spell's and its own
    local s = row.kind == "spell" and world.spell(row.name) or world.item(row.name)
    if not s then return row.kind == "spell" and "unknown spell" or "not carried" end
    if (s.range or 0) > 0 and to ~= world.me and (to.distance or 0) > s.range then return "out of range" end
    if (s.cast_time or 0) > 0 and world.me.moving then return "moving" end
  end
  local k = key(list, i, row)
  if row.kind == "item" and memory.last[k] and world.now - memory.last[k] < M.ITEM_GAP * 1000 then return "just used" end
  local watched = M.watches_debuff(row, world)
  local skip -- the watched check, left out when the target's buffs are unknown
  if watched and to.buffs_known then
    -- The target's buffs are known: the check decides, after the cast and a short gap for the buff list to arrive.
    local last = memory.per_target[k] and memory.per_target[k][to.id or 0]
    local s = (row.kind == "spell" and world.spell(row.name)) or (row.kind == "item" and world.item(row.name)) or {}
    if last and world.now - last < (s.cast_time or 0) + M.DOT_GAP * 1000 then return "recast" end
    if casts_within(memory, k, to.id, world.now, row.recast) >= M.DOT_TRIES then return "recast" end
  else
    if not M.recast_passed(row, memory, k, world.now, to.id) then return "recast" end
    skip = watched
  end
  for _, c in ipairs(row.conditions or {}) do
    if c ~= skip and c.enabled ~= false and not conditions.holds_line(c, world) then return "conditions" end
  end
  return ""
end

-- The skills on the one combat-skill timer: using any of them makes them all wait (the original's
-- GetCombatSkillTimerIndex, EQEmu's pTimerCombatAbility). On RoF2 Tiger Claw has a timer of its own, so it is not here.
M.SHARED_TIMER = {
  ["backstab"] = true, ["bash"] = true, ["slam"] = true, ["kick"] = true, ["round kick"] = true,
  ["flying kick"] = true, ["eagle strike"] = true, ["dragon punch"] = true, ["tail rake"] = true, ["frenzy"] = true,
}

function M.shares_timer(row)
  return row.kind == "skill" and M.SHARED_TIMER[(row.name or ""):lower()] == true
end

-- The first row of `rows` that may fire: index, row, recipient; nil when none.
-- Rows on the shared combat-skill timer are always ready at the same moment, so the higher one would take every turn
-- and the ones below it would never fire. When the first row that may fire is one of them, the one of them that may
-- fire and was tried longest ago goes instead (never tried first, then the higher): they take turns.
function M.next(list, rows, world, memory)
  for i, row in ipairs(rows) do
    if M.blocker(list, i, row, world, memory) == "" then
      if M.shares_timer(row) then
        local tried = memory.tried or {}
        local best_i, best, best_at = i, row, tried[key(list, i, row)] or -math.huge
        for j = i + 1, #rows do
          local r = rows[j]
          if M.shares_timer(r) and M.blocker(list, j, r, world, memory) == "" then
            local at = tried[key(list, j, r)] or -math.huge
            if at < best_at then best_i, best, best_at = j, r, at end
          end
        end
        return best_i, best, M.recipient(best, world)
      end
      return i, row, M.recipient(row, world)
    end
  end
  return nil
end

-- Note that a row was tried at `now`, whether or not the game took it: a row the game refuses (Backstab without a
-- piercer) would otherwise keep the shared timer's turn for ever.
function M.tried(list, i, row, memory, now)
  memory.tried = memory.tried or {}
  memory.tried[key(list, i, row)] = now
end

-- Note that a row fired at `now` on `target_id`.
function M.fired(list, i, row, memory, now, target_id)
  local k = key(list, i, row)
  memory.last[k] = now
  memory.per_target[k] = memory.per_target[k] or {}
  memory.per_target[k][target_id or 0] = now
  if row.per_target and (row.recast or 0) > 0 then
    -- the casts on this mob within the recast (rules.blocker's DOT_TRIES)
    memory.casts = memory.casts or {}
    memory.casts[k] = memory.casts[k] or {}
    local kept = {}
    for _, t in ipairs(memory.casts[k][target_id or 0] or {}) do
      if now - t < row.recast * 1000 then kept[#kept + 1] = t end
    end
    kept[#kept + 1] = now
    memory.casts[k][target_id or 0] = kept
  end
end

function M.new_memory() return { last = {}, per_target = {}, tried = {}, casts = {}, slow_immune = {} } end

-- A new fight forgets the per-target recasts of mobs that are gone (kept small).
function M.forget_targets(memory, alive)
  for _, store in ipairs({ memory.per_target, memory.casts or {} }) do
    for _, by in pairs(store) do
      for id in pairs(by) do
        if id ~= 0 and not alive[id] then by[id] = nil end
      end
    end
  end
end

return M
