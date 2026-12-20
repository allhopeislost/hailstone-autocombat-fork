local verdict = require('lib.reach_verdict')

local NOW = 100000
local FIGHT_SINCE = NOW - 10000
local TICK_MS = 100

local function me(extra)
  local t = { x = 0, y = 0, z = 0, casting = false, feigned = false, dead = false, combat = true, moving = false }
  for k, v in pairs(extra or {}) do t[k] = v end
  return t
end

-- A mob in melee range on flat ground with sight, at flat distance 8.
local function mob(extra)
  local t = { id = 9, distance = 8, x = 8, y = 0, z = 0, max_range = 14, los = true }
  for k, v in pairs(extra or {}) do t[k] = v end
  return t
end

local function evidence(known)
  return { swing = {}, told_far = {}, known = known }
end

local function ctx(extra)
  local t = { fight_since = FIGHT_SINCE, closing = false, melee = true }
  for k, v in pairs(extra or {}) do t[k] = v end
  return t
end

local CFG = { stick_distance = 0 }

case("reach_verdict: a recent swing wins over any geometry but the sight", function()
  local ev = evidence(true)
  ev.swing[9] = NOW - 1000
  ev.told_far[9] = NOW - 500
  eq(verdict.assess(me(), mob({ x = 100, distance = 100 }), ev, NOW, CFG, ctx()), "ok", "far but swinging")
  eq(verdict.assess(me(), mob({ los = true }), ev, NOW, CFG, ctx()), "ok", "in sight and swinging")
  eq(verdict.assess(me(), mob({ los = nil }), ev, NOW, CFG, ctx({ melee = true })), "ok", "sight unknown, swinging")
  ev.swing[9] = NOW - verdict.HIT_WINDOW_MS - 1
  eq(verdict.assess(me(), mob({ x = 100, distance = 100 }), ev, NOW, CFG, ctx()), "far", "old swing does not count")
end)

-- Out of sight the client sends no auto attack swing, so a swing then came from the server alone (a riposte, a
-- proc, a skill): it does not prove the mob can be hit.
case("reach_verdict: no sight beats a recent swing", function()
  local ev = evidence(true)
  ev.swing[9] = NOW - 1000
  eq(verdict.assess(me(), mob({ los = false }), ev, NOW, CFG, ctx()), "sight", "a riposte out of sight")
  eq(verdict.assess(me(), mob({ los = false }), ev, NOW, CFG, ctx({ closing = true })), "closing", "still closing")
end)

case("reach_verdict: sight", function()
  eq(verdict.assess(me(), mob({ los = false }), evidence(true), NOW, CFG, ctx()), "sight", "los false")
  eq(verdict.assess(me(), mob({ los = false }), nil, NOW, CFG, ctx()), "sight", "los false without evidence")
  eq(verdict.assess(me(), mob({ los = nil }), nil, NOW, CFG, ctx()), "ok", "los unknown is not bad")
end)

case("reach_verdict: far by 3D distance or by the too far message", function()
  local limit = verdict.MIN_MELEE_RANGE + verdict.RANGE_PAD + verdict.FAR_SLACK
  eq(verdict.assess(me(), mob({ x = limit + 1, distance = limit + 1 }), nil, NOW, CFG, ctx()), "far", "3D far")
  eq(verdict.assess(me(), mob({ x = limit - 1, distance = limit - 1 }), nil, NOW, CFG, ctx()), "ok", "just inside")
  eq(verdict.assess(me(), mob({ max_range = 30, x = limit + 1, distance = limit + 1 }), nil, NOW, CFG, ctx()), "ok",
    "a big mob has a bigger range")
  local lost = me()
  lost.x = nil
  eq(verdict.assess(lost, mob({ distance = limit + 1 }), nil, NOW, CFG, ctx()), "far",
    "no position falls back on the flat distance")
  local ev = evidence(false)
  ev.told_far[9] = NOW - 1000
  eq(verdict.assess(me(), mob(), ev, NOW, CFG, ctx()), "far", "told too far")
  ev.told_far[9] = NOW - verdict.TOO_FAR_RECENT_MS - 1
  eq(verdict.assess(me(), mob(), ev, NOW, CFG, ctx()), "ok", "old too far message")
  ev.told_far[9], ev.told_far[10] = nil, NOW
  eq(verdict.assess(me(), mob(), ev, NOW, CFG, ctx()), "ok", "too far about another mob")
end)

case("reach_verdict: height when the flat distance is small and the gap is large", function()
  local hill = mob({ x = 10, distance = 10, z = 20 })
  eq(verdict.assess(me(), hill, nil, NOW, CFG, ctx()), "height", "default stick, steep hill")
  eq(verdict.assess(me(), hill, nil, NOW, { stick_distance = 5 }, ctx()), "far", "flat well beyond a short stick")
  eq(verdict.assess(me(), mob({ x = 10, distance = 10, z = 5 }), nil, NOW, CFG, ctx()), "ok", "mild slope")
  local ev = evidence(false)
  ev.told_far[9] = NOW
  eq(verdict.assess(me(), mob({ x = 4, distance = 4, z = 6 }), ev, NOW, CFG, ctx()), "height",
    "told too far with a small height lead")
  eq(verdict.assess(me(), mob({ x = 4, distance = 4, z = 2 }), ev, NOW, CFG, ctx()), "far",
    "told too far on flat ground")
end)

case("reach_verdict: silent only with the evidence channel, melee and auto attack on", function()
  local ev = evidence(true)
  eq(verdict.assess(me(), mob(), ev, NOW, CFG, ctx()), "silent", "no swing in the whole fight")
  ev.swing[9] = NOW - verdict.SILENT_MS - 1
  eq(verdict.assess(me(), mob(), ev, NOW, CFG, ctx()), "silent", "last swing too old")
  eq(verdict.assess(me(), mob(), evidence(false), NOW, CFG, ctx()), "ok", "no evidence channel")
  eq(verdict.assess(me(), mob(), nil, NOW, CFG, ctx()), "ok", "no evidence table")
  eq(verdict.assess(me(), mob(), ev, NOW, CFG, ctx({ melee = false })), "ok", "not a melee fight")
  local young = ctx({ fight_since = NOW - verdict.SILENT_MS + 1 })
  eq(verdict.assess(me(), mob(), evidence(true), NOW, CFG, young), "ok", "fight younger than the silent time")
end)

case("reach_verdict: not judged while casting, feigned, dead or in grace, with or without auto attack", function()
  local bad = mob({ los = false })
  eq(verdict.assess(me({ casting = true }), bad, nil, NOW, CFG, ctx()), "ok", "casting")
  eq(verdict.assess(me({ feigned = true }), bad, nil, NOW, CFG, ctx()), "ok", "feigned")
  eq(verdict.assess(me({ dead = true }), bad, nil, NOW, CFG, ctx()), "ok", "dead")
  eq(verdict.assess(me(), bad, nil, NOW, CFG, ctx({ fight_since = NOW - verdict.GRACE_MS + 1 })), "ok", "grace")
  local unknown = ctx()
  unknown.fight_since = nil
  eq(verdict.assess(me(), bad, nil, NOW, CFG, unknown), "ok", "unknown fight start")
  eq(verdict.assess(me({ combat = false }), bad, nil, NOW, CFG, ctx({ fight_since = NOW - verdict.GRACE_MS + 1 })),
    "ok", "grace before auto attack")
  eq(verdict.assess(me({ combat = false }), bad, nil, NOW, CFG, ctx({ melee = false })), "sight",
    "no auto attack expected")
end)

case("reach_verdict: auto attack not on yet still judges the geometry after the grace", function()
  local off = me({ combat = false })
  local limit = verdict.MIN_MELEE_RANGE + verdict.RANGE_PAD + verdict.FAR_SLACK
  eq(verdict.assess(off, mob({ los = false }), nil, NOW, CFG, ctx()), "sight", "no sight")
  eq(verdict.assess(off, mob({ x = limit + 1, distance = limit + 1 }), nil, NOW, CFG, ctx()), "far", "too far")
  eq(verdict.assess(off, mob({ x = 10, distance = 10, z = 20 }), nil, NOW, CFG, ctx()), "height", "steep hill")
  eq(verdict.assess(off, mob(), nil, NOW, CFG, ctx()), "ok", "otherwise fine")
  eq(verdict.assess(off, mob({ los = false }), nil, NOW, CFG, ctx({ closing = true })), "closing", "closing in")
end)

case("reach_verdict: silent still needs auto attack on", function()
  local ev = evidence(true)
  eq(verdict.assess(me({ combat = false }), mob(), ev, NOW, CFG, ctx()), "ok", "auto attack off, no swings")
  eq(verdict.assess(me(), mob(), ev, NOW, CFG, ctx()), "silent", "auto attack on, no swings")
end)

case("reach_verdict: a bad verdict while closing in is closing; ok stays ok", function()
  eq(verdict.assess(me(), mob({ los = false }), nil, NOW, CFG, ctx({ closing = true })), "closing", "bad")
  eq(verdict.assess(me(), mob(), nil, NOW, CFG, ctx({ closing = true })), "ok", "fine")
end)

local function walk(track, id, from, step, ticks, stuck)
  local result
  for n = 0, ticks do
    result = verdict.closing(track, id, from - step * n, NOW + n * TICK_MS, stuck)
  end
  return result
end

case("reach_verdict: closing on a shrinking distance", function()
  local track = verdict.new_track()
  check(not verdict.closing(track, 9, 30, NOW, false), "one sample says nothing")
  check(walk(verdict.new_track(), 9, 30, 1, 10, false), "ten units in a second")
  check(walk(verdict.new_track(), 9, 30, 1, 10, nil), "stuck unknown counts as not stuck")
  check(not walk(verdict.new_track(), 9, 30, 1, 10, true), "stuck")
  check(not walk(verdict.new_track(), 9, 30, 0, 10, false), "standing still")
  check(not walk(verdict.new_track(), 9, 30, -1, 10, false), "growing")
end)

case("reach_verdict: closing ignores a slow drift and long runs stay bounded", function()
  local slow = verdict.CLOSING_MIN_UNITS / 20
  check(not walk(verdict.new_track(), 9, 30, slow, 50, false), "slow drift over five seconds")
  local track = verdict.new_track()
  walk(track, 9, 1000, 1, 500, false)
  check(#track.samples <= verdict.CLOSING_MAX_SAMPLES, "samples bounded")
  local burst = verdict.new_track()
  for n = 1, 100 do verdict.closing(burst, 9, 30 - n, NOW, false) end
  check(#burst.samples <= verdict.CLOSING_MAX_SAMPLES, "samples bounded at one time stamp")
end)

case("reach_verdict: a new mob resets the closing track", function()
  local track = verdict.new_track()
  walk(track, 9, 30, 1, 5, false)
  check(not verdict.closing(track, 10, 10, NOW + 6 * TICK_MS, false), "new mob starts clean")
  eq(#track.samples, 1, "only the new sample")
  eq(track.id, 10, "track follows the new mob")
  check(not verdict.closing(track, 10, nil, NOW + 7 * TICK_MS, false), "no distance")
end)

case("reach_verdict: not judged while the player is not standing (ducking, sitting, looting)", function()
  local bad = mob({ los = false })
  eq(verdict.assess(me({ standing = false, ducking = true }), bad, nil, NOW, CFG, ctx()), "ok", "ducking")
  eq(verdict.assess(me({ sitting = true }), bad, nil, NOW, CFG, ctx()), "ok", "sitting")
  eq(verdict.assess(me({ standing = false }), bad, nil, NOW, CFG, ctx()), "ok", "another stance")
  eq(verdict.assess(me({ standing = true }), bad, nil, NOW, CFG, ctx()), "sight", "standing: judged")
end)
