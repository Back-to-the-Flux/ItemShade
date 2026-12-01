# ItemShade

Part of the **Hoarder Deluxe** collection of Dragon's Dogma 2 mods (REFramework Lua).

ItemShade makes item grids and shop lists easier to read at a glance: gear the selected character
can't equip is shaded, quest and key items are tinted, and equipped gear gets a coloured background.

## Features

- **Gear you can't equip**: shaded red or faded, for whichever character is selected (the Arisen or a
  pawn). It follows the game's own can't-equip mark, so it updates as soon as you switch character.
  Optionally hides the game's small red-slash icon on shaded items.
- **Quest and key items**: tinted green, blue or purple, so they stand out from everything else.
- **Equipped gear**: the items marked "E" get a green, white or orange background.
- Works in storage (Withdraw / Deposit), the inventory, equipment change and shop lists.
- Every part can be turned on or off, with its own colour and strength, in the REFramework menu.

## Requirements

- [REFramework](https://github.com/praydog/REFramework)

## Install

**With a mod manager**

1. Download `ItemShade-vX.Y.Z.zip` from [Releases](../../releases/latest).
2. Add the zip (don't unpack it) to any Dragon's Dogma 2 mod manager that installs REFramework
   script mods. The zip has `modinfo.ini` and `reframework` at its root.
3. Enable **Hoarder Deluxe - ItemShade**.

To update, replace the old version with the new zip.

**By hand**

Unpack the zip and copy its `reframework` folder into the game folder (next to `DD2.exe`).

## Settings

Open the REFramework menu (Insert) and expand **Hoarder Deluxe: ItemShade** under Script Generated UI.

| Section | Options | Default |
|---|---|---|
| Gear you can't equip | Shade it, Style (Red / Faded), Strength, Hide the game's red-slash icon | Faded, 0.60 |
| Quest and key items | Mark them, Colour (Green / Blue / Purple), Strength | Green, 0.75 |
| Equipped gear | Mark it, Background (Green / White / Orange), Strength | Orange, 0.45 |

**Enabled** turns the whole mod off and puts every item back to normal; **Also in shop lists** covers
the shop's buy list as well. Settings are saved to `reframework\data\ItemShade.json`.

Formerly called EquipShade; its settings are carried over automatically.

Dragon's Dogma 2 is a game by Capcom. This mod is not affiliated with Capcom.
