# Auto Combat for Hailstone

A combat helper for the [Hailstone](https://github.com/projecthailstone) EverQuest client. It runs as a Lua
script with a small **Auto Combat** window (the mode, Start / Pause and what it is doing) and a settings window
behind its gear button. It fights for you in one of three modes:

| Mode | What you do | What Auto Combat does |
|---|---|---|
| **Manual: Full** | Run into the mobs. | Targets the mobs that are on you, keeps you in melee range, attacks, sends your pet and uses your spells and abilities. When one mob dies it moves to the next. |
| **Manual: Partial** | Stand where you want and pick the mob. | Uses your spells and abilities on the NPC you target, once it is fighting you or you attack it. It never moves you; it only turns you to face the mob. |
| **Hunter** | Press Start. | Everything Full does. When nothing is on you, it rests, finds a mob and walks to it over the navigation mesh, until you pause it. It can roam the zone (nearby mobs first, then anywhere it can walk to) or pull mobs back to a camp. |
| **Assist** | Group up, or pick who to assist. | Everything Full does, but it only fights what your assist is fighting, once that mob's health is low enough. Between fights it follows the assist. |

**Pet hunt** lets your pet do the fighting while Hunter roams (camp keeps its own pull). Turn on
**Let my pet do the fighting** on the Hunter page. Hunter walks toward the mob, targets it and sends the pet once it is
within 135, and stops at 75 once it can see the mob; without sight it walks on. It does not stick to the mob, and it
casts only once it has stopped. If a fight starts while you are still further off, it walks on to 75 first. With no
pet it stands and waits. If the mob does not come to a fight within the give-up time after it stopped, Hunter
leaves it for a while. Both distances can be changed: the pet is sent from at most 140 (the server takes the order
only when the pet is near the mob), and the stop is never further off than that. Losing the pet before combat cancels the pull.
Pet hunt uses the same server-specific pet orders as other modes.

## The windows

The compact window opens when the script starts. It has the mode (and Manual's Full or Partial), a Start / Pause
button, the Burn button, and what Auto Combat is doing, with the last thing it did under it. Drag it by an empty spot; drag its
bottom-right corner to scale it. The gear opens the settings window, a page list down the left: Spells, Abilities,
Items, Targeting (Mob Con and whitelist), Hunter, Assist, Rest, General and Log.

**Reposition** is on the General page, under **Stay in melee range**, and is off by default. It only acts when
**Stay in melee range (/stick)** is on; with the stick off it does nothing yet. When you fight but do not land a hit
for a few seconds, it moves you. What it tries first depends on why you cannot hit. With the mob out of sight (a
door or a wall in the way), it first walks round to it over the navigation mesh, then tries the other side of the
mob; a hit the server makes for you there (a riposte, a proc) does not count as reaching it. When that mob is
already on you and within its reach (half sunk into the ground, say), it first steps 20 units straight back.
If sight returns before the step starts, it skips the retreat. The walk stops on arrival or after eight seconds.
Auto Combat then waits four seconds for the mob to follow before sticking again. When swings do not land, it steps
closer, then walks round, then tries the other side. When the mob is too far or too high, it steps closer, then
tries the other side, then walks round; a mob further off than `/stick` can walk in a straight line gets the walk
first and then the step closer. If nothing helps, it gives up on that mob for a while and fights another one that is
on you. With no other mob, it tries again later, a few times at most.
It reads the swing and "too far away" packets, so it notices a mob behind a door or with a large hitbox. Manual
Partial never moves you, and Assist never flips to the other side or steps back. Changing combat modes or turning
off Reposition cancels pending moves and clears unreachable marks. Set how many seconds without a hit it waits, and
how close it steps in.

## Targeting: Mob Con and per-zone whitelist

The **Mob Con** section of the **Targeting** settings page filters Hunter's automatic targets by the nine NPC faction standings returned by
the server's `OP_Consider` reply: Scowling, Threateningly, Dubious, Apprehensive, Indifferent, Amiably, Kindly, Warmly, and Ally.
This is separate from the grey-through-red **level con colours** on Targeting. The presets are **Select All**
(the default, preserving existing behaviour), **Hostile Only**, **Hostile + Indifferent**, and **Clear All**.
Individual standings can also be ticked on or off. Settings are saved per character/server as usual.

When any standing is disabled, Hunter silently requests a faction standing **only for a viable target, before
moving to or pulling it**, without changing your target or adding a chat line. A bounded 128-entry cache stores
standings by NPC ID and name for up to 10 minutes, clearing on zone and character changes. Unanswered requests
are temporarily skipped rather than treating an unknown faction as allowed. The client must grant the script
`packets` permission to make these silent requests. The reply's faction values 6–9 are
Scowling, Threateningly, Dubious and Apprehensive, as the server sends them (earlier versions read them the
other way round).
Three additional Triune con-immunity notices (charm, mez and slow immunity) are suppressed only during a
six-second window following an Autocombat-issued request. A slow-immunity notice in that window also marks the
mob slow-immune when it belongs to that request (see "Slow spells and slow immunity" under The Spells and
Abilities pages). Their exact raw text is checked across incoming zone
packet types, since Triune can use different chat packets and target IDs. Other chat and manual `/consider`
outside this window are unaffected; identical immunity notices from a manual `/consider` issued during the window
cannot be distinguished reliably and may also be suppressed.

At the top of **Targeting**, the **Mob whitelist (current zone)** shows the current zone's saved NPC names.
Choose an NPC and click **Add Current Target**, or enter a name and click **Add Name**. Each entry has a
**Remove** button. Names match whole NPC names, case-insensitively; underscores and EQ's three-digit spawn
suffixes are ignored so entries work across respawns. Only the current zone's entries apply, and they are saved
with the character's other settings.

**Whitelist entries take priority over ordinary Hunter targets**, even when out of the normal search radius,
and override level, faction, named, service-NPC, ignore-name, nearby-player, camp leash, and maximum-path
filters. A whitelisted NPC never needs a faction query. Hunter still requires a live, valid NPC with a
navigation path and will not select pets or PCs. Mobs already fighting you remain defensive targets regardless
of the whitelist. In Manual and Assist modes,
and when a mob is already on your extended target list, these filters do not stop defensive combat.

## Force and Ignore on the extended target window

While Auto Combat runs, the Modern UI's extended target window gets two buttons on each mob:

- **Force** (the crosshair): fight this one first, in every mode, until it dies. Click again to let Auto Combat
  choose. A forced mob has a pulsing gold outline and FORCED after its name. Forcing one you ignored takes the
  ignore off.
- **Ignore** (the barred circle): leave this one alone while anything else is on the list. An ignored mob is faded,
  struck through and marked IGNORED. Every ignore ends by itself once no mob you did not ignore is on the list, so a
  fight never stalls on ignored mobs.

`/autocombat force` and `/autocombat ignore` do the same for your current target. The buttons need a Hailstone
client whose Modern UI has `lib/xtarget.lua`; an older one keeps its plain window, and the commands still work.

## Burn mode

The compact window's **Burn** button (or `/autocombat burn`) turns burn mode on: rows ticked **Only during burn**
(your big discs, AAs and nukes) may fire as well as the others, and the button pulses while it is on. It ends by
itself once your extended target list is clear after a fight; turned on before the pull, it waits for that fight.
Click Burn again (or `/autocombat burn off`) to end it sooner. Pausing Auto Combat leaves it as it is. The condition
"Me Burn mode on" (with "is not") keeps a row back while you burn, a cheap nuke to save mana for instance.

## The Spells and Abilities pages

Each page is an ordered list of rows. Every moment, the first row that is ready and whose conditions all hold
fires. A row has:

- **What:** a spell (memorized, or from your spell book), an ability from the Ability Book (a skill, a
  combat ability or an alternate ability), or on the Items page an item you carry with a click effect.
- **On whom:** the mob you are fighting, you, your pet, the group member with the lowest health, or your assist.
- **When:** in combat, out of combat, or any time.
- **Recast:** seconds to wait before it fires again. Tick **for each target** to count the wait separately for
  each mob (useful for a damage-over-time spell or a debuff).
- **Conditions:** for example "Me Health % < 50", "Target Health % > 20", "Me lacks Spirit of Wolf",
  "Target is named", "Mobs on me within 30 of the target >= 3". Every condition must hold. Each condition has
  its own switch: one that is off keeps its values but does not count (a row with all of them off fires as if it had
  none). The tile says how many are off.
  - **Or:** click **+ or** on a condition to add an alternative under it, indented: the condition holds when it or
    one of its alternatives holds (for example "Me has Bulwark", or "Me has Guardian", or "Me has Conviction",
    instead of three rows). The other conditions must still hold too. Each alternative has its own switch; turning
    off the condition above turns off its alternatives with it. Removing that condition moves its first alternative
    up, with that alternative's own switch. At most 8 alternatives per condition. An Auto Combat version before this
    one ignores the alternatives, so such a row fires less often there, and saving the settings there drops them.
  - For a cure row: "Me is poisoned", "Me is diseased" and "Me is cursed" (and the same for the target) hold
    while a buff with poison, disease or curse counters is on you or on it. They need a Hailstone client with
    `Spawn.Poisoned`, `.Diseased` and `.Cursed`; an older one never sees them. Someone else's are known only while
    they are your target and the server sends you your target's buffs, so the lowest group member and the assist
    have none.

**Skills that share a timer take turns.** Backstab, Bash, Slam, Kick, Round Kick, Flying Kick, Eagle Strike, Dragon
Punch (Tail Rake), and Frenzy all run on one timer: using any of them makes them all wait (Tiger Claw has a timer of
its own). Taking the first row that is ready would let the highest of them take every turn, so instead, rows for these
skills take turns, in the place of the highest of them. To use one of them more often than another, give the other a
recast.

**Counting mobs, for AE spells and abilities.** Six conditions count mobs within a distance you set, of you (for a
point-blank AE) or of the target (for a targeted AE); the distance is in three dimensions, as the server measures an
AE's reach, and the spell's AE range is in its Info window:

- *Mobs on me nearby* / *near it*: mobs on your extended target list, the target among them.
- *NPCs nearby (any)* / *near it*: any live NPC that is not a pet.
- *NPCs not on me nearby* / *near it*: the ones an AE would pull in; "<= 0" keeps it from making adds.

For example "Mobs on me within 30 of the target >= 3" and "NPCs not on me within 30 of the target <= 0" on Rain of
Fire. Import spell bar and + Add give an AE spell those two to start with, at its own AE range (a hatelist spell gets
"Mobs on me >= 3").

Each page shows the rotation as tiles, in the books' look: the spell's or ability's icon, its name, a line with on
whom, when and its conditions, and a switch to turn the row off without losing it. Drag a tile to move it up or down
the list, or right-click it (change, move, duplicate, remove). While Auto Combat runs, each tile says why it is not
firing at the moment (not ready, out of range, conditions, recast ...); a row whose spell is no longer in your spell
book is marked.

The selected row shows at the right as the book shows it: its icon, level, cost, cast and recast time or reuse, and
Info for the spell's own window; then on whom, when, the recast and the conditions. **+ Add** and **Change** open
your spell book or the Ability Book as icon tiles to pick from, with a search and filters (memorized, beneficial,
detrimental; AAs, combat abilities, skills). A spell added this way starts with the same guess as Import spell bar.

**Memorize these spells, in this order** on the Spells page does the other way round: while Auto Combat runs and
nothing is fighting you (no mob on you, no cast, no walk), it memorizes the Spells rows that are on into your spell
gems, in the rows' order: the first spell into gem 1, the next into gem 2, and so on, each spell once. It does one
gem at a time (it opens your spell book once, so you sit, and closes it when done; a book you opened stays open) and
leaves a gem that already holds the right spell alone; a spell that sits in another gem is taken out of that one
first. A spell that cannot go into a gem yet keeps its place (its gem is left as it is, and the page names it): one
that is not in your spell book, or one above your level (some servers, Project Triune among them, let you scribe a
spell before its level; it is memorized once you reach it). When there are more spells than gems, the page says
which get no gem: those never fire. Gems after the last spell are left as they are. **Memorize now** does it at
once, also while Auto Combat is paused. While running, death, the health stop and server restrictions
take priority over memorizing. When a gem is not filled within 30 seconds (an item on your cursor, say),
memorizing stops until the settings change or you click Memorize now again. It needs Hailstone 0.7.4-beta or newer
(`/memspell`).

**Import spell bar** on the Spells page adds a row for each memorized spell, in gem order, as a starting point to
change: harmful spells on the fight target in combat, buffs on you when you lack them, heals on you under 60% health,
pet buffs on your pet again once they run out. A harmful spell that lasts (a damage over time or a debuff) gets
"Target lacks <the spell>" (yours, not another player's) and a recast of its duration for each target: when the
server sends the target's buffs, it goes again as soon as yours is off the mob (resisted or run out), a few seconds
after the cast at the soonest, and at most three times per mob within the recast (a mob it never stays on); when
it does not, it waits the recast instead. This holds for any row like that whose condition names its own spell (an
item: its click spell).

**Slow spells and slow immunity.** A row whose action lowers the target's attack speed is a slow row: a spell, an item's click spell or an ability's cast spell with `Spell.SlowPct` above zero. Its tile shows a **Slow** badge and the selected row's card says **Slow spell**. When the server answers one of our slow casts with "Your target is immune to changes in its attack speed." (OP_SimpleMessage, eqstr 242), that mob is marked slow-immune for as long as it lives: its slow rows show **slow immune** and do not fire, while its other rows and every other mob go on. Only a message inside the cast's cast time plus five seconds counts for a pending slow cast; a message with no matching cast, or one that could belong to two different mobs, marks nothing. On Project Triune the consider notice "This being moves with supernatural grace that defies any attempt to hinder its speed!" marks the mob before the first slow when Auto Combat's own silent consider (the Mob Con filter) receives it; a manual `/consider` does not mark. Other servers do not tell slow immunity before a slow is tried. The mark is cleared when the mob dies or leaves, when its spawn number is reused for another name, and on a zone change (some quests turn slow immunity on and off). This needs a client with `Spell.SlowPct`; an older one treats every row as non-slow. Without the `packets` permission the message is not seen and slow rows keep firing.

**Import from Autoskill** on the Abilities page copies the Ability Book's autoskill list, with its conditions.
While Auto Combat runs, autoskill waits; the Ability Book's autoskill button shows "On (held)" during that time.

## The Items page

The Items page works as the Spells and Abilities pages do, for the items you carry that have a click effect: worn,
in your inventory or in a bag. **+ Add item** lists them as icon tiles, with a search (by the item's name or its
spell's) and the filters Worn, Inventory and Ready. A row takes an item's name, so it finds the item wherever it is
in your bags, and has the same on whom, when, recast, burn and conditions as any row. A new row starts from the
click spell, as Import spell bar's do: a buff on you when you lack it, a heal on you under 60% health, a harmful
click on the fight target in combat.

A row waits while its item is on its recast (the tile says how long), has no charges left, or is not carried; a
click with a cast time waits while you move. An item is not clicked again within 3 seconds of its last click, so one
the server refuses (an item that must be worn, a level you lack) is not clicked over and over. The card at the right
shows the item's click spell, where it is, its cast time, recast, when it is ready and its range; Info opens the
click spell's window.

The Items page needs a Hailstone client whose `hailstone.item` gives the click's recast (`click_ready_in`); with an
older one a row does not know its item's recast and only the 3-second gap holds it back.

## Copy settings from another character

**Copy from another character** on the General page takes parts of another character's active profile into the active profile you are
playing, for example to set up a second character for the same grind spot. Pick the character from the list (every
other character that has saved Auto Combat settings, on any server, with the server after the name; **Refresh**
reads it again), tick the parts and click **Copy from …** (the button carries the name):

- **Targeting**, **Hunter** (with its camp), **Assist**, **Rest** and **General**: ticked at first.
- **Spells, abilities and items**: not ticked at first. These rows belong to a class, so tick it only when copying
  from a character of the same class; it replaces all three lists.

The ticked parts replace this character's; everything else, the mode and the style among it, stays. The other
character's settings are only read, never changed. The copy is saved as any other change is, and the window, the
chat and the Log page say what was copied.

## Installing

1. On Hailstone's login screen, click **Add-ons**, paste `https://github.com/projecthailstone/hailstone-autocombat`
   and press Look, then Install. The card lists what it asks to do; it gets no more than that. Hailstone keeps it up
   to date. (By hand instead: copy the `autocombat` folder into the `scripts/lua` folder of your Hailstone folder, so that
   you have `scripts/lua/autocombat/init.lua`. Hailstone 0.7.4 and older use `scripts/autocombat/init.lua`.)
2. In the game, type `/lua run autocombat`. To start it at every login, add it to `hailstone.ini`:
   `scripts.autoload = autocombat`.
3. The compact window opens when the script starts. Hide or show it with `/autocombat`, or from the EQ menu:
   **Plugins > Auto Combat**. Its gear (or `/autocombat settings`) opens the settings.

You need a Hailstone client that has `/stick`, `Me.AbilityReady` and `hailstone.use_ability`. Hunter mode also
needs the zone's navigation mesh, which Hailstone builds by itself.

Settings are kept per server and character in `scripts/config/autocombat/`. The General page can copy parts of
another character's, on any server (see [Copy settings from another character](#copy-settings-from-another-character)).

### Profiles

Switching profiles stops any Auto Combat walk, assist follow or stick before applying the new settings.
Each character can keep several profiles (say Solo, Group, Raid), each with its own settings on every page: the
rows, Targeting, Hunter, Assist, Rest and General. Pick one at the top of the settings window's sidebar, or with the
profile button in the compact window's title row (shown once there are two), or `/autocombat profile <name>`.
Switching takes effect at once, also mid-fight. **+ New profile...** starts one from the default settings, or as a
copy of another profile with the parts you tick (Settings, Spells, Abilities, Items); the copy is separate. Rename
and Delete are in the same list; the last profile cannot be deleted. The settings you had before profiles become the
profile Default. (An older Auto Combat cannot read a file with profiles: it starts from its defaults, and its first
change overwrites the file, so every profile is lost. Do not go back to an older version.)

## Commands

| Command | |
|---|---|
| `/autocombat` | show or hide the compact window |
| `/autocombat settings` | show or hide the settings window |
| `/autocombat force`, `ignore` | force or ignore your target (again: undo it) |
| `/autocombat on`, `off`, `toggle` | start or pause |
| `/autocombat burn [on\|off]` | burn mode on or off (no word: switch it) |
| `/autocombat mode manual\|hunter\|assist` | change the mode |
| `/autocombat style full\|partial` | change Manual's style |
| `/autocombat camp` | set Hunter's camp where you stand |
| `/autocombat profile [name]` | switch to a profile (no name: which one is in use) |
| `/autocombat status` | what it is doing |

When Hunter finds nothing, the status line says why: no NPCs, every NPC left out by the Targeting page, or the
zone's navigation mesh still being built (it waits for it), no path to the nearest mobs, or the nearest mobs past the
longest walk. The Log page has the counts behind it (NPCs in the zone, left out, candidates, no path, too far).

Full and Hunter fight only the mobs on your extended target list (the ones fighting you) and the mob Hunter chose to
go after: never whatever you happen to have targeted with auto attack on. No mode picks someone's pet, a swarm pet
among them (an animated corpse, a necromancer's skeletons ...). Stock EQEmu sends a swarm pet with no owner, so it
is told by its surname, "<owner>'s Pet" (the server's rule `Pets:ClientPetsUseOwnerNameInLastName`, on by default),
or a name that starts with a player's in the zone, as "<owner>`s Animated Corpse".

A mob displaying 0% health can still be alive. Auto Combat keeps fighting it until it becomes a corpse or leaves
the zone's spawn list; Hunter then chooses another mob. Health conditions still use the displayed percentage.

Pausing stops what Auto Combat started: its walking or sticking, the auto attack it turned on, and the pet it sent
(`/pet back off`; on Project Triune `#petcmd backoff all`, which reaches every pet). Once the pet's mob is dead there
is nothing to call back, and nothing is sent. A pet that is not on hold attacks again when a mob hits you.

The server only takes a pet order when the pet is near the mob (150 by default on EQEmu, 200 on NMS, measured from the
pet). On a client that tells what the pet is attacking (`Pet.Target`), Auto Combat sends the order again until the pet
is on the mob: after 3 seconds (5 on Project Triune), then each wait twice as long, at most four orders per pet and
mob. A pet that never takes it is noted once in the log. A pet that was on the mob and leaves it (another mob pulled
it, or you sent it back) is sent again after 1.5 seconds, at most every 5 seconds and three times per mob, so during
a fight Auto Combat overrides your own `/pet back off`. No order goes at a mezzed mob (the server would refuse it).
An order sent while the pet was too far away goes again the moment the pet comes within reach (it caught up, or
Summon Companion brought it), on any client. A new pet (resummoned mid-fight) is sent at once. No order goes while you
feign death, since it would put you back on the mob's hate list. A pet that is too far away is noted once per mob in
the log.

On Project Triune the order reaches every pet at once. Auto Combat reads your own pets from the client's spawn list
(owned pets; owner-less swarm pets are not in the set) and sends one `#petcmd attack all` on a new fight target, also
when the pet in your pet window is already on it. A new target order waits at least 2 seconds after the previous group
order, so rapidly switching targets does not spam the server. Only that focused pet's target is readable, so it is
used as the sign that the order arrived; the other pets are assumed to have received the same order. Like the
single-pet path, only the current target's record is kept: switching focus between pets keeps the counters and notes,
while switching targets, changing zone, ending the fight, pausing or stopping starts fresh. Pets farther than 140 from
the mob at an order are remembered and get one more order when they come within reach; a pet that disappears only
leaves that list. A pet that stays far away does not block the normal repeat orders while the focused pet is within
reach. All orders for a target, including drift orders and far-to-near resends, count under the same limit of four
orders per target; drift is also limited to three rounds. A retry that keeps failing, and a pet that keeps leaving,
are each noted once, about the pet in the pet window. New pets can show up in the list up to one second later because
the pet list is cached; a newly summoned pet mid-fight gets no separate order.

**Stand still while casting** (General page, on by default): while a spell or a clicky with a cast time goes,
Auto Combat holds its `/stick` and its walk where they are (`/stick pause`), so moving does not interrupt the cast,
and lets them go on once the cast is over (a cast that does not start is let go after a moment). Your own casts
are held for too. It is left out for a bard, who sings on the move, and needs a Hailstone client with `/stick pause`
(0.7.4-beta or newer); an older one simply moves as before.

**Bards:** a song repeats after its cast (a melody, a twist), and the client calls all of it casting. Auto Combat
waits only for the song's own cast (its bar); after that Hunter, assist, abilities and instant clickies go on while
the song repeats. A `/cast` would stop the song and the twist, and a clicky with a cast time ends the song too, so
those rows wait meanwhile (they show "singing"). Tick **Let spell rows stop my song** (General page) to let them
stop the song: a Spells row then stops it and casts on its next try; the song that repeats is never cast again. A
camp pull with a spell stops the song first, then pulls. A singing bard does not sit to rest.

Your own movement keys stop any walk or `/stick` it started. When a `/stick` ends this way, or the client ends it
because the mob cannot be reached any closer, Auto Combat keeps turning you to face the mob (needs a client with the
`Stick` TLO). Auto Combat pauses by itself when you die, when your
health falls below the mark you set on the Rest page, or when the server does not allow the mode.

## For server owners

Auto Combat is an ordinary player script, so your `hailstone.cfg` decides whether it runs at all
(`[scripts] player = on` and the capabilities in `player_caps`). It needs `read`, `commands` (for its `/autocombat`
command and `/pet`), `target`, `actions`, `move` and `ui`, and `packets` for the Mob Con faction filter (without
it, Hunter skips every mob whose standing it would have to ask for while any standing is unticked) and for the
slow-immunity message. On Project Triune the slow-immunity consider notice also needs `packets`. `chat` is only
needed on Project Triune, for its pet orders (`/say #petcmd attack all` and `/say #petcmd backoff all`); on every
other server the pet is sent with `/pet attack` and the add-on never speaks, so `chat` can stay off there.

You can also turn single modes off:

```ini
[autocombat]
manual = on
hunter = off     ; no unattended hunting
assist = on
```

A mode that is off is greyed out in the compact window, and Auto Combat pauses if someone switches to it.

## Releasing

```sh
tools/release.sh 1.0.0             # runs the tests, packs and signs into release/v1.0.0/
tools/release.sh 1.0.0 --publish   # the same, then a GitHub release of this repository
```

The script's header lists what it needs: a client checkout with `hailstone_sign` built and the add-on key. Keep
signing with the same key: a player's client pins the first key it sees and refuses an update signed with another.
The add-on manager reads releases from public repositories only, so the Add-ons link works once this repository is
public.

## Licence

MIT (see `LICENSE`).

## Development

The pure parts (settings, conditions, row choice, targeting, the mode logic and the copy from another character's
settings), and the world snapshot with mock client APIs, are tested with plain Lua 5.5 (5.4 works too):

```sh
lua5.5 tests/run.lua
```

`autocombat/init.lua` and live client integration are not covered by these tests. Try them in the client.
