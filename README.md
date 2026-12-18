# Tank Combat CPC

A top-down tank game in Z80 assembly for a standard Amstrad CPC 6128. You drive one tank against two enemy tanks at a time, through eight arenas. It is the CPC version of a tank game I made for the browser.

## Play

- **In the browser:** [play Tank Combat CPC](https://yannisideris.github.io/tank-combat-cpc/). The page carries its own small CPC emulator, so there is nothing to install. Click the screen to start. It works with the keyboard or a gamepad, and has a green-screen view.
- **On itch.io:** [yannis-sideris.itch.io/tank-combat-cpc](https://yannis-sideris.itch.io/tank-combat-cpc), the same page and disc.
- **On a real 6128 or in an emulator:** download [TANK.DSK](https://yannisideris.github.io/tank-combat-cpc/TANK.DSK), put it in drive A and type `RUN"TANK"`. It needs the standard ROMs (BASIC 1.1 and AMSDOS) and 128K.

![Level 4: you and an ally against a scout and a heavy](docs/img/battle.png)

| A repair on the floor | Green monitor |
|---|---|
| ![Level 4 with a repair power-up](docs/img/repair.png) | ![Level 4 on a green monitor](docs/img/green.png) |

## Build

You need Python 3 and the RASM assembler (3.3.6), which is not in this repository: download `rasm_w64.exe` (or the build for your system) from [RASM's releases](https://github.com/EdouardBERGE/rasm/releases) and put it in `tools/rasm/`. Pillow is optional: it is only used to write a preview sheet of the sprites.

```
build.bat
```

or `python tools/build.py`. This writes `build/tank.dsk` and `build/Tank.html`, and copies them to `docs/` (`TANK.DSK` and `index.html`) for the web page. The page holds the game, a small CPC emulator and the disc image, so it plays in any browser, with the keyboard or a gamepad. It also has a green-screen view.

`python tools/build.py --raster` writes `build/tank_raster.dsk` instead. In that build the border turns red while each frame is being computed, so the height of the red band shows the frame time on a real machine.

## Run in an emulator

I tested it in [CPCEC](http://cngsoft.no-ip.org/cpcec.htm) (put it in `tools/cpcec/`). It emulates a 6128 with CRTC type 1 by default.

```
tools\cpcec\CPCEC.EXE -m2 -g1 build\tank.dsk
```

Type `RUN"TANK` and press Return. For CRTC type 0 use `-g0` instead of `-g1`.

## Run on a real CPC 6128

The disc image is a standard AMSDOS DATA disc (40 tracks, 9 sectors, no copy protection), holding four files: `TANK.BAS`, a short loader that puts `TANK6.BIN` and `TANK7.BIN` (sprites) into extra RAM banks 6 and 7, then loads `TANK0.BIN` (the game) and starts it. It needs the standard ROMs and 128K of RAM. Nothing else is required.

- **Gotek with FlashFloppy:** copy `tank.dsk` to the USB stick, select it, and type `RUN"TANK`.
- **HxC:** use the image as it is, or convert it to `.hfe` with the HxC Floppy Emulator software. Then type `RUN"TANK`.
- **A real 3" disc:** write the image with a PC floppy tool that handles CPC formats (for example Greaseweazle with a 3" drive). Another way is to boot the CPC with a Gotek as drive B and copy the four files to a formatted DATA disc in drive A with any CPC file copier.

## Controls

| | Keyboard | Joystick |
|---|---|---|
| Forward / reverse | Up / Down cursors, or Q / A | up / down |
| Turn | Left / Right cursors, or O / P | left / right |
| Fire | tap Space | tap fire 1 |
| Slide (turbo) | hold Space, or Shift | hold fire 1, or fire 2 |
| Pause | Esc | |

As in the HTML game, a short press of Space fires as you let go, and a longer hold (more than 8 frames) is a slide, with no shot. Hold it while driving and the tank loses grip and slides, building up speed. Let go and it keeps that speed for a moment before normal grip returns. Your own shots can hit you once they have bounced off a wall.

Your tank turns through 32 directions. Just after a turn, if the barrel stops within about 7 degrees short of an enemy that has a clear line to you, it carries on onto that enemy over a few frames. It only ever moves on in the direction you were turning, never back, and nothing pulls while you hold a turn key or once a moment has passed.

Each life takes three hits. The left panel shows your lives (tank icons), hit points (white bars), the level, and the jammer and homing while they last. The right panel shows one grey mark for each enemy you must destroy to clear the level; each kill turns one red.

## Levels

There are eight arenas: Courtyard, Pillars, Trenches, Bunker, Zigzag, Crossfire, Labyrinth and Fortress. After the eighth the game goes back to the first and carries on counting levels.

- Level 1 needs 6 kills, and each level after it needs one more, up to 12.
- Up to level 7 the enemies get a little quicker each level: they aim in 30 frames at level 1 and 12 at level 7, and reload in 75 frames at level 1 and 39 at level 7.
- Clearing a level gives back one life, up to three.
- After the last life, GAME OVER shows for three seconds and the game starts again from level 1.
- Once the enemies on the field are enough to finish the level, no more come in, and the level ends when you have destroyed them all.

## Enemies

- **Tank:** the standard enemy.
- **Scout** (from level 2): narrow and light. It drives half as fast again, turns twice as fast, and reloads more slowly.
- **Heavy** (from level 3): wide, with a white armour plate. It drives at three-quarter speed and takes two hits, three from level 6. It blinks when a hit gets through.

From level 3 about half the enemies that come in are scouts or heavies.

## Power-ups

From level 2 about one destroyed enemy in six leaves a power-up. It lies on the floor for ten seconds, blinking in the last one, and you use it by driving over it. Only one lies on the floor at a time.

- **Repair** (red cross): full armour, or a life back if the armour is already full.
- **Jammer** (red pause sign): enemy shots fly at half speed for twelve seconds.
- **Homing** (target): your shots curve towards the nearest enemy until their first ricochet. It lasts until you lose a life.
- **Ally** (white tank on red): a white tank comes in at the free corner nearest you. It keeps near you and fires at any enemy it can see within about 150 pixels. As in the HTML game it takes three hits from enemy shots, and it goes on with you to the next level with the armour it has left. There is only ever one: while it is about, no other ally drops. Enemies do not wait for it to move, and its shots never hurt you.

The odds for each power-up are 3 in 8 repair, 2 in 8 jammer, 2 in 8 homing and 1 in 8 ally. A homing that would come while you already have it becomes a jammer, and an ally while one is out becomes a repair.

## How it is made

- **Screen:** Mode 1 (320×200, 4 colours: grey, black, white, red). The 16×16 arena uses 12×12-pixel tiles, so it is 192×192 pixels in the middle of the screen. I chose Mode 1 over Mode 0 because the tanks turn through 16 directions on a 12-pixel sprite. Mode 0 pixels are twice as wide, so at that size the turning would be unreadable. Four colours are enough to tell the player (white) from the enemies (red).
- **Double buffer:** two screens at `&8000` and `&C000`. The CRTC shows one while the game draws into the other, and they swap at VSYNC.
- **Dirty rectangles:** the screen is never cleared. Each sprite records the rectangle it covered, and two frames later it is erased from a clean copy of the arena.
- **The extra 64K:** bank 4 holds that clean copy of the arena. Bank 5 holds the enemy tanks and heavies pre-rotated (16 directions) and pre-shifted (4 pixel positions), with masks, plus the explosions and shots: 13.6 KB. Bank 6 holds the player's tank in 32 directions, 4 shifts each: 12 KB. Bank 7 holds the scout, the ally and the power-up icons: 13.5 KB. With that, all 128K is in use. Each bank is switched in at `&4000` through `&7Fxx` when it is needed.
- **Firmware:** switched off. The game owns IM 1 at `&0038` and disables both ROMs. It reads the keyboard and joystick and drives the AY itself, all from the one interrupt per frame that comes during VSYNC (PPI port B, bit 0), so the PPI is never used from two places. The only CRTC registers written are R12 and R13 (screen address), which every CRTC type handles the same way. There are no split rasters and no other CRTC tricks.
- **Movement**, taken from the HTML game. It uses 8.8 fixed point with a sine table.
  - Inertia: speed loses 1/8 per frame.
  - Turning eases in.
  - The tank pulls away gently from a standstill.
  - Let go of the throttle at speed and it rolls on a little.
  - Sliding loses only 1/32 per frame. After a slide the tank coasts at 1/16 for up to 40 frames.
  - Hit a wall hard and the tank bounces back at 5/8 of its speed with a thud. A gentle touch just stops it, and it slides along the wall.
- **Shots:** one per tank. A shot bounces off walls twice and is gone at the third wall. Enemy shots fly at 3/4 of the player's speed.
- **Enemies:** the first enemy does not treat the second as an obstacle, so the two can never wedge each other in place; the second gives way. A breadth-first search from the player's cell over the 16×16 grid, 24 cells per frame, gives the enemies a distance map to follow. Every 8 frames each enemy casts a ray in 6-pixel steps to see whether a shot would reach the player. If it would, the enemy stops, takes about half a second to aim, and fires a few degrees off. That way distance and movement matter.
- **Arenas:** each one is stored as 64 bytes, 32 of wall bits and 32 of floor-speckle bits. Between levels the screen goes dark for a moment while the new arena is drawn and copied to bank 4.
- **Sound:** AY effects for shots, ricochets, wall thuds, the slide, hits, power-ups and explosions.
- **Busy frames:** when you are hit, lose a life or gain one, the panel is redrawn over the next quiet frames, and path-finding waits in any frame that has an explosion, a hit or panel work. That way no frame goes over 50 fps.
- **The ally's share of the frame:** each tank looks on its own frame of every eight (the enemies on frames 1 and 5, the ally on 3), so two rays are never cast in one frame. While the ally is out it thinks on even frames only (moving on every frame), and path-finding takes 12 cells a frame instead of 24 and rests on the look frames. Without the ally, the enemies run exactly as before.

## Frame time

The game runs at 50 frames per second, one frame per VSYNC. The budget is 19,968 µs (312 lines × 64 µs).

These figures come from the headless emulator in `tools/emu/` (a copy of the one from the Kastro CPC project). It rounds every instruction up to whole microseconds, as the CPC's Gate Array does:

| Test | Average | Slowest frames | Over budget |
|---|---|---|---|
| 8,000 frames, the enemies hunting a still player | 12.0 ms | 14.3 / 14.3 / 14.3 ms | 0 |
| the play-test bot, 3 minutes from levels 1, 3 and 5, with scouts, heavies and power-ups | about 9 ms | 18.5 ms | 0 |
| the play-test bot with an ally kept on the field (`ALLY=1`), 4 × 3 minutes | about 10 ms | 18.5 ms | 0 |

The frame that draws a new arena is left out: the screen is dark then, on purpose.

Checked live in CPCEC (6128, CRTC 1 and CRTC 0) with `tank_raster.dsk`, before the enemy types and power-ups were added: the disc boots with the real ROMs, and the red band ends well before the frame does on both CRTC types.

## Play-testing

`node tools/emu/play.js [frames] [skill]` plays the game with a simple bot. The bot steers through the real keyboard matrix, fires when it has a clear line, and dodges shots it sees coming. It prints kills, hits taken, average life and anything that looks stuck. Over 5 minutes at skills 0.5 to 1.0:

- one kill every 5 to 7 seconds, with about 60% of its shots hitting
- an average life of about 13 seconds
- it reaches level 3 or 4 before its lives run out

A person who uses the walls for cover should do better than the bot.

## Compared with the HTML game, this version leaves out

- the turret that turns separately from the hull (here the whole tank aims)
- the analogue gamepad curve and the brake when you reverse while rolling forward
- the four enemy roles (here three tank types)
- the bosses, turrets, rockets, the shield, breakable crates and colour themes (and the ally here is a power-up, not a mystery box)
- particles, dust, screen shake and the score text
- music (there are sound effects only)
- menus: the game starts as soon as it has loaded

## Files

| Path | What it is |
|---|---|
| `src/tank.asm` | the whole game |
| `tools/levels.py` | the eight arenas |
| `tools/gen.py` | draws the sprites, tiles and letters, and writes the lookup tables and arena data (`build/gen/`) |
| `tools/player.html` | the browser page that `build.py` turns into `build/Tank.html` |
| `tools/build.py`, `build.bat` | one-command build |
| `tools/emu/run.js` | headless CPC emulator for tests: `node tools/emu/run.js <dir> "f300 hup+space*50 sshot"` |
| `tools/emu/play.js` | the play-test bot (`START=n` starts it at level n, `ALLY=1` keeps an ally out, `PROF=` and `COST=` profile routines) |
| `docs/` | the web page (GitHub Pages): `index.html`, `TANK.DSK` and the screenshots |
| `tools/rasm/`, `tools/cpcec/` | where the assembler and emulator go (third-party, not in this repository) |
