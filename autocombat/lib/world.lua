-- Auto Combat: the world as one tick sees it, read from the client (mq.TLO and the hailstone module) into plain
-- tables for the pure parts (lib/conditions.lua, rules.lua, targeting.lua, engine.lua). Lookups that are not always
-- needed (a spawn by id, a spell, an item, readiness, the hunt list, path lengths) are functions, read when asked and
-- kept for the tick.
local mq = require('mq')
local hs = require('hailstone')

local M = {}

local CONS = { GREY = "grey", GREEN = "green", ["LIGHT BLUE"] = "lightblue", BLUE = "blue", WHITE = "white",
  YELLOW = "yellow", RED = "red" }

local BARD = 8 -- the class id: a bard sings on the move
local PET_CACHE_MS = 1000 -- how long the own-pet id list is trusted (hs.spawns reads every spawn)

-- Target types that do not use the selected target: Self casts on the caster, Group v1/v2 on the caster's group,
-- PB AE and caster/directional AEs around the caster, Hatelist on the caster's hatelist, and Pet/Pet2 pick the pet
-- themselves. Everything else (Single, targeted AE, lifetap, Free Target, ...) uses the selected target. Unknown or
-- older values keep the safe target switch.
local NO_SELECTED_TARGET = {
  ["Self"] = true, ["Group v1"] = true, ["Group v2"] = true,
  ["PB AE"] = true, ["AE PC v1"] = true, ["AE PC v2"] = true, ["AE Undead"] = true, ["AE Summoned"] = true,
  ["Caster PB PC"] = true, ["Caster PB NPC"] = true, ["Directional AE"] = true, ["Beam"] = true,
  ["Hatelist"] = true, ["Hatelist2"] = true, ["Pet"] = true, ["Pet2"] = true,
}

local function needs_selected_target(target_type)
  return not NO_SELECTED_TARGET[target_type or ""]
end

local pet_cache = { at = -1, me_id = nil, zone = nil, focus_id = nil, ids = {} }

-- Whether a spell slows attack speed (Spell.SlowPct, Hailstone's view of SPA 11 below 100% at the player's level).
-- Older clients without SlowPct give nil, which counts as not slowing.
local function slows_spell(sp)
  if not sp then return false end
  local ok, value = pcall(function() return sp.SlowPct() end)
  return ok and (tonumber(value) or 0) > 0
end

function M.spell_slows(sp) return slows_spell(sp) end

local function pct(v) return tonumber(v) or 100 end

-- Someone's pet, a swarm pet among them. A swarm pet (an animated corpse, a necromancer's skeletons, a wizard's
-- familiar burst ...) comes with no owner in its spawn record on stock EQEmu (NPC::PetOnSpawn); what marks it is the
-- surname "<owner>'s Pet" (the rule Pets:ClientPetsUseOwnerNameInLastName, on by default). A server with that rule
-- off sends nothing to tell it by, so a swarm pet there looks like any NPC.
-- Some are also named for their owner: "<owner>`s Animated Corpse" (Wake the Dead, Mob::WakeTheDead), and
-- "<owner>`s warder" and the like; the name counts when a player of that name is in the zone.
local function owned(sp)
  if sp.Type() == "Pet" then return true end -- one with an owner in its record
  local surname = (sp.Surname() or ""):lower()
  if surname:find("['`]s pet$") then return true end
  local owner = (sp.CleanName() or sp.Name() or ""):match("^(%a+)[`']s[ _]")
  return owner ~= nil and mq.TLO.Spawn('pc =' .. owner)() ~= nil
end

-- What a cure takes off: a buff with poison, disease or curse counters (Spawn.Poisoned, .Diseased, .Cursed). A client
-- older than these members reads them as NULL, the same as none.
local function cure_states(t, sp)
  t.poisoned = sp.Poisoned() ~= nil
  t.diseased = sp.Diseased() ~= nil
  t.cursed = sp.Cursed() ~= nil
end

-- Whether the player's own `name` buff is on a spawn whose buffs are known. Not Spawn.MyBuff: that compares the
-- buff's caster id with the player's, and OP_TargetBuffs (EQEmu's RoF2 encode) carries only the caster's name, so
-- on a target it never finds one. The buff list is read slot by slot, matched on the exact spell name and the
-- caster's name (another player's buff of the same name does not count).
local function my_buff_on(sp, name)
  local me = mq.TLO.Me
  local mine = {}
  for _, n in ipairs({ me.CleanName() or "", me.Name() or "" }) do
    if n ~= "" then mine[n:lower()] = true end
  end
  local want = name:lower()
  local count = tonumber(sp.BuffCount()) or 0
  for i = 1, count do
    local b = sp.Buff(i)
    local spell = b() and tostring(b()) or nil
    if spell and spell:lower() == want and mine[(b.Caster() or ""):lower()] then return true end
  end
  return false
end

-- A spawn (an MQ spawn value, already known to exist) as a table.
local function spawn_table(sp)
  local populated = sp.BuffsPopulated() == true
  local t = {
    id = sp.ID(),
    name = sp.CleanName() or sp.Name() or "?",
    hp = pct(sp.PctHPs()),
    dead = sp.Dead() == true or sp.Type() == "Corpse", -- Type too, for a client without Spawn.Dead
    distance = tonumber(sp.Distance()) or 9999,
    level = tonumber(sp.Level()) or 0,
    class_id = tonumber(sp.Class.ID()) or 0, -- service NPCs must not be hunted (e.g. Innkeep_Harold)
    named = sp.Named() == true,
    npc = sp.Type() == "NPC",
    pc = sp.Type() == "PC",
    con = CONS[sp.ConColor() or ""] ,
    x = tonumber(sp.X()) or 0, y = tonumber(sp.Y()) or 0, z = tonumber(sp.Z()) or 0,
    max_range = tonumber(sp.MaxRangeTo()) or 14,
    buffs_known = populated,
  }
  t.owned = owned(sp)
  t.los = sp.LineOfSight()
  -- What a buff tells: only when the server sent this spawn's buffs (Target.BuffsPopulated); unknown (nil) else.
  if populated then
    t.mezzed = sp.Mezzed() ~= nil
    t.slowed = sp.Slowed() ~= nil
    t.snared = sp.Snared() ~= nil
    t.rooted = sp.Rooted() ~= nil
    cure_states(t, sp)
    t.has_buff = function(name) return sp.Buff(name)() ~= nil end
    t.my_buff = function(name) return my_buff_on(sp, name) end
  end
  return t
end

local function spawn_by_id(id)
  if not id or id == 0 then return nil end
  local sp = mq.TLO.Spawn('id ' .. id)
  if not sp() then return nil end
  return spawn_table(sp)
end

-- HP is a whole percentage: a living NPC can still report 0. Only death or a missing spawn ends its life. An NPC's
-- pet reports Type "Pet", so only players are left out, not everything but "NPC".
function M.alive(id)
  local sp = mq.TLO.Spawn('id ' .. id)
  local kind = sp.Type()
  return sp() ~= nil and sp.Dead() ~= true and kind ~= "PC" and kind ~= "Corpse"
end

-- A boolean as the client gives it; nil for anything else (a client without the member).
local function bool_or_nil(v)
  if type(v) == "boolean" then return v end
  return nil
end

-- The player.
local function me_table(me, haters)
  local t = {
    id = me.ID(),
    name = me.CleanName() or me.Name() or "",
    hp = pct(me.PctHPs()), mana = pct(me.PctMana()), endurance = pct(me.PctEndurance()),
    current_mana = tonumber(me.CurrentMana()) or 0,
    casting = me.Casting() ~= nil,
    bard = tonumber(me.Class.ID()) == BARD, -- sings on the move; songs count as a cast
    moving = me.Moving() == true,
    sitting = me.Sitting() == true,
    feigned = me.Feigning() == true,
    -- The stance: standing as the client says (nil when it does not say), ducking (the client ducks a player itself
    -- under a low ceiling), stunned, and the raw StandState for the log (100 standing, 105 looting or binding
    -- wounds, 110 sitting, 111 ducking, 115 feigning). The client turns auto attack off every frame while the
    -- player is not standing.
    standing = bool_or_nil(me.Standing()),
    ducking = me.Ducking() == true,
    stunned = me.Stunned() == true,
    stand_state = tonumber(me.StandState()),
    dead = me.Dead() == true,
    combat = me.Combat() == true,     -- auto attack on
    in_combat = me.CombatState() == "COMBAT",
    haters = haters,
    x = tonumber(me.X()) or 0, y = tonumber(me.Y()) or 0, z = tonumber(me.Z()) or 0,
    distance = 0,
    los = true,
    buffs_known = true,
  }
  if t.bard and t.casting then
    -- The song: its name, what is left of its bar (nil on a client before 0.7.4-beta) and its cast time (lib/engine.lua
    -- tells the cast from the repeats after it).
    t.casting_name = me.Casting.Name() or ""
    t.cast_left = tonumber(me.CastTimeLeft())
    t.casting_ms = tonumber(me.Casting.MyCastTime()) or 0
  end
  cure_states(t, me)
  t.has_buff = function(name) return me.Buff(name)() ~= nil or me.Song(name)() ~= nil end
  t.my_buff = t.has_buff
  t.combat_state = t.in_combat
  return t
end

-- The mobs on the player: the extended target list's auto-hater slots (type 1) that hold a live spawn.
local function haters()
  local out = {}
  local n = tonumber(hs.player() and hs.player().xtarget_slots) or 0
  for i = 1, n do
    local x = hs.xtarget(i)
    if x and x.type == 1 and (x.spawn_id or 0) ~= 0 then
      local s = spawn_by_id(x.spawn_id)
      if s and not s.dead and not s.pc then out[#out + 1] = s end
    end
  end
  return out
end

-- How many mobs are on the player (the extended target's auto haters), without reading each one; for burn mode
-- while Auto Combat is paused.
function M.hater_count()
  local n = 0
  local slots = tonumber(hs.player() and hs.player().xtarget_slots) or 0
  for i = 1, slots do
    local x = hs.xtarget(i)
    if x and x.type == 1 and (x.spawn_id or 0) ~= 0 then n = n + 1 end
  end
  return n
end

-- The group member with the lowest health (not the player), and the main assist (or the one named).
local function group_tables(settings)
  local lowest, assist
  local my_name = mq.TLO.Me.Name()
  local g = mq.TLO.Group
  local count = tonumber(g.Members()) or 0
  for i = 1, count do
    local m = g.Member(i)
    local name = m and m.Name() or nil
    local sp = name and name ~= my_name and mq.TLO.Spawn('pc =' .. name)
    if sp and sp() then
      local t = spawn_table(sp)
      if not lowest or t.hp < lowest.hp then lowest = t end
    end
  end
  local want = settings.assist.who == "name" and settings.assist.name or nil
  if not want or want == "" then
    local ma = g.MainAssist
    want = ma and ma.Name() or nil
  end
  if want and want ~= "" then
    local sp = mq.TLO.Spawn('pc =' .. want)
    if sp() then assist = spawn_table(sp) end
  end
  return lowest, assist
end

-- ---------------------------------------------------------------- items with a click effect
-- /useitem's slots: 0..22 worn, 23..32 the general slots (a bag's items by their place in it, from 0).
local WORN_LAST, GENERAL_FIRST, GENERAL_LAST = 22, 23, 32

-- Calls fn(item, slot, sub) for each item the player carries (worn, the general slots and their bags); stops when fn
-- returns true.
local function carried(fn)
  for slot = 0, GENERAL_LAST do
    local it = hs.item(slot)
    if it then
      if fn(it, slot, nil) then return end
      if slot >= GENERAL_FIRST and (it.bag_slots or 0) > 0 then
        for sub = 0, it.bag_slots - 1 do
          local b = hs.item(slot, sub)
          if b and fn(b, slot, sub) then return end
        end
      end
    end
  end
end

-- An item with a click effect as a table: where it is, its click spell (and what the spell is), cast time (ms),
-- recast (s) and how long it still has to go, charges.
local function click_table(it, slot, sub)
  local sp = mq.TLO.Spell(it.click_spell)
  local known = sp() ~= nil
  local target_type = known and (sp.TargetType() or "") or ""
  local needs_target
  if known then needs_target = needs_selected_target(target_type) end
  return {
    name = it.name, id = it.id, icon = it.icon, slot = slot, sub = sub, worn = slot <= WORN_LAST,
    spell_id = it.click_spell, spell = known and (sp.Name() or "") or "",
    cast_time = tonumber(it.click_cast_time) or 0, recast = tonumber(it.click_recast) or 0,
    ready_in = tonumber(it.click_ready_in) or 0, level = tonumber(it.click_level) or 0,
    req_level = tonumber(it.req_level) or 0, charges = tonumber(it.charges) or 0,
    max_charges = tonumber(it.click_max_charges) or -1,
    range = known and tonumber(sp.Range()) or 0, self_only = target_type == "Self",
    needs_target = needs_target,
    beneficial = known and sp.Beneficial() == true, slow = known and slows_spell(sp) or false,
    target_type = target_type,
    duration = known and tonumber(sp.Duration.TotalSeconds()) or 0, ae_range = known and tonumber(sp.AERange()) or 0,
  }
end

-- Every item the player carries with a click effect, for the Items page's picker.
function M.clickies()
  local out = {}
  carried(function(it, slot, sub)
    if (it.click_spell or 0) > 0 then out[#out + 1] = click_table(it, slot, sub) end
  end)
  return out
end

-- Where each item was found last (by lower-case name), and when one was last looked for and not found: an item
-- that has moved is looked for again, one not carried at most every 2 s (a search reads every slot).
local item_at, item_missed = {}, {}

local function find_item(name, now)
  local key = name:lower()
  local at = item_at[key]
  if at then
    local it = hs.item(at[1], at[2])
    if it and it.name:lower() == key and (it.click_spell or 0) > 0 then return click_table(it, at[1], at[2]) end
    item_at[key] = nil
  end
  if item_missed[key] and now - item_missed[key] < 2000 then return nil end
  local found
  carried(function(it, slot, sub)
    if (it.click_spell or 0) > 0 and it.name:lower() == key then
      found = click_table(it, slot, sub)
      return true
    end
  end)
  if found then
    item_at[key], item_missed[key] = { found.slot, found.sub }, nil
  else
    item_missed[key] = now
  end
  return found
end

-- A member of a top-level TLO, read without trusting it is there: nil when the TLO (its plugin) or the member is
-- missing, or the member has no value.
local function tlo_member(tlo_name, member)
  local tlo = mq.TLO[tlo_name]
  if tlo == nil then return nil end
  local read = tlo[member]
  if read == nil then return nil end
  return (read())
end

-- A boolean member: true or false as the client says, nil when unknown.
local function tlo_bool(tlo_name, member)
  local v = tlo_member(tlo_name, member)
  if type(v) == "boolean" then return v end
  return nil
end

-- The stick's state (MQ2MoveUtils' ${Stick}): whether a stick runs, whether it is within its distance (or the
-- target's reach without a stick distance), and the spawn id it keeps to (0 none). Each field is nil when unknown.
local function stick_table()
  return {
    active = tlo_bool("Stick", "Active"),
    stopped = tlo_bool("Stick", "Stopped"),
    target = tonumber(tlo_member("Stick", "StickTarget")),
  }
end

-- The snapshot. `settings` (repaired) says which assist; `allowed` which modes the server lets run.
function M.read(settings, allowed, faction_lookup, slow_lookup)
  local now = mq.gettime()
  local w = { now = now, allowed = allowed or {} }
  w.in_game = mq.TLO.EverQuest.GameState() == "INGAME" and mq.TLO.Me() ~= nil
  if not w.in_game then
    w.me = { haters = 0 }
    w.haters = {}
    return w
  end
  w.haters = haters()
  w.me = me_table(mq.TLO.Me, #w.haters)
  w.target_id = tonumber(mq.TLO.Target.ID()) or 0
  w.target = w.target_id ~= 0 and spawn_by_id(w.target_id) or nil
  w.zone = mq.TLO.Zone.ShortName() or ""
  local pet = mq.TLO.Me.Pet
  if pet() and (tonumber(pet.ID()) or 0) ~= 0 then
    w.pet = spawn_by_id(pet.ID())
    if w.pet then
      -- What the pet attacks (Pet.Target). Pet.Combat is a boolean on a client that has both and nil on an older one,
      -- where Target is nil as well: then the pet's target is unknown, not "none".
      w.pet.target_known = pet.Combat() ~= nil
      w.pet.target_id = tonumber(pet.Target.ID()) or 0
    end
  end
  -- Every own pet, for the multi-pet pet order on Project Triune. hs.spawns() is costly: cache the ids for a second
  -- (keyed on the character, zone and focused pet), read each pet's spawn data per tick. Without hs.spawns (or with no
  -- owned pets) fall back to the focused pet.
  w.pets = {}
  if type(hs.spawns) == "function" then
    local focus_id = w.pet and w.pet.id or 0
    local cache_ok = pet_cache.me_id == w.me.id and pet_cache.zone == w.zone and pet_cache.focus_id == focus_id
      and now >= pet_cache.at and now - pet_cache.at < PET_CACHE_MS
    if not cache_ok then
      local ids = {}
      local list = hs.spawns() or {}
      for _, sp in ipairs(list) do
        if sp.id and sp.id ~= w.me.id and sp.owner == w.me.id and not sp.corpse and not sp.mercenary then
          ids[#ids + 1] = sp.id
        end
      end
      table.sort(ids)
      pet_cache.me_id, pet_cache.zone, pet_cache.focus_id, pet_cache.at, pet_cache.ids =
        w.me.id, w.zone, focus_id, now, ids
    end
    for _, id in ipairs(pet_cache.ids) do
      local sp = spawn_by_id(id)
      if sp and not sp.dead then w.pets[#w.pets + 1] = sp end
    end
  end
  if #w.pets == 0 and w.pet then w.pets[1] = w.pet end
  w.group, w.assist = group_tables(settings)
  w.nav_active = mq.TLO.Navigation.Active() == true
  -- /stick pause and unpause (Hailstone 0.7.4-beta), which came with Stick.Stopped: a boolean there, nothing before.
  w.can_hold = type(tlo_member("Stick", "Stopped")) == "boolean"
  -- Whether our stick still runs: the fight faces the mob once the client ends it by itself, and repositioning sticks
  -- again. Cheap (three members of one TLO), so always read.
  w.stick = stick_table()
  -- A stalled walk only matters to repositioning; without it MoveUtils is not read at all.
  if settings.general.reposition then
    w.move_stuck = tlo_bool("MoveUtils", "Stuck")
  end
  function w.mob_con(id, name)
    return faction_lookup and faction_lookup(id, w.zone, w.now, name) or nil
  end

  function w.mob_slow(id, name)
    return slow_lookup and slow_lookup(id, w.zone, w.now, name) or nil
  end

  local spawns = {}
  function w.spawn(id)
    if spawns[id] == nil then spawns[id] = spawn_by_id(id) or false end
    return spawns[id] or nil
  end

  -- A spell by name: the gem it is in, whether that is ready, its range, cast time, mana, and whether it can only
  -- go on the caster (target type 6, Self).
  local spells = {}
  function w.spell(name)
    if spells[name] ~= nil then return spells[name] or nil end
    local sp = mq.TLO.Spell(name)
    if not sp() then
      spells[name] = false
      return nil
    end
    local gem = mq.TLO.Me.Gem(name)()
    local target_type = sp.TargetType() or ""
    local t = {
      gem = tonumber(gem),
      ready = gem ~= nil and mq.TLO.Me.SpellReady(name)() == true,
      range = tonumber(sp.Range()) or 0,
      cast_time = tonumber(sp.MyCastTime()) or 0,
      mana = tonumber(sp.Mana()) or 0,
      self_only = target_type == "Self",
      needs_target = needs_selected_target(target_type),
      target_type = target_type,
      slow = slows_spell(sp),
    }
    spells[name] = t
    return t
  end

  -- A carried item with a click effect, by name (nil: not carried, or no click).
  local items = {}
  function w.item(name)
    if items[name] == nil then items[name] = find_item(name, now) or false end
    return items[name] or nil
  end

  -- What an ability row needs: an AA's cast spell from AltAbility.Spell, or the spell of that name for a
  -- discipline/skill, with its target type and whether it slows. nil when the client does not know it (the engine
  -- then keeps the safe target switch).
  local abilities = {}
  function w.ability(kind, name)
    local key = tostring(kind) .. ":" .. tostring(name)
    if abilities[key] ~= nil then return abilities[key] or nil end
    local sp
    if kind == "aa" then
      local aa = mq.TLO.AltAbility and mq.TLO.AltAbility(name)
      if not (aa and aa()) then
        abilities[key] = false
        return nil
      end
      sp = aa.Spell
    else
      local s = mq.TLO.Spell(name)
      if s and s() then sp = s end
    end
    if not sp or not sp() then
      abilities[key] = false
      return nil
    end
    local target_type = sp.TargetType() or ""
    local t = { target_type = target_type, needs_target = needs_selected_target(target_type), slow = slows_spell(sp) }
    abilities[key] = t
    return t
  end

  -- Whether a row's action slows the target's attack speed. Any row kind is checked: spells, item click spells and
  -- abilities (an AA's or discipline's cast spell).
  function w.slows(row)
    if row.kind == "spell" then
      local s = w.spell(row.name)
      return s ~= nil and s.slow == true
    end
    if row.kind == "item" then
      local it = w.item(row.name)
      return it ~= nil and it.slow == true
    end
    local a = w.ability(row.kind, row.name)
    return a ~= nil and a.slow == true
  end

  function w.ready(row)
    if row.kind == "item" then
      local it = w.item(row.name)
      if not it then return false, "not carried" end
      if it.ready_in > 0 then return false, "ready in " .. it.ready_in .. "s" end
      if it.max_charges > 0 and it.charges == 0 then return false, "no charges" end
      return true
    end
    if row.kind == "spell" then
      local s = w.spell(row.name)
      if not s then return false, "unknown spell" end
      if not s.gem then return false, "not memorized" end
      if not s.ready then return false, "not ready" end
      if s.mana > w.me.current_mana then return false, "mana" end
      return true
    end
    local member = row.kind == "skill" and "AbilityReady" or row.kind == "disc" and "CombatAbilityReady"
        or "AltAbilityReady"
    if mq.TLO.Me[member](row.name)() == true then return true end
    return false, "not ready"
  end

  -- The walk to a spawn over the mesh; nil when there is none (yet).
  function w.path_length(id)
    local len = tonumber(mq.TLO.Navigation.PathLength('id ' .. id)())
    if not len or len < 0 then return nil end
    return len
  end
  local nav = mq.TLO.Navigation
  w.mesh = {
    loaded = nav.MeshLoaded() == true,
    complete = nav.MeshComplete() == true,
    built = tonumber(nav.TilesBuilt()) or 0,
    total = tonumber(nav.TilesTotal()) or 0,
  }

  -- What the game itself lets a player target: the Targetable flag on and body type not 11 (EQEmu's NoTarget, which
  -- servers give portal and trigger NPCs such as Project Triune's #TPTriggerN). Spawn.Targetable is the flag alone.
  local function targetable(s)
    return s.Targetable() ~= false and tonumber(s.BodyType()) ~= 11
  end

  -- The live NPCs within 400 of me, not pets and not untargetable ones, for the count conditions (read once a tick,
  -- when asked).
  local npcs
  function w.npcs()
    if not npcs then
      npcs = {}
      local list = mq.getFilteredSpawns(function(s)
        return s.Type() == "NPC" and s.Dead() ~= true and (tonumber(s.Distance3D()) or 9999) <= 400
          and targetable(s) and not owned(s)
      end)
      for _, s in ipairs(list) do
        npcs[#npcs + 1] = { id = s.ID(), x = tonumber(s.X()) or 0, y = tonumber(s.Y()) or 0, z = tonumber(s.Z()) or 0,
          hp = tonumber(s.PctHPs()) or 0 }
      end
    end
    return npcs
  end

  -- Hunter: the live NPCs in the zone (not pets), each marked when another player is within the settings' radius.
  function w.hunt_spawns()
    local t = settings.targeting
    local players = {}
    for _, s in ipairs(mq.getFilteredSpawns(function(s) return s.Type() == "PC" and s.ID() ~= w.me.id end)) do
      players[#players + 1] = { tonumber(s.X()) or 0, tonumber(s.Y()) or 0 }
    end
    local out = {}
    local list = mq.getFilteredSpawns(function(s)
      return s.Type() == "NPC" and s.Dead() ~= true and targetable(s) and not owned(s)
    end)
    for _, s in ipairs(list) do
      local x = spawn_table(s)
      x.faction_con = w.mob_con(x.id, x.name)
      for _, p in ipairs(players) do
        local dx, dy = p[1] - x.x, p[2] - x.y
        if dx * dx + dy * dy <= t.player_radius * t.player_radius then x.players_near = true end
      end
      out[#out + 1] = x
    end
    return out
  end

  return w
end

return M
