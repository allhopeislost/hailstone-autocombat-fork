local settings = require('lib.settings')
local engine = require('lib.engine')
local fake = require('fake')

-- MQ values are callable, with callable members. Read the real adapter against a small client-shaped fixture.
local function value(fields, exists)
  return setmetatable({}, {
    __call = function() if exists ~= false then return true end end,
    __index = function(_, name)
      local field = fields[name]
      if type(field) == "table" then return field end
      if type(field) == "function" then return field end
      return function() return field end
    end,
  })
end

local function client(spawns, xtargets, target_id, me)
  local state = { spawns = spawns, xtargets = xtargets or {}, target_id = target_id or 0, now = 100000,
    zone = "testzone", me_id = 1 }
  local absent = value({}, false)
  -- s.buff_list = { { "Spell", "Caster" }, ... }: the target's buffs as OP_TargetBuffs gives them (a caster name, no
  -- caster id, so the client's MyBuff finds none of them).
  local function buff_fields(s)
    local list = s.buff_list or {}
    local buff = setmetatable({}, { __call = function(_, i)
      local b = list[i]
      return setmetatable({}, {
        __call = function() return b and b[1] or nil end,
        __index = function(_, name) return function() return name == "Caster" and b and b[2] or nil end end,
      })
    end })
    local absent_buff = setmetatable({}, { __call = function() return nil end,
      __index = function() return function() return nil end end })
    return #list, buff, absent_buff
  end
  local function spawn(s)
    local count, buff, my_buff = buff_fields(s)
    return value({ BuffCount = count, Buff = buff,
      MyBuff = setmetatable({}, { __call = function() return my_buff end }), -- never finds one
      ID = s.id, Name = s.name or ("mob" .. s.id), CleanName = s.name or ("mob" .. s.id),
      Type = s.kind or "NPC", PctHPs = s.hp, Dead = s.dead == true, Distance = s.distance or 10,
      Distance3D = s.distance or 10, Level = 10, Class = value({ ID = s.class or 1 }), ConColor = "WHITE", X = s.x or 0, Y = s.y or 0, Z = s.z or 0,
      Surname = s.surname, BodyType = s.body or 1, Targetable = s.targetable ~= false,
      MaxRangeTo = 14, LineOfSight = true, BuffsPopulated = s.buffs == true, Poisoned = s.poisoned,
      Diseased = s.diseased, Cursed = s.cursed })
  end
  local mq = { TLO = {}, gettime = function() return state.now end }
  -- Me.Pet from state.pet = { id, combat, target }: combat nil is a client without Pet.Combat and Pet.Target.
  local pet = setmetatable({}, {
    __call = function() if state.pet then return true end end,
    __index = function(_, name)
      local p = state.pet or {}
      if name == "Target" then return value({ ID = p.target }, p.target ~= nil) end
      if name == "ID" then return function() return p.id end end
      if name == "Combat" then return function() return p.combat end end
      return function() return nil end
    end,
  })
  mq.TLO.Me = value({ ID = function() return state.me_id end, Name = "Tester", CleanName = "Tester", PctHPs = 100, PctMana = 100,
    PctEndurance = 100, CurrentMana = 1000, Combat = true, CombatState = "COMBAT", Pet = pet,
    Gem = function(name)
      return function() return state.gems and state.gems[name] or nil end
    end,
    SpellReady = function(name)
      return function()
        local sp = state.spells and state.spells[name]
        return sp and sp.ready == true
      end
    end,
    Poisoned = me and me.poisoned, Diseased = me and me.diseased, Cursed = me and me.cursed,
    Class = value({ ID = me and me.class or 1 }),
    Standing = me and me.standing, Ducking = me and me.ducking, Stunned = me and me.stunned,
    StandState = me and me.stand_state,
    Casting = value({ Name = me and me.song, MyCastTime = me and me.song_ms }, me ~= nil and me.song ~= nil) })
  -- A client with /stick pause has Stick.Stopped (me.old_client: one without).
  mq.TLO.EverQuest = value({ GameState = "INGAME" })
  mq.TLO.Group = value({ Members = 0, MainAssist = absent })
  mq.TLO.Navigation = value({ Active = false, MeshLoaded = true, MeshComplete = true, TilesBuilt = 1, TilesTotal = 1 })
  mq.TLO.Navigation.PathLength = function() return function() return 100 end end
  mq.TLO.Zone = value({ ShortName = function() return state.zone end })
  mq.TLO.Target = { ID = function() return state.target_id end }
  -- A plugin's TLO (Stick, MoveUtils) from state.plugin_tlos, each lookup counted in state.tlo_reads; absent unless set.
  state.plugin_tlos, state.tlo_reads = {}, {}
  mq.TLO.Spell = function(name)
    local sp = state.spells and (state.spells[name] or state.spells[tostring(name)])
    return sp and value(sp, true) or absent
  end
  -- AltAbility[name].Spell: an AA's cast spell, from state.alt_abilities[name] = { spell = "<spell name>" }.
  mq.TLO.AltAbility = function(name)
    local a = state.alt_abilities and state.alt_abilities[name]
    if not a then return absent end
    local sp = a.spell and state.spells and state.spells[a.spell]
    return value({ Spell = sp and value(sp, true) or absent }, true)
  end
  -- A client with /stick pause has Stick.Stopped (me.old_client: one without).
  local stick = {}
  if not (me and me.old_client) then stick.Stopped = false end
  state.plugin_tlos.Stick = value(stick)
  setmetatable(mq.TLO, { __index = function(_, name)
    state.tlo_reads[name] = (state.tlo_reads[name] or 0) + 1
    return state.plugin_tlos[name]
  end })
  mq.TLO.Spawn = function(query)
    local id = tonumber(query:match("^id (%d+)$"))
    local name = query:match("^pc =(.+)$")
    for _, s in ipairs(state.spawns) do
      if s.id == id or (name and s.kind == "PC" and s.name == name) then return spawn(s) end
    end
    return absent
  end
  mq.getFilteredSpawns = function(filter)
    local out = {}
    for _, s in ipairs(state.spawns) do
      local sp = spawn(s)
      if filter(sp) then out[#out + 1] = sp end
    end
    return out
  end
  local hs = {
    player = function() return { xtarget_slots = #state.xtargets } end,
    xtarget = function(i) return state.xtargets[i] end,
  }
  state.hs = hs
  local saved_mq, saved_hs, saved_world = package.loaded.mq, package.loaded.hailstone, package.loaded['lib.world']
  package.loaded.mq, package.loaded.hailstone, package.loaded['lib.world'] = mq, hs, nil
  local ok, world = pcall(require, 'lib.world')
  package.loaded.mq, package.loaded.hailstone, package.loaded['lib.world'] = saved_mq, saved_hs, saved_world
  if not ok then error(world) end
  return state, world
end

local function ids(list)
  local out = {}
  for _, s in ipairs(list) do out[s.id] = s end
  return out
end

case("world: zero percent stays on the hater list until death or despawn", function()
  local state, world = client({
    { id = 10, hp = 0 },
    { id = 11, hp = 80, dead = true, kind = "Corpse" },
    { id = 12, hp = 100, kind = "PC" },
  }, {
    { type = 1, spawn_id = 10 }, { type = 1, spawn_id = 11 }, { type = 1, spawn_id = 12 },
    { type = 1, spawn_id = 99 }, { type = 2, spawn_id = 10 }, { type = 1, spawn_id = 0 },
  }, 10)
  local w = world.read(settings.defaults())
  eq(#w.haters, 1, "only the living NPC is a hater")
  eq(w.haters[1] and w.haters[1].id, 10, "the zero-percent NPC stays")
  eq(w.me.haters, 1, "combat count keeps it")
  eq(w.target.hp, 0, "health percentage remains zero")
  eq(w.target.dead, false, "zero percentage is not death")
  eq(w.spawn(11).dead, true, "death state copied independently of HP")
  eq(w.spawn(99), nil, "despawn is absent")
  check(world.alive(10), "zero-percent NPC remains alive for marks")
  check(not world.alive(11), "corpse with stale positive HP is not alive")
  check(not world.alive(99), "missing spawn is not alive")
  check(not world.alive(12), "player is not a live combat NPC")
  local e, io = engine.new(), fake.io()
  engine.force(e, 10, "mob10", io)
  engine.update_marks(e, { 10 }, world.alive, io)
  eq(e.force_id, 10, "force stays until actual death")
  state.spawns[1].dead, state.spawns[1].kind = true, "Corpse"
  eq(#world.read(settings.defaults()).haters, 0, "corpse leaves the hater list")
  engine.update_marks(e, { 10 }, world.alive, io)
  eq(e.force_id, 0, "corpse clears force even if extended target slot remains")
end)

case("world: the pet's target is read, and unknown on a client without Pet.Target", function()
  local state, world = client({ { id = 9, hp = 100 }, { id = 50, hp = 100, kind = "Pet" } }, {}, 9)
  eq(world.read(settings.defaults()).pet, nil, "no pet")
  state.pet = { id = 50, combat = true, target = 9 }
  local p = world.read(settings.defaults()).pet
  eq(p.id, 50, "the pet")
  eq(p.target_known, true, "its target can be read")
  eq(p.target_id, 9, "what it attacks")
  state.pet = { id = 50, combat = false }
  p = world.read(settings.defaults()).pet
  eq(p.target_known, true, "still known")
  eq(p.target_id, 0, "nothing")
  state.pet = { id = 50 }
  p = world.read(settings.defaults()).pet
  eq(p.target_known, false, "an older client: unknown")
  eq(p.target_id, 0, "and no target id")
end)

case("world: a corpse is dead even where the client has no Spawn.Dead", function()
  local _, world = client({ { id = 30, hp = 50, kind = "Corpse" } }, { { type = 1, spawn_id = 30 } }, 30)
  local w = world.read(settings.defaults())
  eq(w.spawn(30).dead, true, "Type Corpse is death")
  eq(#w.haters, 0, "not a hater")
  check(not world.alive(30), "not alive for marks")
end)

case("world: an NPC's pet on the extended target list is a hater and alive", function()
  local _, world = client({ { id = 20, hp = 0, kind = "Pet" } }, { { type = 1, spawn_id = 20 } }, 20)
  local w = world.read(settings.defaults())
  eq(#w.haters, 1, "the pet attacking us is a hater")
  check(world.alive(20), "a pet at zero percent is alive for marks")
end)

case("world: hunter and nearby NPC lists retain zero percent with their other filters", function()
  local _, world = client({
    { id = 10, hp = 0 },
    { id = 11, hp = 0, distance = 500, x = 500 },
    { id = 12, hp = 80, dead = true, kind = "Corpse" },
    { id = 13, hp = 80, dead = true },
    { id = 14, hp = 100, kind = "Pet" },
    { id = 15, hp = 100, surname = "Tester`s Pet" },
    { id = 16, hp = 100, targetable = false },
    { id = 17, hp = 100, body = 11 },
    { id = 18, hp = 100, kind = "PC", name = "Other", x = 500 },
  })
  local w = world.read(settings.defaults())
  local hunt = w.hunt_spawns()
  eq(#hunt, 2, "only living targetable unowned NPCs")
  local by_id = ids(hunt)
  check(by_id[10] ~= nil and by_id[11] ~= nil, "both zero-percent NPCs remain")
  eq(by_id[10] and by_id[10].hp, 0, "hunter retains actual HP")
  check(by_id[11] and by_id[11].players_near, "nearby player marker remains")
  check(by_id[10] and not by_id[10].players_near, "distant player does not mark it")
  local nearby = w.npcs()
  eq(#nearby, 1, "nearby list retains the 400-unit bound and other filters")
  eq(nearby[1] and nearby[1].id, 10, "zero-percent NPC counts nearby")
  eq(nearby[1] and nearby[1].hp, 0, "count snapshot keeps actual HP")
end)

case("world and engine: hunter finishes a living zero-percent target before choosing another", function()
  for _, ending in ipairs({ "corpse", "despawn" }) do
    local mob = { id = 10, hp = 1, name = "a gnoll" }
    local next_mob = { id = 11, hp = 100, name = "another gnoll", x = 100, distance = 100 }
    local state, world = client({ mob, next_mob }, { { type = 1, spawn_id = 10 } }, 10)
    local s, e, io = settings.repair({ mode = "hunter" }), engine.new(), fake.io()
    engine.start(e, io)
    engine.tick(e, world.read(s), s, io)
    eq(e.fight_id, 10, ending .. ": starts fighting")
    mob.hp, state.now = 0, state.now + 1000
    io.clear()
    engine.tick(e, world.read(s), s, io)
    eq(e.fight_id, 10, ending .. ": keeps fighting at zero percent")
    check(not io.has('/attack off') and not io.has('/stick off'), ending .. ": keeps combat active")
    eq(e.hunt, nil, ending .. ": does not select the next mob early")
    if ending == "corpse" then mob.kind, mob.dead = "Corpse", true else state.spawns = { next_mob } end
    state.now = state.now + 1000
    io.clear()
    engine.tick(e, world.read(s), s, io)
    eq(e.fight_id, 0, ending .. ": fight ends on actual death or removal")
    check(io.has('/attack off') and io.has('/stick off'), ending .. ": stops the completed fight")
    eq(e.hunt and e.hunt.id, 11, ending .. ": may choose the next mob now")
  end
end)

case("world: poisoned, diseased and cursed from the client's spawn members, unknown without the target's buffs", function()
  local _, world = client({
    { id = 10, buffs = true, diseased = "Plague" },
    { id = 11, poisoned = "Venom" }, -- its buffs were not sent: the states stay unknown
  }, {}, 10, { poisoned = "Spider Venom", cursed = "Curse of Rot" })
  local w = world.read(settings.defaults())
  eq(w.me.poisoned, true, "me poisoned")
  eq(w.me.diseased, false, "me not diseased")
  eq(w.me.cursed, true, "me cursed")
  eq(w.target.diseased, true, "target diseased")
  eq(w.target.poisoned, false, "target not poisoned")
  eq(w.spawn(11).poisoned, nil, "unknown without its buffs")
end)

case("world: my debuff on the target is found by its caster's name, not by Spawn.MyBuff", function()
  -- OP_TargetBuffs carries the caster's name only: the client's MyBuff never finds the player's own debuff there.
  local _, world = client({
    { id = 10, buffs = true, buff_list = { { "Splurt", "Other" }, { "Splurt", "tester" }, { "Venom of the Snake", "Other" } } },
  }, {}, 10)
  local t = world.read(settings.defaults()).target
  eq(t.my_buff("Splurt"), true, "mine, among another's of the same name (the caster's name case aside)")
  eq(t.my_buff("splurt"), true, "the spell name case aside")
  eq(t.my_buff("Venom of the Snake"), false, "another player's is not mine")
  eq(t.my_buff("Imprecation"), false, "not on it")
  eq(t.my_buff("Splur"), false, "only the exact name")
end)

case("world: a client with /stick pause can hold; a bard is known", function()
  local _, world = client({}, {}, 0, { class = 8 })
  local w = world.read(settings.defaults())
  eq(w.can_hold, true, "Stick.Stopped: /stick pause is there")
  eq(w.me.bard, true, "a bard")
  local _, old = client({}, {}, 0, { old_client = true })
  local o = old.read(settings.defaults())
  eq(o.can_hold, false, "an older client: no hold")
  eq(o.me.bard, false, "not a bard")
end)

case("world: a bard's song: its name and its own cast time", function()
  local _, world = client({}, {}, 0, { class = 8, song = "Selo's Accelerando", song_ms = 3000 })
  local w = world.read(settings.defaults())
  eq(w.me.bard, true, "a bard")
  eq(w.me.casting, true, "the client calls the song casting")
  eq(w.me.casting_name, "Selo's Accelerando", "its name")
  eq(w.me.casting_ms, 3000, "its cast time")
  local _, other = client({}, {}, 0, {})
  local o = other.read(settings.defaults())
  eq(o.me.bard, false, "not a bard")
  eq(o.me.casting_name, nil, "no song read")
end)

local function reposition_on()
  local s = settings.defaults()
  s.general.reposition = true
  return s
end

case("world: with reposition on, the stick and a stalled walk are read", function()
  local state, world = client({ { id = 9, hp = 100 } }, {}, 9)
  state.plugin_tlos.Stick = value({ Active = true, Stopped = false, StickTarget = 9 })
  state.plugin_tlos.MoveUtils = value({ Stuck = true })
  local w = world.read(reposition_on())
  eq(w.stick.active, true, "a stick runs")
  eq(w.stick.stopped, false, "not yet within its distance")
  eq(w.stick.target, 9, "the spawn it keeps to")
  eq(w.move_stuck, true, "the walk has stalled")
  state.plugin_tlos.Stick = value({ Active = false, Stopped = true, StickTarget = 0 })
  state.plugin_tlos.MoveUtils = value({ Stuck = false })
  w = world.read(reposition_on())
  eq(w.stick.active, false, "no stick")
  eq(w.stick.stopped, true, "the target within range")
  eq(w.stick.target, 0, "no stick spawn")
  eq(w.move_stuck, false, "the walk gains ground")
end)

case("world: with reposition on, a missing plugin TLO or member is unknown, not an error", function()
  local state, world = client({}, {}, 0)
  state.plugin_tlos.Stick = nil
  local w = world.read(reposition_on())
  check(w.stick ~= nil, "the stick table is there")
  eq(w.stick.active, nil, "no Stick TLO: active unknown")
  eq(w.stick.stopped, nil, "stopped unknown")
  eq(w.stick.target, nil, "target unknown")
  eq(w.move_stuck, nil, "no MoveUtils TLO: unknown")
  state.plugin_tlos.Stick = value({ Active = true })
  state.plugin_tlos.MoveUtils = value({ Stuck = nil })
  w = world.read(reposition_on())
  eq(w.stick.active, true, "the member there is read")
  eq(w.stick.stopped, nil, "a member without a value is unknown")
  eq(w.stick.target, nil, "and so is the id")
  eq(w.move_stuck, nil, "Stuck without a value is unknown")
end)

case("world: with reposition off, the stick is still read but MoveUtils is not", function()
  local state, world = client({}, {}, 0)
  -- The stick is read either way: the fight faces the mob when the client ends our stick by itself, reposition or not.
  -- A stalled walk only matters to repositioning, so MoveUtils stays unread.
  state.plugin_tlos.Stick = value({ Active = false, Stopped = false, StickTarget = 0 })
  state.plugin_tlos.MoveUtils = value({ Stuck = true })
  local w = world.read(settings.defaults())
  check(w.stick ~= nil, "the stick state is there")
  eq(w.stick.active, false, "the stick is not running")
  eq(w.stick.target, 0, "no stick spawn")
  eq(w.move_stuck, nil, "no stuck state")
  eq(state.tlo_reads.MoveUtils, nil, "the MoveUtils TLO was not looked up")
  state.plugin_tlos.Stick = nil
  w = world.read(settings.defaults())
  eq(w.stick.active, nil, "no Stick TLO: unknown, not an error")
end)

case("world: the player's stance: standing, ducking, stunned and the stand state; unknown on a client without them", function()
  local _, world = client({}, {}, 0, { standing = false, ducking = true, stunned = true, stand_state = 111 })
  local me = world.read(settings.defaults()).me
  eq(me.standing, false, "not standing")
  eq(me.ducking, true, "ducking")
  eq(me.stunned, true, "stunned")
  eq(me.stand_state, 111, "the stand state")
  local _, up = client({}, {}, 0, { standing = true, stand_state = 100 })
  local u = up.read(settings.defaults()).me
  eq(u.standing, true, "standing")
  eq(u.ducking, false, "not ducking")
  local _, old = client({}, {}, 0, {})
  local o = old.read(settings.defaults()).me
  eq(o.standing, nil, "standing unknown")
  eq(o.stand_state, nil, "stand state unknown")
  eq(o.ducking, false, "ducking reads false")
end)

case("world: own pets are read from hs.spawns, excluding self, others, mercenaries, corpses and dead pets", function()
  local state, world = client({
    { id = 50, hp = 100, kind = "Pet" }, { id = 51, hp = 100, kind = "Pet" }, { id = 52, hp = 100, kind = "Pet" },
    { id = 53, hp = 100, kind = "Pet" }, { id = 54, hp = 100, kind = "Pet" }, { id = 55, hp = 100, kind = "Pet" },
    { id = 56, hp = 100, kind = "Pet", dead = true },
  }, {}, 9)
  state.pet = { id = 50, combat = true, target = 9 }
  state.hs.spawns = function() return {
    { id = 52, owner = 1 }, { id = 50, owner = 1 }, { id = 51, owner = 1 }, { id = 1, owner = 1 },
    { id = 53, owner = 2 }, { id = 54, owner = 1, mercenary = true }, { id = 55, owner = 1, corpse = true },
    { id = 56, owner = 1 },
  } end
  local w = world.read(settings.defaults())
  eq(#w.pets, 3, "three own living pets")
  eq(w.pets[1].id, 50, "sorted by id first")
  eq(w.pets[2].id, 51, "second")
  eq(w.pets[3].id, 52, "third")
  eq(w.pet.id, 50, "the focused pet stays w.pet")
end)

case("world: the pet id list is cached for a second and refreshed on zone, character, focus or clock going back", function()
  local state, world = client({
    { id = 50, hp = 100, kind = "Pet" }, { id = 51, hp = 100, kind = "Pet" },
  }, {}, 9)
  state.pet = { id = 50, combat = true, target = 9 }
  local calls = 0
  state.hs.spawns = function()
    calls = calls + 1
    return { { id = 50, owner = state.me_id }, { id = 51, owner = state.me_id } }
  end
  local w = world.read(settings.defaults())
  eq(calls, 1, "first read")
  eq(w.zone, "testzone", "zone is set before the pet block")
  state.now = 100500
  world.read(settings.defaults())
  eq(calls, 1, "within the cache second")
  state.now = 101000
  world.read(settings.defaults())
  eq(calls, 2, "after the cache second")
  state.zone = "otherzone"
  w = world.read(settings.defaults())
  eq(calls, 3, "zone change refreshes at once")
  eq(w.zone, "otherzone", "new zone kept")
  state.pet = { id = 51, combat = true, target = 9 }
  world.read(settings.defaults())
  eq(calls, 4, "focus change refreshes at once")
  state.me_id = 2
  world.read(settings.defaults())
  eq(calls, 5, "character change refreshes at once")
  state.now = 100000
  world.read(settings.defaults())
  eq(calls, 6, "a clock going back refreshes at once")
end)

case("world: without hs.spawns or with an empty list, w.pets falls back to the focused pet", function()
  local state, world = client({ { id = 50, hp = 100, kind = "Pet" } }, {}, 9)
  state.pet = { id = 50, combat = true, target = 9 }
  local w = world.read(settings.defaults())
  eq(#w.pets, 1, "no hs.spawns: focused pet")
  eq(w.pets[1].id, 50, "the focused pet")
  state.hs.spawns = function() return {} end
  state.now = 101000
  w = world.read(settings.defaults())
  eq(#w.pets, 1, "empty hs.spawns list: focused pet")
  eq(w.pets[1].id, 50, "the focused pet again")
  state.pet = nil
  state.now = 102000
  w = world.read(settings.defaults())
  eq(#w.pets, 0, "no focused pet: empty")
end)

case("world: spells, clickies and abilities mark whether they use the selected target", function()
  local state, world = client({}, {}, 0)
  state.gems = { Self = 1, Group = 2, Single = 3, Pet = 4, Free = 5, Unknown = 6 }
  state.spells = {
    Self = { TargetType = "Self", Range = 0, MyCastTime = 0, Mana = 0, Beneficial = true, ready = true },
    Group = { TargetType = "Group v2", Range = 0, MyCastTime = 0, Mana = 0, Beneficial = true, ready = true },
    Single = { TargetType = "Single", Range = 100, MyCastTime = 1500, Mana = 10, Beneficial = true, ready = true },
    Pet = { TargetType = "Pet", Range = 100, MyCastTime = 0, Mana = 0, Beneficial = true, ready = true },
    Free = { TargetType = "Free Target", Range = 100, MyCastTime = 0, Mana = 0, Beneficial = false, ready = true },
    Unknown = { Range = 0, MyCastTime = 0, Mana = 0, Beneficial = true, ready = true },
    Click = { TargetType = "Self", Range = 0, MyCastTime = 0, Mana = 0, Beneficial = true,
      Duration = value({ TotalSeconds = 0 }, true) },
  }
  state.spells[555] = state.spells.Click -- click_table looks the click spell up by id
  state.alt_abilities = {
    ["Blade Guardian"] = { spell = "Self" },
    ["Empty AA"] = {}, -- found, but its cast spell is missing
  }
  state.hs.item = function(slot, sub)
    if sub == nil and slot == 3 then
      return { name = "Self Click", id = 100, icon = 1, click_spell = 555, click_cast_time = 0, click_recast = 0,
        click_ready_in = 0, click_level = 1, req_level = 0, charges = 1, click_max_charges = 1 }
    end
    if sub == nil and slot == 4 then
      return { name = "Unknown Click", id = 101, icon = 1, click_spell = 999, click_cast_time = 0, click_recast = 0,
        click_ready_in = 0, click_level = 1, req_level = 0, charges = 1, click_max_charges = 1 }
    end
  end
  local w = world.read(settings.defaults())
  eq(w.spell("Self").needs_target, false, "Self needs no selected target")
  eq(w.spell("Group").needs_target, false, "Group v2 needs no selected target")
  eq(w.spell("Single").needs_target, true, "Single needs the selected target")
  eq(w.spell("Pet").needs_target, false, "Pet picks the pet")
  eq(w.spell("Free").needs_target, true, "Free Target keeps the safe switch")
  eq(w.spell("Unknown").needs_target, true, "missing TargetType keeps the safe switch")
  local aa = w.ability("aa", "Blade Guardian")
  eq(aa and aa.target_type, "Self", "AA's cast spell type")
  eq(aa and aa.needs_target, false, "Blade Guardian needs no selected target")
  eq(w.ability("aa", "Empty AA"), nil, "AA without a cast spell has no metadata")
  eq(w.ability("aa", "Missing"), nil, "unknown AA has no metadata")
  local clicks = world.clickies()
  eq(#clicks, 2, "the two carried click items")
  eq(clicks[1].needs_target, false, "Self click item needs no selected target")
  eq(clicks[2].needs_target, nil, "unknown click spell keeps the safe switch")
end)

case("world: spells, clickies and abilities mark whether they slow", function()
  local state, world = client({}, {}, 0)
  state.gems = { Slow = 1, Single = 2 }
  state.spells = {
    Single = { TargetType = "Single", Range = 100, MyCastTime = 1500, Mana = 10, Beneficial = true, ready = true,
      SlowPct = 0 },
    Slow = { TargetType = "Single", Range = 200, MyCastTime = 2500, Mana = 40, Beneficial = false, ready = true,
      SlowPct = 55 },
    Unknown = { Range = 0, MyCastTime = 0, Mana = 0, Beneficial = true, ready = true },
  }
  state.spells[556] = { TargetType = "Single", Range = 200, MyCastTime = 0, Mana = 0, Beneficial = false,
    SlowPct = 35, Duration = value({ TotalSeconds = 0 }, true) } -- a slow clicky, by its click spell id
  state.alt_abilities = { ["Slow AA"] = { spell = "Slow" }, ["Plain AA"] = { spell = "Single" } }
  state.hs.item = function(slot, sub)
    if sub == nil and slot == 5 then
      return { name = "Slow Click", id = 102, icon = 1, click_spell = 556, click_cast_time = 0, click_recast = 0,
        click_ready_in = 0, click_level = 1, req_level = 0, charges = 1, click_max_charges = 1 }
    end
  end
  local w = world.read(settings.defaults())
  local clicks = world.clickies()
  eq(#clicks, 1, "the carried click item")
  eq(clicks[1].slow, true, "slow clicky reads SlowPct from its click spell")
  eq(w.spell("Slow").slow, true, "slow spell marked")
  eq(w.spell("Single").slow, false, "non-slow spell marked false")
  eq(w.spell("Unknown").slow, false, "missing SlowPct (older client) reads as not slowing")
  eq(w.ability("aa", "Slow AA").slow, true, "slow AA's cast spell marked")
  eq(w.ability("aa", "Plain AA").slow, false, "non-slow AA's cast spell marked false")
  eq(w.slows({ kind = "spell", name = "Slow" }), true, "spell row slows")
  eq(w.slows({ kind = "spell", name = "Single" }), false, "damage spell row does not slow")
  eq(w.slows({ kind = "item", name = "Slow Click" }), true, "item row slows")
  eq(w.slows({ kind = "aa", name = "Slow AA" }), true, "AA row slows")
end)

case("world: mob_slow lookup is scoped by zone and name", function()
  local state, world = client({}, {}, 0)
  local calls = 0
  local w = world.read(settings.defaults(), {}, nil, function(id, zone, now, name)
    calls = calls + 1
    return id == 9 and zone == "testzone" and name == "a slow mob"
  end)
  eq(w.mob_slow(9, "a slow mob"), true, "lookup receives zone, time and name")
  check(not w.mob_slow(9, "another mob"), "wrong name false")
  check(not w.mob_slow(8, "a slow mob"), "wrong id false")
  eq(calls, 3, "lookup asked each time")
end)

case("world and engine: a ducked player gets /stand and no /attack on", function()
  local _, world = client({ { id = 9, hp = 100 } }, { { type = 1, spawn_id = 9 } }, 9,
    { standing = false, ducking = true, stand_state = 111 })
  local w = world.read(settings.defaults())
  w.me.combat = false
  local s = settings.defaults()
  local e = engine.new()
  local io = fake.io()
  engine.start(e, io)
  engine.tick(e, w, s, io)
  check(io.has("/stand"), "stands up")
  check(not io.has("/attack on"), "no /attack on while ducked")
end)
