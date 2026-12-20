-- Reach verdict: can the player hit the fight target, and if not, why. Pure: it reads only its arguments.
-- One call per tick for the fight target. The evidence table comes from lib.reach_evidence (swing and "too far"
-- packets); without it the verdict falls back on geometry alone. All times are milliseconds.
local M = {}

M.GRACE_MS = 3000          -- a fight younger than this is not judged (the stick is still walking up)
M.HIT_WINDOW_MS = 6000     -- a swing of mine on the mob within this window means it can be hit
M.SILENT_MS = 6000         -- auto attack on and no swing for this long: the server refuses the swings
M.TOO_FAR_RECENT_MS = 3000 -- a "too far" message within this window means too far

M.MIN_MELEE_RANGE = 14     -- MaxRangeTo is never below this (client: max(melee_radius, 14))
M.RANGE_PAD = 2            -- the client's melee range adds 2 to the size based part
M.FAR_SLACK = 4            -- extra room before the 3D distance alone is called too far
M.HEIGHT_FLAT_MARGIN = 2   -- flat room beyond the stick distance that still counts as "standing at the mob"

-- With stick distance 0 the client sticks at three quarters of its melee range for the spawn, and that range is
-- never below MIN_MELEE_RANGE (client docs/navigation.md). MaxRangeTo is the closest value the snapshot has, so
-- the default stick distance is taken as this share of max(max_range, MIN_MELEE_RANGE).
M.STICK_DEFAULT_SHARE = 0.75

M.CLOSING_MIN_UNITS = 2    -- the 3D distance must shrink by more than this ...
M.CLOSING_WINDOW_MS = 1000 -- ... within this window to count as closing in
M.CLOSING_MAX_SAMPLES = 32 -- bound on the samples kept (ten per second at the normal tick)

local function distance3d(me, f)
  if not (me.x and me.y and me.z and f.x and f.y and f.z) then return nil end
  local dx, dy, dz = me.x - f.x, me.y - f.y, me.z - f.z
  return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- The player's 3D distance to a target as the engine and the watchdog measure it: its flat distance (Spawn.Distance,
-- x/y only) with the height gap added, so a mob up or down a steep hill is not taken as near. Without a height for
-- either side, the flat distance as it is; without a flat distance, nil.
function M.distance(me, t)
  local flat = t.distance
  if not flat then return nil end
  if not (me.z and t.z) then return flat end
  local dz = t.z - me.z
  return math.sqrt(flat * flat + dz * dz)
end

local function melee_range(f)
  return math.max(f.max_range or 0, M.MIN_MELEE_RANGE)
end

-- Whether the player stands within the mob's melee reach (3D), where the mob has no reason to move.
function M.in_reach(me, f)
  local d = M.distance(me, f)
  return d ~= nil and d <= melee_range(f) + M.RANGE_PAD
end

local function stick_reach(f, cfg)
  local wanted = cfg.stick_distance or 0
  if wanted > 0 then return wanted end
  return melee_range(f) * M.STICK_DEFAULT_SHARE
end

local function within(at, now, window)
  return at ~= nil and now - at >= 0 and now - at <= window
end

local function swung_recently(f, ev, now)
  return ev ~= nil and within(ev.swing[f.id], now, M.HIT_WINDOW_MS)
end

-- Rule 2: moments in which nothing is judged. Auto attack that is not on yet does not count here: the engine only
-- turns it on within the attack range, so a mob too far or too high from the start must still be judged on its
-- geometry. Only the swing based "silent" waits for auto attack (see silent()). A player who is not standing (sitting,
-- ducking, feigning, looting) cannot swing at all, which says nothing about the mob.
local function not_judged(me, now, ctx)
  if me.casting or me.feigned or me.dead then return true end
  if me.standing == false or me.sitting or me.ducking then return true end
  return ctx.fight_since == nil or now - ctx.fight_since < M.GRACE_MS
end

local function told_far(f, ev, now)
  return ev ~= nil and within(ev.told_far[f.id], now, M.TOO_FAR_RECENT_MS)
end

local function beyond_range(me, f)
  local d = distance3d(me, f) or f.distance
  return d ~= nil and d > melee_range(f) + M.RANGE_PAD + M.FAR_SLACK
end

-- The flat distance is already at the stick spot and the height gap is the larger part of the 3D distance.
local function height_problem(me, f, cfg)
  if f.distance == nil or me.z == nil or f.z == nil then return false end
  local gap = math.abs(me.z - f.z)
  return f.distance <= stick_reach(f, cfg) + M.HEIGHT_FLAT_MARGIN and gap > f.distance
end

local function silent(me, f, ev, now, ctx)
  if not (ev and ev.known and ctx.melee and me.combat) then return false end
  local since = math.max(ev.swing[f.id] or ctx.fight_since, ctx.fight_since)
  return now - since >= M.SILENT_MS
end

-- Rules 3 to 6 (plan 3.1 b): the reason the mob cannot be hit, or nil.
local function reason(me, f, ev, now, cfg, ctx)
  if f.los == false then return "sight" end
  if told_far(f, ev, now) or beyond_range(me, f) then
    return height_problem(me, f, cfg) and "height" or "far"
  end
  if silent(me, f, ev, now, ctx) then return "silent" end
  return nil
end

-- A swing on the mob proves it can be hit, unless the mob is out of sight. The client's own melee check (CanIHit) needs
-- the same line of sight as Spawn.LineOfSight, so with none it sends no swing of the player's auto attack at all; a
-- swing on the mob then came from the server alone: a riposte, a proc, a skill. OP_Damage carries no mark that tells
-- a riposte from an auto attack swing (both are the weapon's type), so the sight wins over the swings.
local function proven_hit(f, ev, now)
  return f.los ~= false and swung_recently(f, ev, now)
end

function M.assess(me, f, ev, now, cfg, ctx)
  cfg, ctx = cfg or {}, ctx or {}
  if proven_hit(f, ev, now) then return "ok" end
  if not_judged(me, now, ctx) then return "ok" end
  local bad = reason(me, f, ev, now, cfg, ctx)
  if bad == nil then return "ok" end
  if ctx.closing then return "closing" end
  return bad
end

function M.new_track()
  return { id = nil, samples = {} }
end

local function drop_old(samples, now)
  while #samples > 0 and (now - samples[1].at > M.CLOSING_WINDOW_MS or #samples > M.CLOSING_MAX_SAMPLES) do
    table.remove(samples, 1)
  end
end

-- True when the 3D distance to the same mob shrank by more than CLOSING_MIN_UNITS within CLOSING_WINDOW_MS and
-- the stick's walk is not stuck: the stick is still walking up, or the mob runs and we chase it.
function M.closing(track, f_id, distance3d_now, now, stuck)
  if f_id ~= track.id or distance3d_now == nil then
    track.id, track.samples = f_id, {}
    if distance3d_now == nil then return false end
  end
  local samples = track.samples
  samples[#samples + 1] = { at = now, distance = distance3d_now }
  drop_old(samples, now)
  if stuck == true then return false end
  return samples[1].distance - distance3d_now > M.CLOSING_MIN_UNITS
end

return M
