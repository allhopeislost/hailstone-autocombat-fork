-- Auto Combat: the reach watchdog (general.reposition), the engine's one door to the verdict (lib/reach_verdict.lua)
-- and the ladder (lib/reach_ladder.lua). It gathers their inputs, keeps the watchdog's state for the fight target and
-- its marks across fight targets, and hands back the ladder's next action with the status line. It sends nothing:
-- the engine carries the action out through io. No mq, no io, no globals. All times are milliseconds.
local reach_verdict = require('lib.reach_verdict')
local reach_ladder = require('lib.reach_ladder')

local M = {}

local MS_PER_SECOND = 1000

-- Auto attack goes on within the target's MaxRangeTo plus this slack (the server decides whether a swing lands).
M.ATTACK_SLACK = 10
M.UNREACHABLE_MS = 30000 -- a mob given up on while other mobs are on the player is left this long
-- A walk round not yet seen running counts as ended only after this, so a snapshot read before the client started it
-- is not taken as an arrival.
M.WALK_START_MS = 1000
-- The client's /nav to a point is done within this (docs/navigation.md): a step back that got this near is over.
M.BACK_ARRIVED = 2
-- Player and mob closer than this on the flat give no way to call "away"; there is no step back then.
M.BACK_MIN_SPLIT = 0.1

-- The verdict's reasons and the ladder's actions in plain words, for the log and the status.
local REASONS = {
  sight = "not in sight",
  far = "too far",
  height = "too far above or below",
  silent = "no swings land",
}
local DOING = {
  restick = "sticking again",
  closer = "moving closer",
  flip = "trying the other side",
  walk = "walking round over the mesh",
  back = "stepping back",
  wait_follow = "waiting for the mob to follow",
  walk_done = "the walk is over, sticking again",
  give_up = "giving up for now",
}
-- The actions that send a /stick.
M.STICKS = { restick = true, closer = true, flip = true, walk_done = true }

-- The state for one fight target, started over: the ladder, the closing-in track, the mob they belong to (0: none),
-- when the watchdog first saw it, whether it moves the player now, its walk round over the mesh (nil, or { distance,
-- at, seen, back }: how near, when it was sent or let go after a hold, whether the client was seen walking it; always
-- to the mob `id`; a step back has `back`, the point { x, y, z } it walks to, instead), and the mob it last gave up
-- on. During the follow wait only { waiting = true } remains in walk.
function M.reset(st)
  st.ladder = reach_ladder.new()
  st.track = reach_verdict.new_track()
  st.id, st.since, st.busy = 0, nil, false
  st.walk = nil
  st.gave_up = 0
end

-- Everything forgotten: the state for the fight target, and the marks across fight targets (the mobs left for now as
-- out of reach, id -> until; the mobs the player was told it cannot reach, id -> true). The zone is kept.
function M.forget(st)
  M.reset(st)
  st.unreachable, st.told = {}, {}
end

function M.new()
  local st = { zone = nil } -- the zone the spawn numbers belong to
  M.forget(st)
  return st
end

-- Spawn numbers start over in each zone: in a new zone the state and the marks on the old zone's numbers go.
function M.zone(st, zone)
  if st.zone == zone then return end
  if st.zone ~= nil then M.forget(st) end
  st.zone = zone
end

-- Drops the marks that are over: the time is up, or the mob is dead or gone (`alive(id)`). Keeps the tables bounded.
function M.expire(st, now, alive)
  for id, until_ms in pairs(st.unreachable) do
    if until_ms <= now or not alive(id) then st.unreachable[id] = nil end
  end
  for id in pairs(st.told) do
    if not alive(id) then st.told[id] = nil end
  end
end

-- The mobs of `mobs` not left as out of reach; all of them when that would leave none, so a fight never stalls on a
-- mob that is the only one left.
function M.reachable(st, mobs)
  local out = {}
  for _, x in ipairs(mobs) do
    if not st.unreachable[x.id] then out[#out + 1] = x end
  end
  if #out == 0 then return mobs end
  return out
end

-- No mob of `mobs` (the ones that may be fought) takes mob f_id's place: each is f_id or left as out of reach.
function M.only_one(st, mobs, f_id)
  for _, x in ipairs(mobs) do
    if x.id ~= f_id and not st.unreachable[x.id] then return false end
  end
  return true
end

-- Leaves mob id for now: the other mobs on the player are fought first.
function M.leave(st, id, now)
  st.unreachable[id] = now + M.UNREACHABLE_MS
end

-- The words for a verdict's reason.
function M.words(reason)
  return REASONS[reason] or reason
end

-- The log line for action `act` on fight target f.
function M.describe(act, f)
  return string.format("Cannot hit %s (%s): %s", f.name or "?", M.words(act.reason), DOING[act.kind] or act.kind)
end

-- The stick placement the watchdog found for mob f_id, so a stick sent again does not put the setting's one back.
function M.fix(st, s, f_id)
  if not s.general.reposition or st.id ~= f_id then return nil end
  return reach_ladder.fix(st.ladder)
end

-- Whether the watchdog works on mob f_id: it moves the player for it, or holds a fix for it. Auto attack may then go
-- on beyond the attack range, so the swings can tell whether the mob can be hit after all.
function M.fixing(st, s, f_id)
  if not s.general.reposition or st.id ~= f_id then return false end
  return st.busy or reach_ladder.fix(st.ladder) ~= nil
end

-- Whether auto attack may go on at target t: within the attack range (3D), or the watchdog works on it.
function M.may_attack(st, s, me, t)
  local d = reach_verdict.distance(me, t)
  if d ~= nil and d <= (t.max_range or reach_verdict.MIN_MELEE_RANGE) + M.ATTACK_SLACK then return true end
  return M.fixing(st, s, t.id)
end

-- Whether the walk round goes to mob f_id (pure).
function M.walks_to(st, f_id)
  return st.walk ~= nil and st.id == f_id
end

-- The point a step back walks to: BACK_DISTANCE from the player straight away from mob f on the flat, at the player's
-- own height (the walk over the mesh finds the ground). nil without positions, or with the two (nearly) on one spot.
function M.back_point(me, f)
  if not (me.x and me.y and me.z and f.x and f.y) then return nil end
  local dx, dy = me.x - f.x, me.y - f.y
  local split = math.sqrt(dx * dx + dy * dy)
  if split < M.BACK_MIN_SPLIT then return nil end
  local scale = reach_ladder.BACK_DISTANCE / split
  return { x = me.x + dx * scale, y = me.y + dy * scale, z = me.z }
end

-- The mode allowed to reposition the player, or nil: reposition and stick on, not pet hunt, not Manual partial.
function M.movement_mode(s, pet_hunt)
  local partial = s.mode == "manual" and s.style == "partial"
  if s.general.reposition and s.general.stick and not pet_hunt and not partial then return s.mode end
end

-- The walk round to mob f_id, or nil. A walk to another mob, or one the ladder no longer drives, is forgotten; the
-- engine then stops the client's walk.
function M.walk(st, s, f_id, pet_hunt)
  if st.walk and (st.id ~= f_id or not M.movement_mode(s, pet_hunt)) then
    st.walk, st.busy = nil, false
  end
  return st.walk
end

-- The walk round was held for a cast: the client may still read it as stopped this tick, so it gets its start
-- allowance again before a stopped walk counts as an arrival.
function M.walk_let_go(st, now)
  if st.walk then st.walk.at, st.walk.seen = now, false end
end

-- Whether the player got to where walk goes: within the close distance d3 of the mob, or for a step back at its point.
local function got_there(walk, me, s, d3)
  local p = walk.back
  if not p then return d3 ~= nil and d3 <= s.general.reposition_close end
  if not (me.x and me.y) then return false end
  local dx, dy = me.x - p.x, me.y - p.y
  return math.sqrt(dx * dx + dy * dy) <= M.BACK_ARRIVED
end

-- The walk round (or step back) is over: the client stopped walking (after it was seen walking, or once it had time to
-- start), or the player got there.
local function arrived(st, world, s, d3)
  local walk = st.walk
  if not walk or walk.waiting then return false end
  if got_there(walk, world.me, s, d3) then return true end
  if world.nav_active then
    walk.seen = true
    return false
  end
  return walk.seen or world.now - walk.at >= M.WALK_START_MS
end

-- The step back's point for fight target f, or nil when it cannot help: the mob is not on the player (ctx.hater), is
-- known to be rooted (it cannot follow; unknown counts as free), the player is not within its melee reach (it already
-- has to come to the player), or there is no way away.
local function back_from(me, f, ctx)
  if not ctx.hater or f.rooted == true or not reach_verdict.in_reach(me, f) then return nil end
  return M.back_point(me, f)
end

-- The verdict's and the ladder's inputs for fight target f: verdict cfg, verdict ctx, ladder cfg, ladder ctx, and the
-- step back's point (nil: none).
local function inputs(st, world, s, f, ctx)
  local me, g, stick = world.me, s.general, world.stick or {}
  -- Our stick runs while we sent one and the client does not say it is off (unknown counts as running).
  local our_stick = ctx.stick_sent and stick.active ~= false
  local d3 = reach_verdict.distance(me, f)
  local back = back_from(me, f, ctx)
  local verdict_ctx = {
    fight_since = st.since,
    melee = g.attack == true,
    closing = reach_verdict.closing(st.track, f.id, d3, world.now, world.move_stuck),
  }
  local ladder_cfg = { after_ms = g.reposition_after * MS_PER_SECOND, close = g.reposition_close, behind = g.behind }
  local ladder_ctx = {
    fight_id = f.id,
    assist = s.mode == "assist",
    partial = ctx.partial,
    pet_hunt = ctx.pet_hunt,
    stick_on = g.stick == true,
    manual_move = me.moving == true and not our_stick and not ctx.walk_sent,
    stick_active = stick.active,
    stick_target = stick.target,
    move_stuck = world.move_stuck == true,
    distance = d3,
    walk_arrived = arrived(st, world, s, d3),
    back = back ~= nil,
  }
  return { stick_distance = g.stick_distance }, verdict_ctx, ladder_cfg, ladder_ctx, back
end

-- What a give-up on fight target f means; the flags tell the engine. `tell`: the player has not heard of it yet for
-- this mob. A forced mob, Assist's mob and the only mob on the player are never dropped: the ladder's rounds go on and
-- the status reports it. `skip`: Hunter's mob that never came onto the list (ctx.hunted), skipped like a hunt given up
-- on. `left`: with other mobs on the player (ctx.fought, the ones that may be fought), this one is left for
-- UNREACHABLE_MS. Auto Combat never pauses for it.
local function give_up(st, s, f, act, now, ctx)
  st.busy = false -- nothing moves the player any more this round
  st.gave_up = f.id
  act.tell = not st.told[f.id]
  st.told[f.id] = true
  if ctx.forced or s.mode == "assist" then return end
  if s.mode == "hunter" and ctx.hunted then
    act.skip = true
    return
  end
  if M.only_one(st, ctx.fought, f.id) then return end
  M.leave(st, f.id, now)
  act.left = true
end

-- What the engine carrying out `act` on fight target f means for the state. A step back gets its point on the action
-- (`point`, the table the walk keeps) for the engine.
local function took(st, s, f, act, now, ctx, back)
  if act.kind == "walk_done" then st.walk = nil end
  if act.kind == "walk" then
    st.walk = { distance = act.distance, at = now, seen = false }
    st.busy = true
  elseif act.kind == "back" then
    act.point = back
    st.walk = { back = back, at = now, seen = false }
    st.busy = true
  elseif act.kind == "wait_follow" then
    -- Hold off rows and the ordinary stick, but discard the destination so
    -- the engine cannot restart the retreat while the mob follows.
    st.walk = { waiting = true }
  elseif M.STICKS[act.kind] then
    st.busy = true
  elseif act.kind == "give_up" then
    give_up(st, s, f, act, now, ctx)
  end
end

-- The status line while the watchdog has something to say about fight target f, or nil: moving the player, given up
-- on it, or (Manual partial, which never moves) why it cannot hit it.
local function status(st, f, verdict, partial)
  local name = f.name or "?"
  if st.busy then return "Fighting " .. name .. " (repositioning)" end
  if st.gave_up == f.id then return "Cannot reach " .. name end
  if partial and REASONS[verdict] then return "Fighting " .. name .. " (" .. REASONS[verdict] .. ")" end
  return nil
end

-- One watchdog tick on fight target f: judge whether it can be hit, and take the ladder's next step. ctx: { partial,
-- pet_hunt, standing, stick_sent (a stick of ours was sent), walk_sent (a walk of ours runs), hater (f is on the
-- player), forced, hunted, fought (see give_up) }. Returns the action the engine must carry out (nil: none) and the
-- status line (nil: the engine's own).
function M.watch(st, world, s, f, ctx)
  if st.id ~= f.id then
    M.reset(st)
    st.id, st.since = f.id, world.now
  end
  -- Not standing, the player cannot swing: the time down is not judged, and the grace and the silent swings count
  -- from when the player stands again.
  if not ctx.standing then st.since = world.now end
  local verdict_cfg, verdict_ctx, ladder_cfg, ladder_ctx, back = inputs(st, world, s, f, ctx)
  local verdict = reach_verdict.assess(world.me, f, world.reach, world.now, verdict_cfg, verdict_ctx)
  -- A walk round runs to its end whatever the verdict says; it still moves the player.
  if verdict == "ok" and not st.walk then st.busy = false end
  if verdict == "ok" then st.gave_up = 0 end
  local act = reach_ladder.step(st.ladder, verdict, world.now, ladder_cfg, ladder_ctx)
  if act then took(st, s, f, act, world.now, ctx, back) end
  return act, status(st, f, verdict, ctx.partial)
end

return M
