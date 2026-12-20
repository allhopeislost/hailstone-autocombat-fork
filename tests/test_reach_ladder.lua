local ladder = require('lib.reach_ladder')

local MOB = 9
local AFTER_MS = 4000
local CLOSE = 3
local TICK_MS = 100

local function cfg(behind)
  return { after_ms = AFTER_MS, close = CLOSE, behind = behind or false }
end

local function ctx(extra)
  local c = { fight_id = MOB, assist = false, partial = false, pet_hunt = false, stick_on = true,
    manual_move = false, stick_active = true, stick_target = MOB, move_stuck = false, walk_arrived = false,
    only_hater = true, forced = false }
  for k, v in pairs(extra or {}) do c[k] = v end
  return c
end

-- Feeds the same verdict from `from` to `to` (inclusive) every tick; returns the actions with their times.
local function run(st, verdict, from, to, c, conf)
  local out = {}
  local now = from
  while now <= to do
    local act = ladder.step(st, verdict, now, conf or cfg(), c or ctx())
    if act then out[#out + 1] = { at = now, act = act } end
    now = now + TICK_MS
  end
  return out
end

local function kinds(out)
  local list = {}
  for _, entry in ipairs(out) do list[#list + 1] = entry.act.kind end
  return table.concat(list, ",")
end

-- Time of the first action after the confirmation at 0.
local CONFIRM = AFTER_MS
-- A whole round without walking time: confirm, then RETRY_MS between the rungs, walk takes WALK_MS.
local ROUND_END = CONFIRM + 3 * ladder.RETRY_MS + ladder.WALK_MS

case("reach ladder: nothing before after_ms, closer exactly then", function()
  local st = ladder.new()
  local out = run(st, "far", 0, CONFIRM - TICK_MS)
  eq(#out, 0, "no action while confirming")
  local act = ladder.step(st, "far", CONFIRM, cfg(), ctx())
  eq(act and act.kind, "closer", "first rung")
  eq(act.reason, "far", "reason")
  eq(act.distance, CLOSE, "closer distance")
  eq(act.behind, false, "user's behind kept")
end)

case("reach ladder: manual move and closing restart the confirm clock", function()
  local st = ladder.new()
  run(st, "sight", 0, 2000)
  eq(ladder.step(st, "sight", 2100, cfg(), ctx({ manual_move = true })), nil, "manual move")
  eq(#run(st, "sight", 2200, 2100 + AFTER_MS - TICK_MS), 0, "clock restarted at the key press")
  eq(ladder.step(st, "sight", 2100 + AFTER_MS, cfg(), ctx()).kind, "walk", "confirmed after a full wait")

  st = ladder.new()
  run(st, "far", 0, 2000)
  eq(ladder.step(st, "closing", 2100, cfg(), ctx()), nil, "closing")
  eq(#run(st, "far", 2200, 2100 + AFTER_MS - TICK_MS), 0, "clock restarted while closing in")
  eq(ladder.step(st, "far", 2100 + AFTER_MS, cfg(), ctx()).kind, "closer", "confirmed after closing stopped")
end)

case("reach ladder: stuck stick skips the rest of the confirm wait", function()
  local st = ladder.new()
  run(st, "height", 0, 1000)
  eq(ladder.step(st, "height", 1100, cfg(), ctx({ move_stuck = true })).kind, "closer", "stuck confirms at once")
end)

case("reach ladder: rung order per reason with RETRY_MS between rungs", function()
  for _, reason in ipairs({ "far", "height" }) do
    local st = ladder.new()
    local out = run(st, reason, 0, ROUND_END)
    eq(kinds(out), "closer,flip,walk,walk_done,give_up", reason .. " order")
    eq(out[2].at - out[1].at, ladder.RETRY_MS, reason .. " wait before flip")
    eq(out[3].at - out[2].at, ladder.RETRY_MS, reason .. " wait before walk")
    eq(out[2].act.behind, true, reason .. " flip turns behind on")
    eq(out[2].act.distance, CLOSE, reason .. " flip keeps the close distance")
  end
  -- No sight: walking round is the only rung that really helps, so it comes first.
  local st = ladder.new()
  local out = run(st, "sight", 0, ROUND_END)
  -- No step closer: it does not bring sight, and at the close distance it only costs the facing.
  eq(kinds(out), "walk,walk_done,flip,give_up", "sight order")
  eq(out[1].at, CONFIRM, "sight walks at confirmation")
  eq(out[1].act.distance, ladder.WALK_DISTANCE, "walk distance")
  eq(out[3].at - out[2].at, ladder.RETRY_MS, "wait after the walk")
  eq(out[3].act.behind, true, "sight flip turns behind on")
  eq(out[4].at - out[3].at, ladder.RETRY_MS, "wait before the give-up")
  -- Silent: one step closer, then walk round before the other side.
  st = ladder.new()
  out = run(st, "silent", 0, ROUND_END)
  eq(kinds(out), "closer,walk,walk_done,flip,give_up", "silent order")
  eq(out[2].at - out[1].at, ladder.RETRY_MS, "silent wait before walk")
  eq(out[2].act.distance, ladder.WALK_DISTANCE, "silent walk distance")
  eq(out[4].at - out[3].at, ladder.RETRY_MS, "silent wait after the walk")
  eq(out[4].act.behind, true, "silent flip turns behind on")
end)

case("reach ladder: flip of a user who already stands behind", function()
  local st = ladder.new()
  local out = run(st, "far", 0, CONFIRM + ladder.RETRY_MS, ctx(), cfg(true))
  eq(out[1].act.behind, true, "closer keeps behind")
  eq(out[2].act.kind, "flip", "flip")
  eq(out[2].act.behind, false, "flip drops behind")
end)

case("reach ladder: assist skips the flip", function()
  local st = ladder.new()
  eq(kinds(run(st, "far", 0, ROUND_END, ctx({ assist = true }))), "closer,walk,walk_done,give_up", "far in assist")
  st = ladder.new()
  eq(kinds(run(st, "sight", 0, ROUND_END, ctx({ assist = true }))), "walk,walk_done,give_up", "sight in assist")
  st = ladder.new()
  eq(kinds(run(st, "silent", 0, ROUND_END, ctx({ assist = true }))), "closer,walk,walk_done,give_up",
    "silent in assist")
end)

-- A round of a step back and a walk round: each walk takes WALK_MS, the step back RETRY_MS more for the mob to follow.
local BACK_ROUND_END = ROUND_END + ladder.WALK_MS + 2 * ladder.RETRY_MS

case("reach ladder: no sight with the mob near and on the player steps back first", function()
  local st = ladder.new()
  local out = run(st, "sight", 0, BACK_ROUND_END, ctx({ back = true }))
  eq(kinds(out), "back,wait_follow,walk_done,walk,walk_done,flip,give_up", "sight near order")
  eq(out[1].at, CONFIRM, "steps back at confirmation")
  eq(out[1].act.distance, ladder.BACK_DISTANCE, "back distance")
  eq(out[2].at - out[1].at, ladder.WALK_MS, "stop at the walk deadline")
  eq(out[3].at - out[2].at, ladder.RETRY_MS, "wait for the mob before sticking")
  eq(out[4].at - out[3].at, ladder.RETRY_MS, "wait before the walk round")
  -- Not for the other reasons.
  for _, reason in ipairs({ "far", "height", "silent" }) do
    st = ladder.new()
    check(not kinds(run(st, reason, 0, BACK_ROUND_END, ctx({ back = true }))):find("back"), reason .. ": no back")
  end
end)

case("reach ladder: a step back ends on arrival, waits RETRY_MS for the mob, then sticks again", function()
  local st = ladder.new()
  eq(ladder.step(st, "sight", 0, cfg(), ctx({ back = true })), nil, "suspect")
  eq(ladder.step(st, "sight", CONFIRM, cfg(), ctx({ back = true })).kind, "back", "back rung")
  eq(ladder.step(st, "ok", CONFIRM + TICK_MS, cfg(), ctx()), nil, "the step back ignores the verdict")
  local arrived = CONFIRM + 2 * TICK_MS
  eq(ladder.step(st, "sight", arrived, cfg(), ctx({ walk_arrived = true })).kind, "wait_follow", "stop on arrival")
  eq(#run(st, "ok", arrived + TICK_MS, arrived + ladder.RETRY_MS - TICK_MS), 0, "waits for the mob to follow")
  local done = ladder.step(st, "sight", arrived + ladder.RETRY_MS, cfg(), ctx())
  eq(done and done.kind, "walk_done", "then sticks again")
  eq(done.distance, CLOSE, "at the close distance")
  -- The next rung (the walk round) a RETRY_MS later; an "ok" now ends the ladder instead.
  eq(ladder.step(st, "ok", arrived + ladder.RETRY_MS + TICK_MS, cfg(), ctx()), nil, "ok after the stick")
  eq(st.state, "ok", "the ladder is over")
  eq(ladder.fix(st), nil, "a step back leaves no stick placement to keep")
end)

case("reach ladder: a step back that no longer helps is skipped", function()
  local st = ladder.new()
  run(st, "sight", 0, CONFIRM - TICK_MS, ctx({ back = true }))
  -- Our stick is gone at confirmation: the free stick first; by the next rung the mob has left the player.
  eq(ladder.step(st, "sight", CONFIRM, cfg(), ctx({ back = true, stick_active = false })).kind, "restick", "restick")
  eq(ladder.step(st, "sight", CONFIRM + ladder.RETRY_MS, cfg(), ctx()).kind, "walk", "the walk round instead")
end)

case("reach ladder: assist never steps back", function()
  local st = ladder.new()
  eq(kinds(run(st, "sight", 0, ROUND_END, ctx({ assist = true, back = true }))), "walk,walk_done,give_up",
    "sight near in assist")
end)

case("reach ladder: ok keeps the fix that worked", function()
  local st = ladder.new()
  run(st, "far", 0, CONFIRM + ladder.RETRY_MS) -- closer, then flip
  eq(ladder.fix(st), nil, "no fix while still trying")
  eq(ladder.step(st, "ok", CONFIRM + ladder.RETRY_MS + TICK_MS, cfg(), ctx()), nil, "ok gives no action")
  local fix = ladder.fix(st)
  eq(fix and fix.distance, CLOSE, "fix distance")
  eq(fix and fix.behind, true, "fix is the flipped side")
  eq(#run(st, "ok", CONFIRM + ladder.RETRY_MS + 2 * TICK_MS, ROUND_END), 0, "nothing more while ok")
  check(ladder.fix(st) ~= nil, "fix stays while the fight target stays")
end)

case("reach ladder: walk ends on arrival and on WALK_MS", function()
  local st = ladder.new()
  run(st, "silent", 0, CONFIRM + TICK_MS) -- closer
  local start = CONFIRM + ladder.RETRY_MS
  eq(ladder.step(st, "silent", start, cfg(), ctx()).kind, "walk", "walk rung")
  eq(ladder.step(st, "ok", start + TICK_MS, cfg(), ctx()), nil, "walking ignores the verdict")
  local done = ladder.step(st, "silent", start + 2 * TICK_MS, cfg(), ctx({ walk_arrived = true }))
  eq(done and done.kind, "walk_done", "arrival ends the walk")
  eq(done.distance, CLOSE, "stick close again")
  eq(done.behind, false, "on the side tried")

  st = ladder.new()
  run(st, "silent", 0, CONFIRM + TICK_MS)
  ladder.step(st, "silent", start, cfg(), ctx())
  eq(#run(st, "silent", start + TICK_MS, start + ladder.WALK_MS - TICK_MS), 0, "walk runs until WALK_MS")
  eq(ladder.step(st, "silent", start + ladder.WALK_MS, cfg(), ctx()).kind, "walk_done", "timeout ends the walk")
end)

case("reach ladder: give up, cooldown and at most MAX_ROUNDS", function()
  local st = ladder.new()
  local now = 0
  local give_ups = 0
  for round = 1, ladder.MAX_ROUNDS do
    local out = run(st, "far", now, now + ROUND_END)
    eq(kinds(out), "closer,flip,walk,walk_done,give_up", "round " .. round)
    give_ups = give_ups + 1
    local gave = out[#out].at
    if round < ladder.MAX_ROUNDS then
      eq(#run(st, "far", gave + TICK_MS, gave + ladder.COOLDOWN_MS - TICK_MS), 0, "cooldown " .. round)
      now = gave + ladder.COOLDOWN_MS
    else
      now = gave + TICK_MS
    end
  end
  eq(give_ups, ladder.MAX_ROUNDS, "rounds")
  eq(#run(st, "far", now, now + 2 * ROUND_END + ladder.COOLDOWN_MS), 0, "silent after the last round")
end)

case("reach ladder: a new fight target starts clean", function()
  local st = ladder.new()
  run(st, "far", 0, CONFIRM)
  ladder.step(st, "ok", CONFIRM + TICK_MS, cfg(), ctx())
  check(ladder.fix(st) ~= nil, "fix on the first mob")
  local other = ctx({ fight_id = MOB + 1, stick_target = MOB + 1 })
  eq(ladder.step(st, "far", CONFIRM + 2 * TICK_MS, cfg(), other), nil, "new mob confirms again")
  eq(ladder.fix(st), nil, "fix dropped")
  local out = run(st, "far", CONFIRM + 3 * TICK_MS, 2 * CONFIRM + 2 * TICK_MS, other)
  eq(kinds(out), "closer", "ladder starts at the first rung")

  st = ladder.new()
  for round = 1, ladder.MAX_ROUNDS do run(st, "far", (round - 1) * 100000, (round - 1) * 100000 + ROUND_END) end
  eq(st.state, "done", "first mob used up")
  eq(kinds(run(st, "far", 500000, 500000 + CONFIRM, other)), "closer", "next mob gets its own rounds")
end)

case("reach ladder: partial, pet hunt and stick off never act", function()
  for _, extra in ipairs({ { partial = true }, { pet_hunt = true }, { stick_on = false } }) do
    local st = ladder.new()
    eq(#run(st, "sight", 0, ROUND_END, ctx(extra)), 0, "no action")
  end
end)

case("reach ladder: restick only after a confirmed bad verdict when our stick is gone", function()
  local st = ladder.new()
  local lost = ctx({ stick_active = false })
  eq(#run(st, "far", 0, CONFIRM - TICK_MS, lost), 0, "not right after the stick went")
  local act = ladder.step(st, "far", CONFIRM, cfg(), lost)
  eq(act.kind, "restick", "free restick first")
  eq(act.distance, nil, "user's own stick words")
  eq(ladder.step(st, "far", CONFIRM + ladder.RETRY_MS - TICK_MS, cfg(), lost), nil, "RETRY_MS after a restick")
  eq(ladder.step(st, "far", CONFIRM + ladder.RETRY_MS, cfg(), lost).kind, "closer",
    "restick costs no rung but is not repeated")

  st = ladder.new()
  local other = ctx({ stick_target = MOB + 5 })
  run(st, "far", 0, CONFIRM - TICK_MS, other)
  eq(ladder.step(st, "far", CONFIRM, cfg(), other).kind, "restick", "stick on another mob")

  st = ladder.new()
  local unknown = ctx({ stick_active = nil, stick_target = nil })
  run(st, "far", 0, CONFIRM - TICK_MS, unknown)
  eq(ladder.step(st, "far", CONFIRM, cfg(), unknown).kind, "closer", "unknown stick state is not lost")
end)

case("reach ladder: restick uses the kept fix", function()
  local st = ladder.new()
  run(st, "far", 0, CONFIRM)
  ladder.step(st, "ok", CONFIRM + TICK_MS, cfg(), ctx())
  local lost = ctx({ stick_active = false })
  local start = CONFIRM + 2 * TICK_MS
  local out = run(st, "far", start, start + AFTER_MS, lost)
  eq(kinds(out), "restick", "restick after the new confirm")
  eq(out[1].act.distance, CLOSE, "with the fix distance")
end)

case("reach ladder: manual move while acting waits for a new confirm", function()
  local st = ladder.new()
  run(st, "far", 0, CONFIRM) -- closer
  eq(ladder.step(st, "far", CONFIRM + TICK_MS, cfg(), ctx({ manual_move = true })), nil, "hand wins")
  local start = CONFIRM + 2 * TICK_MS
  eq(#run(st, "far", start, CONFIRM + TICK_MS + AFTER_MS - TICK_MS), 0, "confirm again")
  eq(ladder.step(st, "far", CONFIRM + TICK_MS + AFTER_MS, cfg(), ctx()).kind, "flip", "continues with the next rung")
end)

case("reach ladder: a change of bad reason does not restart the confirm clock", function()
  local st = ladder.new()
  local noise = { "far", "height", "silent", "sight" }
  local now = 0
  for tick = 1, CONFIRM // TICK_MS do
    eq(ladder.step(st, noise[tick % #noise + 1], now, cfg(), ctx()), nil, "confirming at " .. now)
    now = now + TICK_MS
  end
  local act = ladder.step(st, "far", now, cfg(), ctx())
  eq(act and act.kind, "closer", "confirmed after_ms after the first bad verdict")
  eq(now, CONFIRM, "no extra wait")
end)

local FLAPS = 20

local function flap(stuck)
  local st = ladder.new()
  local c = ctx({ move_stuck = stuck })
  local actions, last_at, min_gap = 0, nil, nil
  local now = 0
  for _ = 1, FLAPS do
    for _, entry in ipairs(run(st, "far", now, now + AFTER_MS, c)) do
      if entry.act.kind ~= "give_up" then actions = actions + 1 end
      if last_at then
        local gap = entry.at - last_at
        if not min_gap or gap < min_gap then min_gap = gap end
      end
      last_at = entry.at
    end
    now = now + AFTER_MS + TICK_MS
    ladder.step(st, "ok", now, cfg(), c)
    now = now + TICK_MS
  end
  return st, actions, min_gap
end

case("reach ladder: ok/bad flapping ends quiet with the fix kept", function()
  for _, stuck in ipairs({ false, true }) do
    local st, actions, min_gap = flap(stuck)
    local label = stuck and "stuck" or "not stuck"
    check(actions > 0, label .. ": acted at all")
    check(actions <= ladder.MAX_ROUNDS * 3, label .. ": at most MAX_ROUNDS ladders, got " .. actions)
    check(min_gap == nil or min_gap >= ladder.RETRY_MS, label .. ": RETRY_MS between actions, got "
      .. tostring(min_gap))
    eq(st.state, "done", label .. ": quiet for this mob")
    check(ladder.fix(st) ~= nil, label .. ": fix kept")
  end
end)

case("reach ladder: RETRY_MS holds after an ok and a quick new confirm", function()
  local st = ladder.new()
  local stuck = ctx({ move_stuck = true })
  run(st, "far", 0, CONFIRM) -- closer at CONFIRM
  ladder.step(st, "ok", CONFIRM + TICK_MS, cfg(), stuck)
  local out = run(st, "far", CONFIRM + 2 * TICK_MS, CONFIRM + ladder.RETRY_MS, stuck)
  eq(#out, 1, "one action")
  eq(out[1] and out[1].at, CONFIRM + ladder.RETRY_MS, "not before RETRY_MS")
end)

-- Beyond stick range for "far" and "height": walk the mesh first, then closer, no flip.
local FAR_AWAY = ladder.FAR_WALK_DISTANCE + 20
local IN_RANGE = ladder.FAR_WALK_DISTANCE - 20

case("reach ladder: far beyond stick range walks first", function()
  for _, reason in ipairs({ "far", "height" }) do
    local st = ladder.new()
    local c = ctx({ distance = FAR_AWAY })
    local out = run(st, reason, 0, CONFIRM + ladder.WALK_MS + 2 * ladder.RETRY_MS, c)
    eq(kinds(out), "walk,walk_done,closer,give_up", reason .. " far order")
    eq(out[1].at, CONFIRM, reason .. " walk at confirmation")
    eq(out[1].act.distance, ladder.WALK_DISTANCE, reason .. " walk distance")
    eq(out[2].at - out[1].at, ladder.WALK_MS, reason .. " walk runs WALK_MS")
    eq(out[3].at - out[2].at, ladder.RETRY_MS, reason .. " wait after the walk")
    eq(out[3].act.distance, CLOSE, reason .. " closer distance")
    eq(out[4].at - out[3].at, ladder.RETRY_MS, reason .. " wait before give up")
  end
end)

case("reach ladder: far walk ends on arrival", function()
  local st = ladder.new()
  local c = ctx({ distance = FAR_AWAY })
  eq(ladder.step(st, "far", 0, cfg(), c), nil, "suspect")
  eq(ladder.step(st, "far", CONFIRM, cfg(), c).kind, "walk", "walk first")
  local arrived = ctx({ distance = FAR_AWAY, walk_arrived = true })
  eq(ladder.step(st, "far", CONFIRM + TICK_MS, cfg(), arrived).kind, "walk_done", "arrival ends the walk")
  local done_at = CONFIRM + TICK_MS
  eq(#run(st, "far", done_at + TICK_MS, done_at + ladder.RETRY_MS - TICK_MS, c), 0, "RETRY_MS after the walk")
  eq(ladder.step(st, "far", done_at + ladder.RETRY_MS, cfg(), c).kind, "closer", "still bad: closer")
  eq(ladder.step(st, "far", done_at + 2 * ladder.RETRY_MS, cfg(), c).kind, "give_up", "then give up")
end)

case("reach ladder: distance within stick range or unknown keeps the old order", function()
  for _, distance in ipairs({ IN_RANGE, ladder.FAR_WALK_DISTANCE, false }) do
    local c = ctx({ distance = distance or nil })
    local label = tostring(distance or "nil")
    eq(kinds(run(ladder.new(), "far", 0, ROUND_END, c)), "closer,flip,walk,walk_done,give_up", "far " .. label)
  end
  eq(kinds(run(ladder.new(), "sight", 0, ROUND_END, ctx({ distance = FAR_AWAY }))),
    "walk,walk_done,flip,give_up", "sight far away keeps the sight order")
  eq(kinds(run(ladder.new(), "silent", 0, ROUND_END, ctx({ distance = FAR_AWAY }))),
    "closer,walk,walk_done,flip,give_up", "silent far away keeps the silent order")
  eq(kinds(run(ladder.new(), "far", 0, ROUND_END, ctx({ distance = FAR_AWAY, assist = true }))),
    "walk,walk_done,closer,give_up", "assist far away")
end)
