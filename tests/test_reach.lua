local reach = require('lib.reach')
local verdict = require('lib.reach_verdict')
local fake = require('fake')

local MOB, OTHER = 9, 12
local NOW = 100000
local WALK_NEAR = 2
local TICK_MS = 500
local MAX_TICKS = 1000 -- far more than every round of the ladder takes

local function mob(id) return { id = id } end

local function settings(extra)
  local s = { mode = "full", style = "full", general = { reposition = true, stick = true } }
  for k, v in pairs(extra or {}) do s[k] = v end
  return s
end

-- A state watching MOB with a walk round to it.
local function walking()
  local st = reach.new()
  st.id = MOB
  st.walk = { distance = WALK_NEAR, at = NOW, seen = false }
  st.busy = true
  return st
end

case("reach: the 3D distance adds the height gap to the flat distance", function()
  eq(verdict.distance({ z = 0 }, { distance = 3, z = 4 }), 5, "flat 3, up 4")
  eq(verdict.distance({}, { distance = 3, z = 4 }), 3, "no height: the flat distance")
  eq(verdict.distance({ z = 0 }, { z = 4 }), nil, "no flat distance: none")
end)

case("reach: the step back's point lies BACK_DISTANCE straight away from the mob, at the player's height", function()
  local ladder = require('lib.reach_ladder')
  local p = reach.back_point({ x = 10, y = 20, z = 5 }, { x = 13, y = 24, z = -3 })
  -- From the mob (13, 24) to the player (10, 20): (-3, -4), length 5; BACK_DISTANCE further on that line.
  local scale = ladder.BACK_DISTANCE / 5
  eq(p.x, 10 - 3 * scale, "x away from the mob")
  eq(p.y, 20 - 4 * scale, "y away from the mob")
  eq(p.z, 5, "the player's own height")
  eq(reach.back_point({ x = 1, y = 1, z = 0 }, { x = 1, y = 1, z = 9 }), nil, "one spot on the flat: no way away")
  eq(reach.back_point({ x = 1, y = 1, z = 0 }, { x = 1 + reach.BACK_MIN_SPLIT / 2, y = 1 }), nil, "nearly one spot")
  eq(reach.back_point({ x = 1, y = 1 }, { x = 5, y = 1 }), nil, "no height of mine: none")
end)

case("reach: within the mob's melee reach is its melee range plus the client's pad, in 3D", function()
  local range = verdict.MIN_MELEE_RANGE + verdict.RANGE_PAD
  check(verdict.in_reach({ z = 0 }, { distance = range, z = 0, max_range = 0 }), "at the edge")
  check(not verdict.in_reach({ z = 0 }, { distance = range + 1, z = 0 }), "past it")
  check(not verdict.in_reach({ z = 0 }, { distance = 1, z = range + 1 }), "above it")
  check(verdict.in_reach({ z = 0 }, { distance = 30, z = 0, max_range = 30 }), "a big mob reaches further")
  check(not verdict.in_reach({}, {}), "no distance: not in reach")
end)

case("reach: the marks leave a mob for now, unless it is the only one; they expire", function()
  local st = reach.new()
  local mobs = { mob(MOB), mob(OTHER) }
  eq(reach.only_one(st, mobs, MOB), false, "another mob may be fought")
  reach.leave(st, MOB, NOW)
  eq(#reach.reachable(st, mobs), 1, "the left mob is out")
  eq(reach.reachable(st, mobs)[1].id, OTHER, "the other one stays")
  eq(reach.reachable(st, { mob(MOB) })[1].id, MOB, "never none: the only mob stays")
  eq(reach.only_one(st, mobs, OTHER), true, "the other is the only one not left")
  local alive = function() return true end
  reach.expire(st, NOW + reach.UNREACHABLE_MS - 1, alive)
  check(st.unreachable[MOB], "kept before its time is up")
  reach.expire(st, NOW + reach.UNREACHABLE_MS, alive)
  eq(st.unreachable[MOB], nil, "gone when its time is up")
  st.told[MOB] = true
  reach.leave(st, MOB, NOW)
  reach.expire(st, NOW, function() return false end)
  eq(next(st.unreachable), nil, "a dead mob: no mark")
  eq(next(st.told), nil, "a dead mob: nothing told")
end)

case("reach: a new zone forgets the state and the marks; the first zone and the same zone keep them", function()
  local st = walking()
  reach.leave(st, OTHER, NOW)
  reach.zone(st, "a")
  check(st.walk and st.unreachable[OTHER], "the first zone seen: kept")
  reach.zone(st, "a")
  check(st.walk and st.unreachable[OTHER], "the same zone: kept")
  reach.zone(st, "b")
  eq(st.walk, nil, "a new zone: no walk")
  eq(st.id, 0, "a new zone: no mob")
  eq(next(st.unreachable), nil, "a new zone: no marks")
  eq(st.zone, "b", "the new zone is kept")
end)

case("reach: a walk round is kept only while the ladder drives it, to the mob it goes to", function()
  local st = walking()
  check(reach.walks_to(st, MOB), "walks to the mob")
  eq(reach.walk(st, settings(), MOB, false).distance, WALK_NEAR, "driven: kept")
  for what, given in pairs({
      ["another mob"] = { settings(), OTHER, false },
      ["pet hunt"] = { settings(), MOB, true },
      ["Manual partial"] = { settings({ mode = "manual", style = "partial" }), MOB, false },
      ["stick off"] = { settings({ general = { reposition = true, stick = false } }), MOB, false } }) do
    st = walking()
    eq(reach.walk(st, given[1], given[2], given[3]), nil, what .. ": dropped")
    eq(st.busy, false, what .. ": not repositioning")
  end
  st = walking()
  st.walk.seen = true
  reach.walk_let_go(st, NOW + 1)
  eq(st.walk.at, NOW + 1, "let go: the start allowance again")
  eq(st.walk.seen, false, "let go: not seen walking yet")
end)

case("reach: auto attack may go on within the 3D attack range, or while the watchdog works on the mob", function()
  local st = reach.new()
  local me = { z = 0 }
  local limit = verdict.MIN_MELEE_RANGE + reach.ATTACK_SLACK
  check(reach.may_attack(st, settings(), me, { id = MOB, distance = limit, z = 0 }), "at the limit")
  check(not reach.may_attack(st, settings(), me, { id = MOB, distance = limit + 1, z = 0 }), "past it")
  st.id, st.busy = MOB, true
  check(reach.may_attack(st, settings(), me, { id = MOB, distance = limit + 1, z = 0 }), "repositioning")
  check(not reach.may_attack(st, settings({ general = {} }), me, { id = MOB, distance = limit + 1, z = 0 }),
    "not with reposition off")
end)

-- Ticks the watchdog on a mob round a corner until it gives up; returns the give-up action.
local function give_up(ctx_extra, mode)
  local st = reach.new()
  local s = settings({ mode = mode or "full" })
  s.general.reposition_after, s.general.reposition_close, s.general.stick_distance = 0, 3, 0
  local f = fake.spawn({ id = MOB, name = "a gnoll", los = false })
  local w = fake.world({ haters = { f }, target = f })
  local ctx = { standing = true, stick_sent = true, fought = { f } }
  for k, v in pairs(ctx_extra or {}) do ctx[k] = v end
  for _ = 1, MAX_TICKS do
    w.now = w.now + TICK_MS
    w.nav_active = false
    local act = reach.watch(st, w, s, f, ctx)
    if act and act.kind == "give_up" then return act, st, w end
  end
end

case("reach: a give-up tells the player, leaves the mob only with others to fight, skips Hunter's mob", function()
  local act, st = give_up()
  check(act and act.tell, "tells the player")
  check(not act.left and not act.skip, "the only mob: kept")
  eq(st.gave_up, MOB, "marked as given up")
  check(st.told[MOB], "told")
  act, st = give_up({ fought = { mob(MOB), mob(OTHER) } })
  check(act.left and st.unreachable[MOB], "another mob: left for now")
  act = give_up({ fought = { mob(MOB), mob(OTHER) }, forced = true })
  check(not act.left, "forced: kept")
  act = give_up({ fought = { mob(MOB), mob(OTHER) } }, "assist")
  check(not act.left, "assist: kept")
  act = give_up({ hunted = true }, "hunter")
  check(act.skip and not act.left, "Hunter's mob off the list: skipped")
end)

case("reach: the log line and the words", function()
  eq(reach.describe({ kind = "closer", reason = "far" }, { name = "a gnoll" }),
    "Cannot hit a gnoll (too far): moving closer", "the log line")
  eq(reach.words("sight"), "not in sight", "a reason")
end)
