-- Auto Combat: the modes. One tick reads a snapshot of the world (lib/world.lua) and the settings, decides, and acts
-- through `io` (init.lua in the client, a recorder in the tests). It never reads the game itself.
--
-- io = {
--   cmd(line),                  a command line (/target id 5, /cast 3, /attack on, /stick ..., /nav ...)
--   pet_attack(),               sends the pet at the fight target (the server's own order on Project Triune)
--   pet_back_off(),             optional: calls the pets back (every pet on Project Triune); else /pet back off
--   pet_group() -> bool,        optional: one order reaches every pet (Project Triune)
--   pet_retry_ms() -> ms,       optional: the first gap before the pet order goes again (longer on Project Triune)
--   use(kind, name) -> bool,    a skill, combat ability or AA (hailstone.use_ability)
--   delay(ms [, until_fn]),     waits inside the script's coroutine
--   casting() -> bool,          the player is casting now (read fresh, after a delay)
--   say(text),                  a line for the player (chat window)
-- }
local rules = require('lib.rules')
local targeting = require('lib.targeting')
local mobcon = require('lib.mobcon')
local whitelist = require('lib.whitelist')
local watchdog = require('lib.reach')
local reach_evidence = require('lib.reach_evidence')

local M = {}

local SKIP_MS = 5 * 60 * 1000 -- a mob given up on is left this long
local NO_PATH_MS = 20 * 1000  -- a mob with no path while the zone's mesh is still being built is tried again after this
local FACE_MS = 1000          -- how often a fight target is faced when not sticking, or our stick is gone
local ASSIST_MS = 1500        -- how often /assist asks again while there is nothing to fight
local LOOK_MS = 1000          -- hunter: how often it looks for a mob
local SIT_RETRY_MS = 3000     -- resting: how often /sit is sent again while the player is not sitting yet
local STAND_RETRY_MS = 1000   -- fighting: how often /stand is sent again while the player stays sitting or ducking
-- How often /attack on is sent again while auto attack stays off. The first goes at once; the client may turn it off
-- again at once (it does every frame while the player is not standing), and each turn prints "Auto attack is off."
local ATTACK_RETRY_MS = 1000
local PET_RETRY_MS = 3000     -- the first gap before the pet order goes again while the pet is not on the fight target
local PET_TRIES = 4           -- ... and at most this many orders per pet and target; each gap is twice the one before
local PET_GRACE_MS = 1500     -- a pet that was on the fight target counts as gone off it after this long (a pet focus
                              -- change reads "no target" for a moment)
local PET_DRIFT_MS = 5000     -- ... and is sent back at most this often (each order undoes a /pet back off or hold)
local PET_GROUP_GAP_MS = 2000 -- multi-pet: minimum gap between group orders on newly switched targets
local PET_DRIFT_ROUNDS = 3    -- ... and at most this many times per pet and target (stock EQEmu says "Attacking" on
                              -- each order)
-- How near the pet must be to the mob for its attack order: stock EQEmu takes it up to 150 (Pets:AttackCommandRange),
-- NMS up to 200; a little less here, since the pet's place as the client knows it lags behind the server's.
local PET_REACH = 140
local PET_STOP_SLACK = 20     -- pet hunt: a stopped player walks up again only this far past pet_stop
local HOLD_GRACE_MS = 1500    -- a hold made for a cast stays at least this long, for a cast the server starts late
local SONG_SETTLE_MS = 500    -- a bard: after a song's own cast, this long before its repeats no longer count
local MOB_NAV_DISTANCE = 10  -- how near the hunt's and pet hunt's walk up to a mob goes
local SLOW_IMMUNE_ID = 242   -- OP_SimpleMessage string "Your target is immune to changes in its attack speed."
local SLOW_REPLY_MS = 5000   -- how long after a slow cast's cast time the immunity message may arrive
local SLOW_REPLY_SLACK_MS = 500 -- a message this early may still be for that cast (clock and packet timing)
local SLOW_CAST_KEEP = 4     -- recent slow casts kept for matching a message
local SLOW_SIGNAL_KEEP = 8   -- received immunity messages kept until the next tick

function M.new()
  return {
    running = false,
    status = "Paused",
    fight_id = 0,        -- the mob being fought
    engage_id = 0,       -- hunter: the mob walked to (fought once in reach, before it is on me)
    engage_since = nil,  -- pet hunt: when it stopped for engage_id (given up if the mob is not on me by give_up)
    hunt = nil,          -- hunter: { id, since, pulled }
    consider = nil,      -- hunter: { id, zone, sent } silent packet pending for a candidate
    skip = {},           -- hunter: id -> until (ms)
    stick_id = 0,        -- the spawn /stick was given
    held = false,        -- Auto Combat's /stick and walk are held (/stick pause) until the cast is over
    held_at = -1e9,      -- when the hold was made
    nav = nil,           -- what /nav was sent to ("camp", "mob", "assist", "back": the watchdog's step back)
    nav_mob = nil,       -- the mob a "mob" walk goes to
    sat = false,         -- Auto Combat sat the player down
    stand_at = nil,      -- when a fight last sent /stand (STAND_RETRY_MS)
    attack_at = nil,     -- when /attack on was last sent (ATTACK_RETRY_MS); nil after Auto Combat's own /attack off
    pet_sent = {},       -- fight target id -> { zone, at, tries, rounds, confirmed, off_since, warned, gave_up,
                         -- gave_up_noted, drift_noted } (single pet: pet_id, far; multi-pet: far_ids); see send_pet
    pet_group_at = nil,  -- multi-pet: when the last group order went (PET_GROUP_GAP_MS between new targets)
    pet_group_zone = nil, -- multi-pet: the zone pet_group_at belongs to
    song = nil,          -- a bard: { name (lower case), seen, ended } of the song being sung
    memory = rules.new_memory(),
    last_action = { spells = -1e9, abilities = -1e9, items = -1e9 },
    last_face = -1e9,
    last_assist = -1e9,
    burn = false,        -- burn mode: the rows marked "only during burn" may fire (the player turns it on)
    burn_fought = false, -- a mob was on the player since burn mode came on (it ends when they are all gone)
    force_id = 0,        -- the mob the player forced: fought first, in every mode, until it dies
    ignore = {},         -- id -> true: mobs the player ignored, until no other mob is on the extended target list
    last = "",           -- the last thing it did, for the window
    log = {},            -- the last few lines
    reach = watchdog.new(), -- the reach watchdog's state and marks (lib/reach.lua)
    zone = nil,          -- world zone this state belongs to
    slow_casts = {},     -- recent slow casts on enemy targets, for matching the server's immunity message
    slow_messages = {},  -- immunity messages seen by the packet hook, handled on the next tick
  }
end

local function note(e, text, io)
  e.last = text
  e.log[#e.log + 1] = text
  while #e.log > 12 do table.remove(e.log, 1) end
  if io and io.trace then io.trace(text) end
end

-- A line in the log (and the window's last thing done) for something the script did outside a fight.
function M.note(e, text, io) note(e, text, io) end

-- Called from the client's shared OP_SimpleMessage packet hook. Only records the immunity message; the next tick
-- matches it to a pending slow cast and marks the target. Never drops the packet (the chat line stays visible).
function M.read_slow_packet(e, opcode, data, now)
  if opcode ~= reach_evidence.MESSAGE_OPCODE then return false end
  if type(data) ~= "string" or #data < 4 then return false end
  if string.unpack("<I4", data) ~= SLOW_IMMUNE_ID then return false end
  e.slow_messages = e.slow_messages or {}
  e.slow_messages[#e.slow_messages + 1] = { at = now }
  while #e.slow_messages > SLOW_SIGNAL_KEEP do table.remove(e.slow_messages, 1) end
  return true
end

local function stop_moving(e, io)
  if e.stick_id ~= 0 then
    io.cmd('/stick off')
    e.stick_id = 0
  end
  if e.nav then
    io.cmd('/nav stop')
    e.nav = nil
  end
  e.held = false -- a stop ends the hold with what it held
end

-- A different profile owns its own hunt and movement, including an assist follow.
function M.change_profile(e, io)
  stop_moving(e, io)
  e.hunt, e.nav_mob, e.engage_id, e.engage_since = nil, nil, 0, nil
  e.consider, e.last_look, e.last_assist = nil, -1e9, -1e9
  e.skip = {}
  watchdog.forget(e.reach)
end

-- Stand still to cast: while a cast with a cast time goes, Auto Combat's /stick and walk are held where they are
-- (/stick pause holds both), so moving does not interrupt it; they go on once the cast is over. Held just before its
-- own cast, and as soon as the player is seen casting one of their own. Not for a bard (songs are sung on the move and
-- never end), and only on a client that has /stick pause (world.can_hold).
local function hold(e, world, s, io)
  if e.held or not s.general.still_to_cast or not world.can_hold or world.me.bard then return end
  if e.stick_id == 0 and not e.nav then return end
  io.cmd('/stick pause')
  e.held, e.held_at = true, world.now
end

-- Let go once the cast is over; not within HOLD_GRACE_MS of the hold (the cast may not show yet).
local function release(e, world, io)
  if not e.held or world.me.casting or world.now - e.held_at < HOLD_GRACE_MS then return end
  io.cmd('/stick unpause')
  e.held = false
  watchdog.walk_let_go(e.reach, world.now) -- the watchdog's walk round was held too
end

-- Stops what Auto Combat started: its walk or /stick, the auto attack it turned on, the pet it sent (/pet back off).
-- Not the player's own attack.
function M.pause(e, io, why)
  if not e.running then return end
  e.running = false
  stop_moving(e, io)
  if e.attack_on then io.cmd('/attack off') end
  e.attack_at = nil
  if e.pet_out then
    if io.pet_back_off then io.pet_back_off() else io.cmd('/pet back off') end
  end
  e.attack_on, e.pet_out = false, false
  e.pet_sent = {}
  e.pet_group_at = nil
  e.slow_casts, e.slow_messages = {}, {}
  watchdog.forget(e.reach)
  e.fight_id, e.engage_id, e.engage_since, e.hunt, e.look_why = 0, 0, nil, nil, nil
  e.consider = nil
  e.status = "Paused"
  note(e, why or "Paused", io)
  if why then io.say("Auto Combat: " .. why) end
end

-- ---------------------------------------------------------------- the player's marks (the Targets window)

-- Force a mob (again: unforce it): it is fought first, whatever the mode, until it dies. Forcing one ignored
-- takes the ignore off.
function M.force(e, id, name, io)
  id = tonumber(id) or 0
  if id == 0 then return end
  if e.force_id == id then
    e.force_id = 0
    note(e, "No longer forcing " .. (name or "it"), io)
    return
  end
  e.force_id = id
  e.ignore[id] = nil
  note(e, "Forcing " .. (name or "it"), io)
end

-- Ignore a mob (again: stop ignoring it): it is not fought while another mob is on the extended target list.
-- Ignoring the forced one takes the force off.
function M.ignore(e, id, name, io)
  id = tonumber(id) or 0
  if id == 0 then return end
  if e.ignore[id] then
    e.ignore[id] = nil
    note(e, "No longer ignoring " .. (name or "it"), io)
    return
  end
  e.ignore[id] = true
  if e.force_id == id then e.force_id = 0 end
  note(e, "Ignoring " .. (name or "it"), io)
end

-- Clears the marks that are over: a force once its mob is dead or gone; an ignore once its mob is, and every ignore
-- once no mob that is not ignored is on the extended target list. `haters` the ids on the list now; `alive(id)`
-- whether that mob still lives. Runs while paused too, so the window shows the marks as they are.
function M.update_marks(e, haters, alive, io)
  if e.force_id ~= 0 and not alive(e.force_id) then
    e.force_id = 0
    note(e, "The forced mob is dead", io)
  end
  local any = false
  for id in pairs(e.ignore) do
    if not alive(id) then e.ignore[id] = nil else any = true end
  end
  if not any then return end
  for _, id in ipairs(haters) do
    if not e.ignore[id] then return end
  end
  e.ignore = {}
  note(e, "Nothing else on the extended target list: ignores cleared", io)
end

-- Burn mode on or off (the player's button or command).
function M.set_burn(e, on, io)
  on = on == true
  if e.burn == on then return end
  e.burn, e.burn_fought = on, false
  note(e, on and "Burn on" or "Burn off", io)
end

-- Burn mode ends by itself once the extended target list is clear after a fight: on with no mob on the player, it
-- waits for one first. `haters` is how many mobs are on the player now. Returns true when it ended.
function M.burn_tick(e, haters, io)
  if not e.burn then return false end
  if (haters or 0) > 0 then
    e.burn_fought = true
    return false
  end
  if not e.burn_fought then return false end
  e.burn, e.burn_fought = false, false
  note(e, "Burn over: the extended target list is clear", io)
  return true
end

function M.start(e, io)
  if e.running then return end
  e.running = true
  e.status = "Starting"
  e.skip = {}
  note(e, "Started", io)
end

-- ---------------------------------------------------------------- a bard's song

-- A bard's song goes on repeating after its cast (a melody, a twist), and the client calls all of it casting. Only
-- the song's own cast counts as casting: while its bar runs (Me.CastTimeLeft; an older client without it: the
-- song's cast time from when it was first seen), and SONG_SETTLE_MS after. Then the bard is free (Hunter, assist,
-- abilities, items), and world.me.song names the song that repeats (lower case). Spells rows wait while it repeats
-- (lib/rules.lua, "singing"), so a twist goes on, unless general.song_rows_stop lets a row stop the song (fire).
local function read_song(e, world, s)
  local me = world.me
  if not (me.bard and me.casting) then
    e.song = nil
    return
  end
  local name = (me.casting_name or ""):lower()
  if not e.song or e.song.name ~= name then e.song = { name = name, seen = world.now } end
  if me.cast_left then
    if me.cast_left > 0 then -- its bar runs (again: sung anew under the same name)
      e.song.ended = nil
      return
    end
    e.song.ended = e.song.ended or world.now
  else
    e.song.ended = e.song.seen + (me.casting_ms or 0)
  end
  if world.now - e.song.ended < SONG_SETTLE_MS then return end
  me.casting, me.song = false, name
  me.song_waits = not s.general.song_rows_stop
end

-- ---------------------------------------------------------------- acting

-- Whether the player stands: as the client says, else not sitting, ducking, feigning or dead. The client turns auto
-- attack off every frame while the player is not standing (and prints "Auto attack is off."), so /attack on waits.
local function upright(me)
  if me.standing ~= nil then return me.standing end
  return not (me.sitting or me.ducking or me.feigned or me.dead)
end

-- A stance a fight gets the player up from: sitting or ducking. Never a feign: lying there is the player's own choice
-- (a feign pull or an escape) and a /stand would undo it. Stunned or dead: nothing to do but wait.
local function may_stand(me)
  return (me.sitting or me.ducking) and not me.feigned and not me.dead and not me.stunned
end

-- /stand for a fight, at most every STAND_RETRY_MS (a duck under a low ceiling stays until there is room).
local function stand_up(e, world, io)
  if not may_stand(world.me) then return end
  if e.stand_at and world.now - e.stand_at < STAND_RETRY_MS then return end
  io.cmd('/stand')
  e.sat, e.stand_at = false, world.now
end

-- /attack on, only while the player stands, and again at most every ATTACK_RETRY_MS while it stays off.
local function attack_on(e, world, io)
  if not upright(world.me) then return end
  if e.attack_at and world.now - e.attack_at < ATTACK_RETRY_MS then return end
  io.cmd('/attack on')
  e.attack_on, e.attack_at = true, world.now
end

-- A cast, an ability or an item's click on `to` (a table from the snapshot with an id). A row for someone other than
-- the fight target targets them first and the fight target again after: attack off meanwhile, so it never swings at a
-- friend. Not for actions that use no selected target: Self, group buffs, PB AE, Hatelist and Pet spells cast on
-- their own without changing the player's target.
local function action_needs_target(meta)
  if not meta then return true end
  if meta.needs_target ~= nil then return meta.needs_target end
  return not meta.self_only
end

local function fire(e, list, i, row, to, world, io, s)
  local enemy = row.target == "enemy"
  local spell = row.kind == "spell" and world.spell(row.name) or nil
  local item = row.kind == "item" and world.item(row.name) or nil
  local ability = not enemy and row.kind ~= "spell" and row.kind ~= "item" and world.ability
    and world.ability(row.kind, row.name) or nil
  local needs_target = true
  if spell then needs_target = action_needs_target(spell)
  elseif item then needs_target = action_needs_target(item)
  elseif ability then needs_target = action_needs_target(ability) end
  local retarget = not enemy and needs_target and to.id ~= world.target_id
  local back, attack_back = world.target_id, false
  if retarget then
    if world.me.combat then
      io.cmd('/attack off')
      attack_back = true
    end
    io.cmd('/target id ' .. to.id)
    io.delay(100)
  end
  local ok
  if (spell and (spell.cast_time or 0) > 0) or (item and (item.cast_time or 0) > 0) then hold(e, world, s, io) end
  if row.kind == "spell" and world.me.song then
    -- A bard's song repeats: this /cast only stops it (and a twist); the row casts on a later tick. Not a cast yet.
    io.cmd('/cast ' .. spell.gem)
    note(e, "Stopped the song for " .. row.name, io)
    ok = false
  elseif row.kind == "spell" then
    io.cmd('/cast ' .. spell.gem)
    ok = true
    if retarget or (spell.cast_time or 0) > 0 then io.delay(1000, io.casting) end
  elseif item then
    io.cmd('/useitem ' .. item.slot .. (item.sub and (' ' .. item.sub) or ''))
    ok = true
    if retarget or (item.cast_time or 0) > 0 then io.delay(1000, io.casting) end
  else
    ok = io.use(row.kind, row.name)
    rules.tried(list, i, row, e.memory, world.now)
  end
  if retarget then
    if back and back ~= 0 then io.cmd('/target id ' .. back) else io.cmd('/target clear') end
    if attack_back and upright(world.me) then
      io.cmd('/attack on')
      e.attack_at = world.now
    end
  end
  if ok then
    rules.fired(list, i, row, e.memory, world.now, to.id)
    e.last_action[list] = world.now
    local verb = row.kind == "spell" and "Cast" or row.kind == "item" and "Clicked" or "Used"
    note(e, string.format("%s %s on %s", verb, row.name, to.name or "?"), io)
    if row.target == "enemy" and to.id and world.slows and world.slows(row) then
      local cast_ms = spell and spell.cast_time or item and item.cast_time or 0
      cast_ms = tonumber(cast_ms) or 0
      e.slow_casts = e.slow_casts or {}
      e.slow_casts[#e.slow_casts + 1] = {
        id = to.id, name = to.name, zone = world.zone, cast_at = world.now,
        ready_at = world.now + cast_ms - SLOW_REPLY_SLACK_MS,
        expires = world.now + cast_ms + SLOW_REPLY_MS,
      }
      while #e.slow_casts > SLOW_CAST_KEEP do table.remove(e.slow_casts, 1) end
    end
  end
  return ok
end

-- Fires the first row that may fire from each page, each page held to the action gap.
local function fire_rows(e, world, s, io)
  for _, list in ipairs({ "abilities", "spells", "items" }) do
    if world.now - e.last_action[list] >= s.general.action_gap * 1000 then
      local i, row, to = rules.next(list, s[list], world, e.memory)
      if i then
        stand_up(e, world, io)
        fire(e, list, i, row, to, world, io, s)
        return true
      end
    end
  end
  return false
end

-- ---------------------------------------------------------------- choosing the fight

local function hater_ids(world)
  local ids = {}
  for _, h in ipairs(world.haters) do ids[h.id] = true end
  return ids
end

-- Alive while it exists and is not a corpse: HP is a whole percentage, so a living mob can show 0. Not limited to
-- Type "NPC": an NPC's pet (Type "Pet") on the extended target list is fought too.
local function alive(spawn)
  return spawn ~= nil and not spawn.dead and not spawn.pc
end

-- The mobs on the player that may be fought: alive, not a player's pet, not ignored.
local function fightable(e, world)
  local out = {}
  for _, x in ipairs(world.haters) do
    if alive(x) and not x.owned and not e.ignore[x.id] then out[#out + 1] = x end
  end
  return out
end

-- The mob to fight now, or nil. Full and Hunter fight only what is on the extended target list (the mobs on me) and
-- the one Hunter chose to go after; never a target that is merely selected with auto attack on (an animated corpse,
-- someone's pet), and never someone's pet (lib/world.lua's owned).
local function fight_target(e, world, s, io)
  -- The forced mob first, in every mode, while it lives.
  if e.force_id ~= 0 then
    local f = world.spawn(e.force_id)
    if alive(f) and not f.owned then return f end
  end
  local ignored = e.ignore
  local haters = hater_ids(world)
  local pt = world.target
  if pt and ignored[pt.id] then pt = nil end
  local player_fights = alive(pt) and pt.npc and not pt.owned and (haters[pt.id] or world.me.combat)
  if s.mode == "manual" and s.style == "partial" then
    -- You choose: the NPC you target, once it is on you or you attack it.
    return player_fights and pt or nil
  end
  if s.mode == "assist" then
    local a = world.assist
    -- Keep at the one we fight while it lives; else the assist's target (our target after /assist) once low enough.
    if e.fight_id ~= 0 and not ignored[e.fight_id] then
      local f = world.spawn(e.fight_id)
      if alive(f) then return f end
    end
    if a and alive(pt) and pt.npc and not pt.owned and pt.id ~= a.id
        and (pt.hp or 100) <= s.assist.engage_pct then
      return pt
    end
    return nil
  end
  -- Full and hunter: the mobs on me, then the one Hunter chose to go after.
  local h = targeting.choose_hater(watchdog.reachable(e.reach, fightable(e, world)), e.fight_id, s.targeting.priority)
  if h then return h end
  if e.engage_id ~= 0 and not ignored[e.engage_id] then
    local g = world.spawn(e.engage_id)
    -- Pet hunt: stopped at it, but neither the pet nor the player got it on me in time (the order dropped, no pet).
    if alive(g) and e.engage_since and not haters[g.id] and world.now - e.engage_since > s.hunter.give_up * 1000 then
      e.skip[g.id] = world.now + SKIP_MS
      note(e, "Gave up on " .. (g.name or "?") .. ": it did not come to a fight", io)
      e.engage_id, e.engage_since = 0, nil
      return nil
    end
    if alive(g) and not g.owned then return g end
    e.engage_id = 0
  end
  return nil
end

-- ---------------------------------------------------------------- fighting

local function distance(a, b)
  local dx, dy, dz = (a.x or 0) - (b.x or 0), (a.y or 0) - (b.y or 0), (a.z or 0) - (b.z or 0)
  return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- The pet order. The server takes it only when the pet is near enough to the target, measured from the pet: stock
-- EQEmu drops it silently past 150 (Pets:AttackCommandRange), NMS refuses it past 200 with "too far away". So one
-- order may not be enough.
-- A client that reads the pet's target (Pet.Target, with Pet.Combat telling it is there): the order goes again until
-- the pet is on the fight target, and never while it already is: after the retry gap, then twice as long each time, at
-- most PET_TRIES orders. A pet that was on it and left it (pulled off, or a /pet back off) is sent back once it has
-- been off for PET_GRACE_MS, at most every PET_DRIFT_MS and PET_DRIFT_ROUNDS times. An older client: once. Either
-- way an order sent while the pet was too far goes again the moment it comes within reach, and not before. A new pet
-- (resummoned, another spawn id) starts over. Never while the player feigns death (the order would put the player on
-- the mob's hate list too), and never at a mezzed mob (the server refuses: "cannot wake"). A pet too far off, and one
-- that never takes the order, are logged once per target.

-- The gap after the given number of orders: the retry gap, then twice as long each time.
local function pet_gap(io, tries)
  local gap = io.pet_retry_ms and io.pet_retry_ms() or PET_RETRY_MS
  return gap * 2 ^ (tries - 1)
end

-- Whether the order is due now. Pure: send_pet keeps the record up to date.
local function pet_order_due(world, io, p, pet, far, on_it)
  if on_it then return false end
  if not p then return true end
  -- The last order went while the pet was too far (the server dropped it or answered "too far away"); now it is near
  -- (it caught up, or Summon Companion brought it): send it now rather than wait out the gap.
  if p.far and not far then return true end
  if far then return false end
  if p.confirmed then
    return p.rounds < PET_DRIFT_ROUNDS and world.now - p.off_since >= PET_GRACE_MS
      and world.now - p.at >= PET_DRIFT_MS
  end
  if not pet.target_known or p.gave_up then return false end
  return p.tries < PET_TRIES and world.now - p.at >= pet_gap(io, p.tries)
end

-- The record for this target, brought up to date with what the pet does now.
local function pet_record(e, world, io, pet, f, on_it)
  -- Only the current target's record is kept: one left from an earlier switch would hold the pet back on a return.
  for id in pairs(e.pet_sent) do
    if id ~= f.id then e.pet_sent[id] = nil end
  end
  local p = e.pet_sent[f.id]
  -- Another pet, or another zone (spawn numbers start over in each): a fresh start.
  if p and (p.pet_id ~= pet.id or p.zone ~= world.zone) then p = nil end
  if not p then return nil end
  if on_it then
    p.confirmed, p.off_since = true, nil
  elseif p.confirmed then
    p.off_since = p.off_since or world.now
  elseif pet.target_known and p.tries >= PET_TRIES and world.now - p.at >= pet_gap(io, p.tries) then
    -- The last order had its whole gap and the pet is still not on it.
    p.gave_up = true
  end
  return p
end

local function copy_set(set)
  local out = {}
  for k, v in pairs(set) do out[k] = v end
  return out
end

-- The own pets now, keyed by id, and the set of them farther than PET_REACH from f.
local function group_pets(world, f)
  local cur, far = {}, {}
  for _, p in ipairs(world.pets or {}) do
    if p.id then
      cur[p.id] = p
      if distance(p, f) > PET_REACH then far[p.id] = true end
    end
  end
  return cur, far
end

-- Project Triune: one order reaches every pet. The focused pet's target is the only one readable, so it tells whether
-- the order arrived; pets too far at the last order are remembered in far_ids and get one more order when they come
-- within reach (counted in tries, under the same cap). Like the single-pet path, only the current target's record is
-- kept (switching targets or the zone, fight_over and pausing clear it); a new target order waits PET_GROUP_GAP_MS
-- after the last group order so rapid target switching does not spam the server. A parked far pet does not block
-- retries while the focused pet is within reach.
local function send_pet_group(e, world, io, f)
  for id, rec in pairs(e.pet_sent) do
    if id ~= f.id or rec.zone ~= world.zone then e.pet_sent[id] = nil end
  end
  if e.pet_group_zone ~= world.zone then e.pet_group_at, e.pet_group_zone = nil, world.zone end
  local pet = world.pet
  local cur, far_now = group_pets(world, f)
  local on_it = pet ~= nil and pet.target_known and pet.target_id == f.id
  local p = e.pet_sent[f.id]

  if p then
    p.far_ids = p.far_ids or {}
    -- A pet that disappeared only leaves far_ids; it does not cause an order.
    for id in pairs(p.far_ids) do
      if not cur[id] then p.far_ids[id] = nil end
    end
    if on_it then
      p.confirmed, p.off_since = true, nil
    elseif p.confirmed and pet and pet.target_known then
      p.off_since = p.off_since or world.now
    elseif pet and pet.target_known and p.tries >= PET_TRIES and world.now - p.at >= pet_gap(io, p.tries) then
      p.gave_up = true
    end
  end

  local far_near, far_waiting = false, false
  if p then
    for id in pairs(p.far_ids) do
      local sp = cur[id]
      if sp then
        if distance(sp, f) <= PET_REACH then far_near = true else far_waiting = true end
      end
    end
  end
  local focus_near = pet ~= nil and distance(pet, f) <= PET_REACH
  local group_gap_ok = not e.pet_group_at or world.now - e.pet_group_at >= PET_GROUP_GAP_MS

  local reason
  if not p then
    reason = group_gap_ok and "new" or nil
  elseif far_near and p.tries < PET_TRIES then
    reason = "far_near"
  elseif on_it or (far_waiting and not focus_near) then
    reason = nil
  elseif p.confirmed and pet and pet.target_known and p.tries < PET_TRIES then
    if p.off_since and p.rounds < PET_DRIFT_ROUNDS and world.now - p.off_since >= PET_GRACE_MS
        and world.now - p.at >= PET_DRIFT_MS then
      reason = "drift"
    end
  elseif pet and pet.target_known and not p.gave_up and p.tries < PET_TRIES
      and world.now - p.at >= pet_gap(io, p.tries) then
    reason = "retry"
  end

  if reason then
    io.pet_attack()
    if not p then
      p = { zone = world.zone, tries = 0, rounds = 0, far_ids = {}, confirmed = false }
      e.pet_sent[f.id] = p
    end
    if reason == "drift" then
      p.confirmed, p.off_since = false, nil
      p.rounds = p.rounds + 1
    end
    p.at = world.now
    p.tries = p.tries + 1
    p.far_ids = copy_set(far_now)
    if reason == "new" and on_it then p.confirmed, p.off_since = true, nil end
    e.pet_sent[f.id] = p
    e.pet_out = true
    e.pet_group_at, e.pet_group_zone = world.now, world.zone
  end

  if p and next(far_now) and not on_it and not p.warned then
    p.warned = true
    note(e, "A pet is too far from " .. (f.name or "the mob") .. " to take the order", io)
  end
  if p and p.gave_up and not p.gave_up_noted then
    p.gave_up_noted = true
    note(e, "The pet in the pet window does not take the order on " .. (f.name or "the mob")
      .. "; stopped sending it", io)
  end
  if p and p.confirmed and not on_it and p.off_since and world.now - p.off_since >= PET_GRACE_MS
      and (p.rounds >= PET_DRIFT_ROUNDS or p.tries >= PET_TRIES) and not p.drift_noted then
    p.drift_noted = true
    note(e, "The pet in the pet window keeps leaving " .. (f.name or "the mob") .. "; no longer sending it back", io)
  end
end

local function send_pet(e, world, s, io, f, force)
  local pet = world.pet
  if not (s.general.pet_attack or force) then return end
  if io.pet_group and io.pet_group() and world.pets and #world.pets > 0 then
    if world.me.feigned or f.mezzed then return end
    send_pet_group(e, world, io, f)
    return
  end
  if not pet then return end
  if world.me.feigned or f.mezzed then return end
  local far = distance(pet, f) > PET_REACH
  local on_it = pet.target_known and pet.target_id == f.id
  local p = pet_record(e, world, io, pet, f, on_it)
  if pet_order_due(world, io, p, pet, far, on_it) then
    io.pet_attack()
    p = p or { pet_id = pet.id, zone = world.zone, tries = 0, rounds = 0 }
    if p.confirmed then
      -- Sent back after it left: a fresh round of tries.
      p.confirmed, p.off_since, p.tries, p.gave_up = false, nil, 0, nil
      p.rounds = p.rounds + 1
    end
    p.at, p.far, p.tries = world.now, far, p.tries + 1
    e.pet_sent[f.id] = p
    e.pet_out = true
  end
  if p and far and not on_it and not p.warned then
    p.warned = true
    note(e, "The pet is too far from " .. (f.name or "the mob") .. " to take the order", io)
  end
  if p and p.gave_up and not p.gave_up_noted then
    p.gave_up_noted = true
    note(e, "The pet does not take the order on " .. (f.name or "the mob") .. "; stopped sending it", io)
  end
  if p and p.confirmed and not on_it and p.rounds >= PET_DRIFT_ROUNDS and not p.drift_noted
      and world.now - p.off_since >= PET_GRACE_MS then
    p.drift_noted = true
    note(e, "The pet keeps leaving " .. (f.name or "the mob") .. "; no longer sending it back", io)
  end
end

-- Pet hunt: Hunter's roam with the pet doing the fighting. The player walks toward the mob, sends the pet
-- from pet_send, stops at pet_stop once the mob is in sight, and fights from there (no /stick); with no pet it waits.
-- Camp has its own pull and does not take part.
local function pet_hunting(s)
  return s.mode == "hunter" and s.hunter.pet_hunt == true and s.hunter.style ~= "camp"
end

-- The watchdog's walk round to fight target f over the mesh, to within `near`. Sent once per walk; any other walk of
-- ours stops first. The walk ends our stick (the client's rule).
local function walk_to_mob(e, io, f, near)
  if e.nav == "mob" and e.nav_mob == f.id and e.nav_near == near then return end
  if e.nav then io.cmd('/nav stop') end
  io.cmd('/nav id ' .. f.id .. ' distance=' .. near)
  e.nav, e.nav_mob, e.nav_near = "mob", f.id, near
  e.stick_id = 0
end

-- The watchdog's step back away from fight target f, to point p over the mesh. Sent once per step, like the walk
-- round; it ends our stick too.
local function step_back(e, io, f, p)
  if e.nav == "back" and e.nav_mob == f.id and e.nav_point == p then return end
  if e.nav then io.cmd('/nav stop') end
  io.cmd(string.format('/nav locxyz %.1f %.1f %.1f', p.x, p.y, p.z))
  e.nav, e.nav_mob, e.nav_point = "back", f.id, p
  e.stick_id = 0
end

-- The watchdog's walk round or step back for fight target f (lib/reach.lua's walk).
local function reach_walk(e, io, f, walk)
  if walk.waiting then return end
  if walk.back then
    step_back(e, io, f, walk.back)
  else
    walk_to_mob(e, io, f, walk.distance)
  end
end

-- Whether a /nav of ours is the watchdog's walk round or step back for mob f_id.
local function reach_nav(e, f_id)
  return (e.nav == "mob" or e.nav == "back") and e.nav_mob == f_id
end

-- The /stick command for fight target f. fix, when given, overrides the general settings for this one stick:
-- { distance = number, behind = boolean }; a field left out keeps the setting.
local function stick_words(s, f, fix)
  local distance, behind = s.general.stick_distance, s.general.behind
  if fix then
    if fix.distance ~= nil then distance = fix.distance end
    if fix.behind ~= nil then behind = fix.behind end
  end
  local words = '/stick id ' .. f.id
  if distance > 0 then words = words .. ' ' .. distance end
  if behind then words = words .. ' behind' end
  return words
end

-- ---------------------------------------------------------------- the reach watchdog (general.reposition)

-- A give-up on fight target f, as lib/reach.lua judged it: the player hears it once per mob; Hunter's mob that never
-- came onto the list is skipped like a hunt given up on; a mob left for now while others are on the player is logged.
local function reach_given_up(e, world, io, f, act)
  local name = f.name or "?"
  if act.tell then io.say(string.format("Auto Combat: Cannot reach %s (%s)", name, watchdog.words(act.reason))) end
  if act.skip then
    e.skip[f.id] = world.now + SKIP_MS
    e.engage_id, e.engage_since = 0, nil
    note(e, "Skipping " .. name .. " for now: it cannot be reached", io)
  elseif act.left then
    note(e, "Leaving " .. name .. " for now: the other mobs first", io)
  end
end

-- One watchdog tick on fight target f: lib/reach.lua decides, this carries the action out with one log line.
local function watch_reach(e, world, s, io, f, partial, pet_hunt)
  local hater = hater_ids(world)[f.id] == true
  local act, status = watchdog.watch(e.reach, world, s, f, { partial = partial, pet_hunt = pet_hunt,
    standing = upright(world.me), stick_sent = e.stick_id ~= 0, walk_sent = e.nav ~= nil, hater = hater,
    forced = e.force_id == f.id, hunted = f.id == e.engage_id and not hater, fought = fightable(e, world) })
  if status then e.status = status end
  if not act then return end
  note(e, watchdog.describe(act, f), io)
  if (act.kind == "walk_done" or act.kind == "wait_follow") and reach_nav(e, f.id) then
    if world.nav_active then io.cmd('/nav stop') end -- the client may still walk it
    e.nav, e.nav_point = nil, nil
  end
  if act.kind == "walk" then
    walk_to_mob(e, io, f, act.distance)
  elseif act.kind == "back" then
    step_back(e, io, f, act.point)
  elseif watchdog.STICKS[act.kind] then
    io.cmd(stick_words(s, f, { distance = act.distance, behind = act.behind }))
    e.stick_id = f.id
  elseif act.kind == "give_up" then
    reach_given_up(e, world, io, f, act)
  end
end

-- Whether the client says the stick is not running, or runs on another spawn than fight target id. nil fields are
-- unknown and say nothing.
local function stick_gone(stick, id)
  if stick == nil then return false end
  if stick.active == false then return true end
  return stick.target ~= nil and stick.target ~= id
end

local function fight(e, world, s, io, f)
  if f.id ~= e.fight_id then
    e.fight_id = f.id
    e.attack_at = nil -- a new fight target: its first /attack on goes at once
    e.memory.fresh = true
    note(e, "Fighting " .. (f.name or "?"), io)
  end
  e.status = "Fighting " .. (f.name or "?")
  -- Pet hunt: a fight can start before the player is near (the mob turns on the pet first). Walk on until it is within
  -- pet_stop and in sight; a stopped player walks again only past pet_stop + PET_STOP_SLACK, so a mob moving about does
  -- not toggle it.
  local partial = s.mode == "manual" and s.style == "partial"
  local pet_hunt = pet_hunting(s)
  local pet_approach = false
  if pet_hunt then
    local limit = e.nav == "mob" and s.hunter.pet_stop or s.hunter.pet_stop + PET_STOP_SLACK
    pet_approach = (f.distance or 999) > limit or f.los == false
  end
  -- The watchdog's walk round shares this path: it keeps its walk from being stopped below. Pet hunt keeps a walk of
  -- ours to this mob (the hunt's or the pull's) as it is, and takes over only the watchdog's at its own distance.
  local reach_walk_left = watchdog.walks_to(e.reach, f.id)
  local walk = watchdog.walk(e.reach, s, f.id, pet_hunt)
  if pet_approach then
    if e.nav ~= "mob" or e.nav_mob ~= f.id or reach_walk_left then
      if e.nav then io.cmd('/nav stop') end
      io.cmd('/nav id ' .. f.id .. ' distance=' .. MOB_NAV_DISTANCE)
      e.nav, e.nav_mob, e.nav_near = "mob", f.id, MOB_NAV_DISTANCE
    end
  elseif walk then
    reach_walk(e, io, f, walk)
  elseif e.nav then
    io.cmd('/nav stop')
    e.nav = nil
    e.held = false -- the stop ended the hold with the walk
  end
  -- Partial: the player's own target; the others: target it.
  if world.target_id ~= f.id then
    io.cmd('/target id ' .. f.id)
    return
  end
  local t = world.target
  stand_up(e, world, io)
  if not upright(world.me) then e.status = "Fighting " .. (f.name or "?") .. " (not standing)" end
  local sticking = s.general.stick and not partial and not pet_hunt
  -- The client may end our stick by itself (a mesh walk that gets no nearer, the player's movement keys) without a
  -- word and without turning to the mob: then nothing faces it, so we do. Unknown (an older client) counts as running.
  -- Sticking again is the watchdog's (reposition), not this.
  local stick_lost = sticking and e.stick_id == f.id and not walk and not e.held and stick_gone(world.stick, f.id)
  if sticking then
    -- A stick would end the watchdog's walk: it sticks again itself when the walk is over.
    if e.stick_id ~= f.id and not e.held and not walk then
      io.cmd(stick_words(s, f, watchdog.fix(e.reach, s, f.id)))
      e.stick_id = f.id
    end
  end
  if (not sticking or stick_lost) and world.now - e.last_face >= FACE_MS and not world.me.moving
      and not world.me.casting then
    io.cmd('/face fast')
    e.last_face = world.now
  end
  -- A stick started while a cast goes: held at once.
  if world.me.casting then hold(e, world, s, io) end
  if s.general.attack and not world.me.combat and watchdog.may_attack(e.reach, s, world.me, t) then
    attack_on(e, world, io)
  end
  -- Not while the stick is held for a cast: a /stick now would undo the hold.
  if s.general.reposition and not e.held then watch_reach(e, world, s, io, f, partial, pet_hunt) end
  send_pet(e, world, s, io, f, pet_hunt)
  world.fighting = true
  if pet_approach then
    -- Still walking up: the rows wait until it stops (a cast would break off while moving).
    e.status = "Fighting " .. (f.name or "?") .. " (walking up)"
    return
  end
  -- The watchdog's walk round (started or still running): the rows wait the same way.
  if watchdog.walk(e.reach, s, f.id, pet_hunt) then return end
  -- On Project Triune the consider notice already told us the mob is slow-immune.
  if world.mob_slow and world.mob_slow(f.id, f.name)
      and rules.mark_slow_immune(e.memory, f.id, f.name, world.zone) then
    note(e, string.format("%s is immune to slow; not casting slow on it", f.name or "The mob"), io)
  end
  fire_rows(e, world, s, io)
end

local function fight_over(e, world, s, io)
  if e.fight_id == 0 then return end
  local f = world.spawn(e.fight_id)
  note(e, (f and f.name or "The mob") .. (alive(f) and " is no longer fought" or " is dead"), io)
  local fought = e.fight_id
  e.fight_id = 0
  watchdog.reset(e.reach)
  if reach_nav(e, fought) then
    -- Pet hunt (or the watchdog): still walking up to, or stepping back from, the mob that is gone now.
    io.cmd('/nav stop')
    e.nav = nil
  end
  if e.stick_id ~= 0 then
    io.cmd('/stick off')
    e.stick_id = 0
  end
  if world.me.combat and #world.haters == 0 then
    io.cmd('/attack off')
    e.attack_on, e.attack_at = false, nil
  end
  e.pet_sent = {}
  e.pet_group_at = nil
  e.slow_casts, e.slow_messages = {}, {}
  -- A dead mob leaves the pet nothing to be called back from; one dropped alive (ignored) may still hold it.
  if not alive(f) then e.pet_out = false end
  local alive = {}
  for _, h in ipairs(world.haters) do alive[h.id] = true end
  rules.forget_targets(e.memory, alive)
end

-- ---------------------------------------------------------------- resting

local function below(pct, limit) return limit > 0 and (pct or 100) < limit end

local function rest(e, world, s, io)
  local me, r = world.me, s.rest
  if (me.haters or 0) > 0 or me.moving or me.casting or me.song then return false end -- sitting would end a song
  local tired = below(me.hp, r.sit_hp) or below(me.mana, r.sit_mana) or below(me.endurance, r.sit_endurance)
  if me.sitting then
    if e.sat and (me.hp or 100) >= r.stand_hp and (me.mana or 100) >= r.stand_mana
        and (me.endurance or 100) >= r.stand_endurance then
      io.cmd('/stand')
      e.sat = false
      note(e, "Rested", io)
      return false
    end
    if e.sat then
      e.status = "Resting"
      return true
    end
    return false
  end
  if tired then
    -- Not sitting yet: /sit again only now and then (the server may not have answered), and log it once.
    if not e.sat or world.now - (e.sit_at or -1e9) > SIT_RETRY_MS then
      stop_moving(e, io)
      io.cmd('/sit')
      if not e.sat then note(e, "Resting", io) end
      e.sat, e.sit_at = true, world.now
    end
    e.status = "Resting"
    return true
  end
  return false
end

-- ---------------------------------------------------------------- hunting

local function flat(a, b)
  local dx, dy = a[1] - b[1], a[2] - b[2]
  return math.sqrt(dx * dx + dy * dy)
end

local function pull_range(world, s)
  local h = s.hunter
  if h.pull_kind == "spell" and h.pull_name ~= "" then
    local sp = world.spell(h.pull_name)
    return sp and sp.range or 0
  end
  return 0
end

-- Query only a viable Hunter candidate, without changing the player's target.
-- The packet hook fills the cache when the server replies; the next look can
-- use it. Never walk to a mob whose standing is still unknown.
local function consider_candidate(e, world, m, io)
  local p = e.consider
  if not p or p.id ~= m.id or p.zone ~= world.zone then
    p = { id = m.id, zone = world.zone }
    e.consider = p
  end
  if not p.sent then
    if io.consider(m.id, m.name) == false then
      e.skip[m.id], e.consider = world.now + NO_PATH_MS, nil
      note(e, "Cannot query faction of " .. (m.name or "?") .. "; skipping for now", io)
      return true
    end
    p.sent = world.now
    e.status = "Checking faction of " .. (m.name or "?")
    return true
  end
  if world.now - p.sent < 1500 then
    e.status = "Waiting for faction of " .. (m.name or "?")
    return true
  end
  e.skip[m.id], e.consider = world.now + NO_PATH_MS, nil
  note(e, "No faction reply from " .. (m.name or "?") .. "; skipping for now", io)
  return true
end

local function hunt(e, world, s, io)
  local h = s.hunter
  local check_con = mobcon.restricted(s.targeting.mob_cons)
  if not check_con then e.consider = nil end
  if mobcon.none_enabled(s.targeting.mob_cons)
      and not (s.targeting.whitelist and s.targeting.whitelist[whitelist.zone(world.zone) or ""]) then
    if e.nav == "mob" then io.cmd('/nav stop') e.nav = nil end
    e.hunt, e.consider = nil, nil
    e.status = "Mob Con: no faction standings selected"
    return
  end
  local pet_hunt = pet_hunting(s)
  if pet_hunt and not world.pet then
    -- Pet hunt without a pet (dead or not summoned yet): stand and wait for it; the walk and the hunt are dropped.
    if e.nav == "mob" then io.cmd('/nav stop') e.nav = nil end
    e.hunt = nil
    e.status = "Pet hunt: waiting for your pet"
    return
  end
  if #world.haters >= h.max_haters and h.max_haters > 0 then return end
  -- A camp set in another zone does not count here.
  local camp = h.style == "camp" and h.camp and h.camp.zone == world.zone and { h.camp.x, h.camp.y, h.camp.z } or nil
  local me = world.me
  -- Walking to one: give up after a while; in reach, pull it (camp) or engage it (roam).
  if e.hunt then
    local m = world.spawn(e.hunt.id)
    if not alive(m) or m.npc == false or m.owned then
      e.hunt = nil
      if e.nav == 'mob' then io.cmd('/nav stop') e.nav = nil end
    elseif not e.hunt.pulled and not targeting.allowed(m, s.targeting, world.zone) then
      -- Recheck on every tick: a changed filter or a newly identified service
      -- NPC must not remain a /nav destination after it was selected.
      e.hunt = nil
      if e.nav == "mob" then io.cmd('/nav stop') e.nav = nil end
    elseif check_con and not e.hunt.pulled and not whitelist.contains(s.targeting.whitelist, world.zone, m.name)
        and world.mob_con
        and (not world.mob_con(m.id, m.name) or s.targeting.mob_cons[world.mob_con(m.id, m.name)] == false) then
      -- If the filter was enabled/changed mid-walk, verify the standing first.
      e.hunt = nil
      if e.nav then io.cmd('/nav stop') e.nav = nil end
    elseif world.now - e.hunt.since > h.give_up * 1000 then
      e.skip[e.hunt.id] = world.now + SKIP_MS
      note(e, "Gave up on " .. (m.name or "?"), io)
      e.hunt = nil
      if e.nav then io.cmd('/nav stop') e.nav = nil end
    elseif pet_hunt then
      -- Pet hunt: walk on toward it; from pet_send target it and send the pet; stop at pet_stop once it is in sight, and
      -- fight from there. Without sight it walks on. At the stop the order may go once more (the fight sends it), now
      -- that the pet has caught up: the first may have been dropped with the pet too far behind.
      local d = m.distance or 999
      if d <= h.pet_send then
        if world.target_id ~= m.id then
          io.cmd('/target id ' .. m.id)
        else
          send_pet(e, world, s, io, m, true)
        end
      end
      if d <= h.pet_stop and m.los ~= false then
        if e.nav then io.cmd('/nav stop') e.nav = nil end
        e.engage_id, e.engage_since = m.id, world.now
        e.pet_sent[m.id] = nil
        e.pet_group_at = nil
        e.hunt = nil
        return
      end
      if e.nav ~= "mob" or e.nav_mob ~= m.id then
        io.cmd('/nav id ' .. m.id .. ' distance=' .. MOB_NAV_DISTANCE)
        e.nav, e.nav_mob, e.nav_near = "mob", m.id, MOB_NAV_DISTANCE
      end
      e.status = (e.pet_sent[m.id] and "Pet sent at " or "Going to ") .. (m.name or "?")
      return
    else
      local reach = pull_range(world, s)
      local pulling = camp and h.pull_name ~= "" and reach > 0
      if pulling and not e.hunt.pulled and (m.distance or 999) <= reach * 0.9 and m.los ~= false then
        if world.target_id ~= m.id then
          io.cmd('/target id ' .. m.id)
          return
        end
        if e.nav then io.cmd('/nav stop') e.nav = nil end
        local ok
        if h.pull_kind == "spell" and world.me.song then
          -- A bard's song repeats: this /cast only stops it; the pull goes on a later tick.
          local sp = world.spell(h.pull_name)
          if sp and sp.gem then
            io.cmd('/cast ' .. sp.gem)
            note(e, "Stopped the song to pull " .. (m.name or "?"), io)
          end
        elseif h.pull_kind == "spell" then
          local sp = world.spell(h.pull_name)
          if sp and sp.gem and sp.ready then
            io.cmd('/cast ' .. sp.gem)
            io.delay(1000, io.casting)
            ok = true
          end
        else
          ok = io.use(h.pull_kind, h.pull_name)
        end
        if ok then
          e.hunt.pulled = true
          note(e, "Pulled " .. (m.name or "?"), io)
          io.cmd(string.format('/nav loc %.1f %.1f %.1f', camp[2], camp[1], camp[3]))
          e.nav = "camp"
        end
        return
      end
      if not pulling and (m.distance or 999) <= 30 then
        e.engage_id, e.engage_since = m.id, nil
        e.hunt = nil
        return
      end
      if e.nav ~= "mob" and not e.hunt.pulled then
        io.cmd('/nav id ' .. m.id .. ' distance=' .. (pulling and math.floor(reach * 0.8) or MOB_NAV_DISTANCE))
        e.nav, e.nav_mob = "mob", m.id
      end
      e.status = (e.hunt.pulled and "Pulling " or "Going to ") .. (m.name or "?")
      return
    end
  end
  -- Camp: back to it first.
  if camp and flat({ me.x, me.y }, camp) > 20 then
    if e.nav ~= "camp" then
      io.cmd(string.format('/nav loc %.1f %.1f %.1f', camp[2], camp[1], camp[3]))
      e.nav = "camp"
    end
    e.status = "Going back to camp"
    return
  end
  if e.nav == "camp" and not world.nav_active then e.nav = nil end
  -- Look for one (the zone's spawns are read at most once a second). Between looks the last look's reason stays.
  e.status = e.look_why or "Looking for mobs"
  if world.now - (e.last_look or -1e9) < LOOK_MS then return end
  e.last_look = world.now
  for id, until_ms in pairs(e.skip) do
    if until_ms <= world.now then e.skip[id] = nil end
  end
  local from = camp or { me.x, me.y, me.z }
  local all = world.hunt_spawns()
  local list, filtered = targeting.hunt_candidates(all, s.targeting, h, from, e.skip, camp ~= nil, false, world.zone)
  -- Roam: nothing within the search radius, so anywhere in the zone, nearest first, however long the walk.
  local wide = false
  if #list == 0 and not camp then
    list = targeting.hunt_candidates(all, s.targeting, h, from, e.skip, false, true, world.zone)
    wide = true
  end
  local mesh = world.mesh or { loaded = true, complete = true }
  local no_path, too_long = 0, 0
  for n = 1, math.min(#list, 5) do
    local m = list[n]
    local len = world.path_length(m.id)
    if len and len >= 0 and (m.whitelisted or wide or len <= h.max_path) then
      if check_con and not m.whitelisted and not m.faction_con
          and consider_candidate(e, world, m, io) then return end
      e.consider = nil
      e.hunt = { id = m.id, since = world.now }
      e.look_why = nil
      note(e, "Hunting " .. (m.name or "?"), io)
      return
    end
    if not len or len < 0 then no_path = no_path + 1 else too_long = too_long + 1 end
    -- No path yet while the mesh is still building is not the mob's fault: try it again soon.
    e.skip[m.id] = world.now + ((not len or len < 0) and not mesh.complete and NO_PATH_MS or SKIP_MS)
  end
  local why
  if #all == 0 then
    why = "No NPCs in the zone"
  elseif not mesh.loaded then
    why = "No navigation mesh for this zone yet"
  elseif no_path > 0 and not mesh.complete then
    why = string.format("Waiting for the navigation mesh (%d/%d)", mesh.built or 0, mesh.total or 0)
  elseif #list == 0 and filtered == #all then
    why = string.format("No mobs to hunt: the Targeting page leaves out all %d NPCs", #all)
  elseif #list == 0 then
    why = "No mobs to hunt (the ones left are skipped for now)"
  elseif no_path > 0 then
    why = "No path to the nearest mobs"
  else
    why = "The nearest mobs are past the longest walk"
  end
  e.status = why
  -- The log gets the counts once per change of reason, so a hunt that finds nothing can be told apart.
  if why ~= e.look_why then
    note(e, string.format("%s (NPCs %d, left out %d, candidates %d%s, no path %d, too far %d)", why, #all, filtered,
      #list, wide and " zone-wide" or "", no_path, too_long), io)
  end
  e.look_why = why
end

-- ---------------------------------------------------------------- assisting

local function follow_assist(e, world, s, io)
  local a = world.assist
  if not a then
    e.status = "No assist"
    return
  end
  if world.now - e.last_assist >= ASSIST_MS then
    io.cmd('/assist ' .. a.name)
    e.last_assist = world.now
  end
  if s.assist.follow and (a.distance or 0) > s.assist.follow_distance * 1.5 and e.nav ~= "assist" then
    io.cmd('/nav id ' .. a.id .. ' distance=' .. s.assist.follow_distance)
    e.nav = "assist"
  elseif e.nav == "assist" and not world.nav_active then
    e.nav = nil
  end
  e.status = "Assisting " .. a.name
end

-- Zone/lifetime upkeep for slow immunity, and matching immunity messages to the slow cast that just landed.
-- The message carries no spawn id: a pending cast is eligible once its cast time (less a little slack) has passed
-- and until its reply window ends. One candidate id marks it; two different ones are ambiguous and mark nothing.
local function slow_tick(e, world, io)
  if e.zone ~= world.zone then
    e.zone = world.zone
    rules.clear_slow_immune(e.memory)
    e.slow_casts, e.slow_messages = {}, {}
  end
  local casts = {}
  for _, rec in ipairs(e.slow_casts or {}) do
    if rec.zone == world.zone and world.now <= rec.expires then casts[#casts + 1] = rec end
  end
  e.slow_casts = casts
  -- Slow immunity belongs to this live spawn only: drop marks when it is gone, dead or the id now names another mob.
  local marks = e.memory.slow_immune or {}
  for id, rec in pairs(marks) do
    local sp = world.spawn and world.spawn(id) or nil
    if rec.zone ~= world.zone or not sp or sp.dead or (sp.name and sp.name ~= rec.name) then marks[id] = nil end
  end
  local messages = e.slow_messages or {}
  e.slow_messages = {}
  for _, msg in ipairs(messages) do
    local ready, ids = {}, {}
    for _, rec in ipairs(e.slow_casts) do
      if msg.at >= rec.ready_at and msg.at <= rec.expires then
        ready[#ready + 1] = rec
        ids[rec.id] = true
      end
    end
    local n_ids, only_id = 0, nil
    for id in pairs(ids) do n_ids, only_id = n_ids + 1, id end
    if n_ids > 0 then
      local kept = {}
      for _, rec in ipairs(e.slow_casts) do
        if not (msg.at >= rec.ready_at and msg.at <= rec.expires) then kept[#kept + 1] = rec end
      end
      e.slow_casts = kept
      if n_ids == 1 then
        local pick
        for _, rec in ipairs(ready) do
          if not pick or rec.cast_at >= pick.cast_at then pick = rec end
        end
        if pick and rules.mark_slow_immune(e.memory, only_id, pick.name, pick.zone) then
          note(e, string.format("%s is immune to slow; not casting slow on it", pick.name or "The mob"), io)
        end
      end
    end
  end
end

-- ---------------------------------------------------------------- the tick

-- Memorizing can occupy a whole tick, so the script checks these stops before starting a gem too.
function M.pause_reason(world, s)
  if not world.in_game then return end
  local me = world.me
  if me.dead then return "you died; paused" end
  if s.rest.stop_hp > 0 and (me.hp or 100) < s.rest.stop_hp then
    return string.format("your health fell below %d%%; paused", s.rest.stop_hp)
  end
  if world.allowed[s.mode] == false then return "this server does not allow " .. s.mode .. " mode" end
end

function M.tick(e, world, s, io)
  if not e.running or not world.in_game then return end
  local why = M.pause_reason(world, s)
  if why then return M.pause(e, io, why) end
  read_song(e, world, s)
  slow_tick(e, world, io)
  local me = world.me
  -- A plan belongs to the mode that chose its moves. Cancel it before releasing a held
  -- walk or letting its unreachable marks influence the next target.
  local mode = watchdog.movement_mode(s, pet_hunting(s))
  if mode ~= e.reach_mode then
    if e.reach_mode and (e.reach.walk or e.stick_id ~= 0) then stop_moving(e, io) end
    watchdog.forget(e.reach)
    e.reach_mode = mode
  end
  release(e, world, io)
  if me.casting then hold(e, world, s, io) end
  world.fighting = false
  -- Losing the pet cancels a pending pull. Actual attackers still take priority.
  if pet_hunting(s) and not world.pet and e.engage_since then
    e.engage_id, e.engage_since = 0, nil
  end
  watchdog.zone(e.reach, world.zone)
  watchdog.expire(e.reach, world.now, function(id) return alive(world.spawn(id)) end)
  local f = fight_target(e, world, s, io)
  if f then return fight(e, world, s, io, f) end
  fight_over(e, world, s, io)
  if me.casting then return end
  if fire_rows(e, world, s, io) then return end
  if rest(e, world, s, io) then return end
  if s.mode == "hunter" then return hunt(e, world, s, io) end
  if s.mode == "assist" then return follow_assist(e, world, s, io) end
  e.status = s.style == "partial" and "Waiting for your target" or "Waiting for a fight"
end

return M
