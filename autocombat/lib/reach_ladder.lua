-- Auto Combat: the reach ladder. Pure state machine that turns the reach verdict (lib/reach_verdict.lua) into
-- one movement step at a time: confirm a bad verdict, then climb the rungs in an order that depends on the reason, then
-- give up, cool down and try another round. It only reports actions; the engine sends the commands.
-- No mq, no io, no globals. All times are milliseconds.
local M = {}

M.RETRY_MS = 4000     -- wait after each action before the next rung
M.WALK_MS = 8000      -- longest walk over the mesh before it counts as done
M.COOLDOWN_MS = 15000 -- pause between two rounds after a give-up
M.MAX_ROUNDS = 3      -- ladders per mob; after that the ladder stays silent for this mob
M.WALK_DISTANCE = 2   -- how near the mesh walk goes to the mob
-- How far the step back goes, straight away from a mob that is on the player but out of sight: past the mob's own
-- melee reach, so it must leave its spot (sunk into the ground, say) to come after the player.
M.BACK_DISTANCE = 20
-- The client's /stick only walks in a straight line within this range; a mob further off needs a mesh walk first.
M.FAR_WALK_DISTANCE = 40

-- Verdicts that start or continue the ladder. "ok" and "closing" are not bad.
local BAD = { far = true, height = true, sight = true, silent = true }

-- Rung order by reason. With no sight (a door, a wall) only walking round really helps, so it comes first; a step
-- closer does not bring sight, and at the close distance it only costs the facing ("You cannot see your target").
-- A silent fight may be the same door or just a bad spot: step closer first, then walk round before the other side.
local SIGHT_RUNGS = { "walk", "flip" }
-- No sight while the mob is in melee reach and on the player: it has no reason to move, and every step toward it keeps
-- it where it is. Stepping back makes it follow to another spot first.
local SIGHT_NEAR_RUNGS = { "back", "walk", "flip" }
local SILENT_RUNGS = { "closer", "walk", "flip" }
local OTHER_RUNGS = { "closer", "flip", "walk" }
-- Too far (or too high) and beyond stick range: walk over the mesh first; the side does not help at that range.
local FAR_RUNGS = { "walk", "closer" }
local FAR_REASONS = { far = true, height = true }
-- Rungs Assist leaves out: the tank keeps its side, and never walks away from the mob.
local NOT_IN_ASSIST = { flip = true, back = true }

local function rung_order(reason, distance, back)
  if reason == "sight" then return back and SIGHT_NEAR_RUNGS or SIGHT_RUNGS end
  if reason == "silent" then return SILENT_RUNGS end
  if FAR_REASONS[reason] and distance and distance > M.FAR_WALK_DISTANCE then return FAR_RUNGS end
  return OTHER_RUNGS
end

-- States: "ok" (nothing wrong), "suspect" (bad, waiting for confirmation), "acting" (climbing the rungs),
-- "walking" (a mesh walk or a step back runs), "following" (after a step back: the mob gets time to come after the
-- player), "cooldown" (between rounds), "done" (all rounds used for this mob).
local function reset(st, fight_id)
  st.fight_id = fight_id
  st.state = "ok"
  st.since = 0
  st.next_at = 0
  st.walk_since = 0
  st.backing = false
  st.rung = 0
  st.ladder = nil
  st.resticked = false
  st.round = 0
  st.current = nil
  st.fix = nil
end

function M.new()
  local st = {}
  reset(st, nil)
  return st
end

function M.fix(st)
  if not st.fix then return nil end
  return { distance = st.fix.distance, behind = st.fix.behind }
end

-- ctx.back: the step back may help (the mob is in melee reach and on the player, and there is a way away from it).
local function build_ladder(reason, ctx)
  local order = rung_order(reason, ctx.distance, ctx.back)
  local ladder = {}
  for _, rung in ipairs(order) do
    if not (ctx.assist and NOT_IN_ASSIST[rung]) then ladder[#ladder + 1] = rung end
  end
  return ladder
end

local function action(kind, reason, distance, behind)
  return { kind = kind, reason = reason, distance = distance, behind = behind }
end

-- The stick placement in use: the one tried this round, else the fix that worked before, else the user's own.
local function placement(st)
  return st.current or st.fix
end

local function stick_lost(ctx)
  if ctx.stick_active == false then return true end
  return ctx.stick_target ~= nil and ctx.stick_target ~= ctx.fight_id
end

local function wait_retry(st, now)
  st.state = "acting"
  st.next_at = now + M.RETRY_MS
end

local function restick(st, verdict, now)
  st.resticked = true
  wait_retry(st, now)
  local p = placement(st)
  return action("restick", verdict, p and p.distance, p and p.behind)
end

local function give_up(st, verdict, now)
  st.ladder = nil
  st.rung = 0
  st.current = nil
  if st.round >= M.MAX_ROUNDS then
    st.state = "done"
  else
    st.state = "cooldown"
    st.next_at = now + M.COOLDOWN_MS
  end
  return action("give_up", verdict)
end

local function closer(st, verdict, now, cfg)
  st.current = { distance = cfg.close, behind = cfg.behind }
  wait_retry(st, now)
  return action("closer", verdict, cfg.close, cfg.behind)
end

local function flip(st, verdict, now, cfg)
  st.current = { distance = cfg.close, behind = not cfg.behind }
  wait_retry(st, now)
  return action("flip", verdict, cfg.close, not cfg.behind)
end

local function start_walk(st, now, backing)
  st.state = "walking"
  st.walk_since = now
  st.backing = backing
end

local function walk(st, verdict, now)
  start_walk(st, now, false)
  return action("walk", verdict, M.WALK_DISTANCE, nil)
end

local function back(st, verdict, now)
  start_walk(st, now, true)
  return action("back", verdict, M.BACK_DISTANCE, nil)
end

local RUNG_ACTIONS = { closer = closer, flip = flip, walk = walk, back = back }

-- The next step of a confirmed bad verdict: a free re-stick once per rung when our stick is gone, else the next rung.
local function next_step(st, verdict, now, cfg, ctx)
  if not st.resticked and stick_lost(ctx) then return restick(st, verdict, now) end
  st.resticked = false
  st.rung = st.rung + 1
  -- A free re-stick can delay the first rung. Recheck sight and reach before
  -- retreating, keeping the same round and the retry already spent.
  if st.ladder[st.rung] == "back" and (verdict ~= "sight" or not ctx.back) then
    st.ladder = build_ladder(verdict, ctx)
    st.rung = 1
  end
  local rung = st.ladder[st.rung]
  if not rung then return give_up(st, verdict, now) end
  return RUNG_ACTIONS[rung](st, verdict, now, cfg)
end

-- Every new ladder is a round, also when an "ok" ended the last one, so ok/bad flapping cannot retry forever.
local function confirm(st, verdict, now, cfg, ctx)
  if now < st.next_at then return nil end
  if not st.ladder then
    st.round = st.round + 1
    if st.round > M.MAX_ROUNDS then
      st.state = "done"
      return nil
    end
    st.ladder = build_ladder(verdict, ctx)
    st.rung = 0
    st.resticked = false
  end
  return next_step(st, verdict, now, cfg, ctx)
end

local function suspect(st, now)
  st.state = "suspect"
  st.since = now
end

local function on_ok(st)
  if st.state == "acting" or st.state == "suspect" then
    if st.current then st.fix = st.current end
    st.current = nil
    st.ladder = nil
    st.rung = 0
    st.state = "ok"
  end
  return nil
end

-- The walk is over: stick again. A walk round ends; the player is at the mob.
local function walk_done(st, verdict, now, cfg)
  wait_retry(st, now)
  local p = placement(st)
  local behind = cfg.behind
  if p then behind = p.behind end
  return action("walk_done", verdict, cfg.close, behind)
end

local function step_walking(st, verdict, now, cfg, ctx)
  if not ctx.walk_arrived and now - st.walk_since < M.WALK_MS then return nil end
  if not st.backing then return walk_done(st, verdict, now, cfg) end
  -- The step back is over: the mob gets RETRY_MS to come after the player before the stick goes again.
  st.state = "following"
  st.next_at = now + M.RETRY_MS
  return action("wait_follow", verdict)
end

local function step_following(st, verdict, now, cfg)
  if now < st.next_at then return nil end
  st.backing = false
  return walk_done(st, verdict, now, cfg)
end

local function step_suspect(st, verdict, now, cfg, ctx)
  if verdict == "closing" or ctx.manual_move then
    st.since = now
    return nil
  end
  if not BAD[verdict] then return on_ok(st) end
  if ctx.move_stuck or now - st.since >= (cfg.after_ms or 0) then return confirm(st, verdict, now, cfg, ctx) end
  return nil
end

local function step_acting(st, verdict, now, cfg, ctx)
  if verdict == "closing" then return nil end
  if not BAD[verdict] then return on_ok(st) end
  if ctx.manual_move then -- the player's hand wins: confirm again before the next rung
    suspect(st, now)
    return nil
  end
  if now < st.next_at then return nil end
  return next_step(st, verdict, now, cfg, ctx)
end

local function step_ok(st, verdict, now)
  if BAD[verdict] then suspect(st, now) end
  return nil
end

local function step_cooldown(st, verdict, now)
  if now < st.next_at then return nil end
  st.state = "ok"
  return step_ok(st, verdict, now)
end

local STATE_STEPS = {
  ok = step_ok,
  suspect = step_suspect,
  acting = step_acting,
  walking = step_walking,
  following = step_following,
  cooldown = step_cooldown,
  done = function() return nil end,
}

function M.step(st, verdict, now, cfg, ctx)
  if ctx.fight_id ~= st.fight_id then reset(st, ctx.fight_id) end
  if ctx.partial or ctx.pet_hunt or not ctx.stick_on then return nil end
  return STATE_STEPS[st.state](st, verdict, now, cfg, ctx)
end

return M
