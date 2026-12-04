<div align="center">

# <img src="https://wow.zamimg.com/images/wow/icons/large/inv_misc_gear_01.jpg" width="28"> Driev's Essentials

### A module-based quality-of-life addon for **World of Warcraft: Classic Era**

_Everything I consider essential for playing and raiding - familiar features, rebuilt with the customization & features I always felt was missing._

<br>

[![Join the Discord](https://img.shields.io/badge/Join_the_Discord-5865F2?style=for-the-badge&logo=discord&logoColor=white)](https://discord.gg/WsTQUCrqsG)
[![Support me on PayPal](https://img.shields.io/badge/Support_me-00457C?style=for-the-badge&logo=paypal&logoColor=white)](https://www.paypal.com/donate/?hosted_button_id=Q7PB3ADE5RX6J)

![Classic Era](https://img.shields.io/badge/Classic_Era-1.15.x-A330C9?style=flat-square)
![Standalone](https://img.shields.io/badge/Dependencies-none-2ea043?style=flat-square)
![Raid FPS Boost](https://img.shields.io/badge/Raid_FPS_BOOST-particle_control-fb2c36?style=flat-square)

</div>

---

## What's in the box

Driev's Essentials is **one core addon plus optional modules**. Modules included in this **Core** addon are the following.

| Module                            | What it does                                                                              |
| :-------------------------------- | :---------------------------------------------------------------------------------------- |
| **`DrievsEssentials`**            | Core - settings UI, profiles, Move Mode, TTK, raid frames, tooltips, aura duration engine |
| **`DrievsEssentials_Particles`**  | Per-encounter spell particle density control - real FPS back in 40-man raids              |
| **`DrievsEssentials_Trinkets`**   | Trinket display, orderable bag menu, soft queue and per-boss auto-queue                   |
| **`DrievsEssentials_ItemRack`**   | Full gear-set manager with slot menus and movable item buttons                            |
| **`DrievsEssentials_SwingTimer`** | Mainhand / offhand swing bars with Heroic Strike & Cleave queue colouring, plus a hunter Auto Shot bar |
| **`DrievsEssentials_GCD`**        | Scrolling spell history - instant, judder-free, Masque-skinnable                          |
| **`DrievsEssentials_Frames`**     | Player & target frame restyle - fat health bar, movable name, text formats, Dark Mode     |

Every module lists `DrievsEssentials` as a dependency, so the core folder is the only one that isn't optional.

---

## Particles - the FPS feature nothing else does

Spell particles are one of the biggest framerate killers in a 40-man raid. **Particles turns them off the moment you enter a raid, and back on for the exact bosses where you need to see the mechanics** - frames on trash, clarity on bosses, zero manual toggling.

It's not just FPS: with the particle spam gone you can actually **see the boss and your own position**, so you can position yourself properly more easily, especially helpful on trash pulls.

- **Per-raid, per-boss checkboxes** - you pick which encounters get particles back.
- **Linger timers** - keep them on for a few seconds after a kill (Viscidus slime, Ouro residue).
- **Class filter** and adjustable encounter density.

---

## Core Features

### One Settings Window

A clean, dark, sidebar-driven config panel - every module registers its own tab, complete with a live status dot showing what's enabled at a glance. Panels build lazily on first click, so opening the window never hitches.

Open it with **`/driev`**, **`/dv`**, **`/dre`**, or the minimap button.

### Profiles

- Create, clone, switch and delete **unlimited profiles**, each holding a complete copy of every setting _and_ every saved frame position.
- Profiles are assigned **per character** - your raiding warrior and your alt keep entirely separate setups.
- **Export** any profile to a shareable string, **import** one from a friend.

### Time-To-Kill

A clean, configurable TTK estimate for your current target, with a boss-only mode for raid nights. Broadcasts updates through **WeakAuras** if installed, or its own lightweight callback for other addons to hook.

### Mana Ticks & 5 Second Rule

Two separate caster bars under **Extras → Ticks**:

- **5 Second Rule** drains over the five seconds after you spend mana, while your spirit regen is switched off.
- **Mana Tick** fills over the two seconds between server ticks, so you can see the next one coming.

Each bar has its own size, texture, colours, background, border, spark, countdown text and combat opacity. You can also move each one separately in Move Mode. Drag one onto the other and it snaps exactly on top, which is handy if you want both laid over your mana bar.

### Raid Cleanup

Optionally hide friendly player / pet / guardian / totem nameplate text while inside a raid instance, and silence chat bubbles - for a clean screen during progression. Leading the raid? Tick **Don't Apply as Raid Leader** or **Don't Apply as Assistant** and the whole block stays off while you hold that rank.

### Edit Mode Layout

Blizzard's preset Edit Mode layout can't be edited, and a custom one can't be marked as the default - so every new character starts on the preset until you switch by hand. Pick your layout once and it's **selected for you on login**, account-wide. Switch layouts yourself afterwards and it stays switched; the pick only applies once a session.

**Per-class overrides** - give any class a layout of its own and it wins over the general pick on those characters, so your healer and your rogue can start on different frame setups without touching Blizzard's window.

### Tooltip Skin

A tooltip rework that **recolours** Blizzard's tooltip rather than replacing it, so it reverts perfectly when toggled off:

- Class-coloured names and difficulty-coloured level lines
- Class / reaction-coloured borders, or a fixed custom colour
- Health values drawn on the bar, with an outlined health bar
- Optional realm stripping and cursor-follow anchoring
- A movable anchor so the tooltip lives wherever you want it

### Aura Duration Engine

A built-in replacement for LibClassicDurations. Classic Era only reports durations for **your own** auras - this engine reconstructs the rest from combat log data, covering player spells, NPC abilities and **diminishing returns brackets**, and exposes them to the rest of the suite.

---

## Trinkets

- Displays both worn trinkets with live cooldown swipes, keybind text and click feedback - styled to match the classic Blizzard action button, and fully **[Masque](https://www.curseforge.com/wow/addons/masque)**-compatible.
- **Hover to open a bag menu** of your remaining trinkets for instant manual swapping.
- `Alt+Click` hides a trinket from the list; `Alt+Hover` the display brings hidden ones back.
- Dock the bag menu to any side or corner of the display, or place it freely.
- **Auto Queue** - set a priority order per trinket slot and let the addon swap in the next available trinket automatically. Fully combat-safe, and smart enough never to swap a trinket away before it's been used _and_ its buff has expired.

### Soft Queue - line up your next trinket mid-fight

Nothing else does this. Hold a modifier and click any trinket in the bag menu to **soft-queue** it: instead of swapping now, it waits for the trinket you're wearing to be **used and its buff to expire**, then swaps itself in the moment that's safe. A gold badge on the display shows what's waiting.

You can pop your on-use, keep the full buff duration, and have the next trinket land the instant it stops mattering - no timers to watch, no macro spam, no risk of cutting your own proc short. Click the same trinket again to un-queue it.

### Menu Order - your bag menu, your order

The bag menu doesn't have to follow bag order. Turn on **Menu Order** and arrange every trinket you own into an explicit list, so the ones you actually swap to sit closest to the display and never move when your bags shuffle. Hidden trinkets always sort to the end.

### Specific Auto Queue _(beta)_

Per-encounter trinket presets. For any boss, pick a **Main** trinket per slot and a **Soft** follow-up, then choose exactly **when** it fires:

- **In Combat** - once you're in the encounter _and_ in combat, with an optional safeguard delay so a brief pull doesn't trigger a swap.
- **Encounter Start** - the moment the encounter begins, for when you want the set on before your first global.
- **Boss at 75 / 50 / 35 / 20%** - health-threshold swaps for execute-phase trinkets.
- **Encounter End** - swap back automatically after the kill or wipe.

Set it once per boss and your trinkets handle themselves for the whole raid.

---

## Item Rack

A faithful, modernised gear-set manager built on this addon's profile and settings conventions.

- Build and save **equipment sets**, swap them in one click.
- **Character-sheet slot menus** - click any equipment slot to see and equip every alternative in your bags.
- **Movable item buttons**, groupable into clusters with their own scale, spacing, alpha and docking.
- **Per-set slot conditionals** - override individual slots per set, including weapon temp-enchant awareness (tooltips name the actual enchant, e.g. _Sharpen Blade V_).
- **Auto re-equip** - put your own gear back on once a worn item has been used and gone on cooldown. Named handling for _Goblin Rocket Boots_ (waits out the speed burst) and the _Goblin Rocket Helmet_, plus an opt-in box for any other slot.
- Bindable keys per button, and **Masque** support.
- Sets are stored **per character** (gear is character-specific) and move between characters via export/import.

---

## Swing Timer

- Separate **mainhand and offhand** bars that fill from your last swing to your next.
- A smooth spark that actually tracks the fill - redrawn every frame, no stepping or wobble. Pick a soft additive glow or a solid flat block, in any color and width.
- **Queue colouring** - the bar recolours the moment Heroic Strike or Cleave is queued, so you always know what your next swing is doing. Choose whether it repaints both bars, the mainhand only, or the offhand only.
- Handles swing-resetting casts and ranged shoots correctly, with an editable reset-spell list.
- **Class filter** - pick which classes it shows on, e.g. warriors only.
- Fully skinnable: bar texture, colours (including an optional separate offhand colour), size, spark colour and width, and independently justified label text.
- **Ranged (Auto Shot) bar for hunters** - laid out like WeaponSwingTimer's hunter bar so Multi-Shot can be timed by eye: the bar shrinks in towards the centre while the shot is on cooldown (move and cast freely), then grows back out in red while Auto Shot winds up (stand still). A translucent **Multi-Shot clip zone** over the middle marks where Multi-Shot would delay the next Auto Shot - fire it before the bar reaches the zone. Haste-aware, held while you move or cast, resets on Aimed Shot / Feign Death / Trueshot Aura, and shows the half-second retry when Auto Shot can't fire. Its own position, colours, texture, opacity and timer font.

---

## GCD Tracker

A scrolling history of everything you cast, read back at a glance.

- **Instantly responsive.** Press a button and the icon is there. Cast quicker than the track scrolls and the whole thing shoves along to make room, with the new icon sliding straight in.
- **It does not bounce.** Every icon is measured against one clock that belongs to the track itself, so spooling that clock forward moves everything on it by the same amount and cannot change a single gap. Other trackers scale each icon's speed by how many are queued behind it - the gaps stretch and squash, and the icons judder sideways.
- **Seconds per icon** sets the resting speed. At 1.5 - the Classic global cooldown - a rotation cast on every global drops each icon exactly one slot behind the last. **Push time** sets how quickly the track shoves along when you beat that.
- Full **Masque** support: the icons register as their own group, and the built-in border and zoom stand aside while a skin is on them.
- Travels left, right, up or down, with your own icon size, track length, spacing, border, zoom and fading.
- **Cancelled casts** keep their icon and get a red cross, so a clipped cast is still visible in the history.
- Hover to pause and see the tooltip; **Ctrl+Alt click** an icon to blocklist that spell. Turn all the mouse options off and the icons stop taking clicks entirely.
- **Nothing is filtered out of the box** - every spell you cast gets an icon. An editable blocklist is there if something (a ranged auto-attack, say) turns out to crowd the track.

---

## Frames

Blizzard's own player and target frames, restyled in place - so targeting, menus, auras, the cast bar and target of target all keep working exactly as before, and moving them is still done in Blizzard's Edit Mode.

- **Fat health bar** - the name box merges into the health bar, so the bar is twice as tall and the name sits inside it. Or hide the power bar and let health fill the whole frame.
- **Put the name anywhere** in the bar - any of nine positions, nudged further with the font offsets, in white, class, reaction or Blizzard gold, optionally truncated to a set number of characters.
- **Health and power text your way** - left, center and right slots on each bar, each showing current, current / max, percent, current (percent), missing or max. Full, short (8.4k) or grouped (8,419) numbers, Dead / Ghost / Offline in place of the numbers, and Current / Max while your character panel is open.
- **Real health on every target** - mobs show their real numbers, and players outside your group (and their pets), which Classic Era only gives as a percentage, have their health **worked out from the combat log** - the same idea as MiniHealthNumbers, built in.
- **Any bar texture** from LibSharedMedia, separately for health and power, with class, reaction, Blizzard green or custom health colours.
- **Classic elite dragons** on your own portrait - gold elite, silver rare or silver winged rare elite.
- **Absorb shields** on the raid frames and the player / target health bars - Power Word: Shield, Ice Barrier, Mana Shield, the wards, Sacrifice and protection potions, shrinking hit by hit from the combat log. A shield bigger than the missing health carries on over the health with a glow where it starts, and an **Absorb** text format shows the number. Classic Era never reports a shield's size, so it's worked out from the spell (with your own +healing) and then **learned exactly** from each caster's first broken shield.
- **Dark Mode** greys and darkens the frame art, the minimap ring and every minimap button (other addons' too), cast bar borders and the action bar - with one brightness slider, and elite dragons painted back in gold over the darkened frame.

---

## Slash Commands

Every module registers its commands into one place - run **`/driev help`** for the complete, live list.

| Command                   | Description                                                    |
| :------------------------ | :------------------------------------------------------------- |
| `/driev` · `/dv` · `/dre` | Open the settings window                                       |
| `/driev help`             | List every registered command                                  |
| `/driev debug on\|off`    | Start / stop logging API events to SavedVariables              |
| `/driev debug print`      | Dump the saved log to chat                                     |
| `/degcd test`             | Send a run of icons across the GCD track                       |
| `/degcd clear`            | Empty the GCD track                                            |
| `/dedur status`           | Duration engine: rule count, tracked units, registered readers |
| `/dedur unit`             | Every aura the duration engine sees on your target             |
| `/dedur dr`               | Diminishing returns brackets on your target                    |

---

## Installation

1. Download the latest release.
2. Extract the folders you want into `World of Warcraft\_classic_era_\Interface\AddOns\`.
3. Keep **`DrievsEssentials`** - every other folder depends on it.
4. Launch the game and type **`/driev`**.

**Optional integrations:** [Masque](https://www.curseforge.com/wow/addons/masque) · [WeakAuras](https://www.curseforge.com/wow/addons/weakauras-2) · ElvUI - all detected automatically, none required. The suite runs completely standalone.

---

<div align="center">

### Questions, bug reports or feature requests?

[![Join the Discord](https://img.shields.io/badge/Come_say_hi_on_Discord-5865F2?style=for-the-badge&logo=discord&logoColor=white)](https://discord.gg/WsTQUCrqsG)

If Driev's Essentials made your raid nights better, any support is hugely appreciated.

[![Support me on PayPal](https://img.shields.io/badge/Support_development-00457C?style=for-the-badge&logo=paypal&logoColor=white)](https://www.paypal.com/donate/?hosted_button_id=Q7PB3ADE5RX6J)

<sub>Made for Classic Era by <b>Driev</b></sub>

</div>
