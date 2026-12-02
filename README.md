HealHelper

A high-performance minimalist healing engine for Turtle WoW server and World of Warcraft 1.12.

## Features
- Automatically heals the lowest health target in party or raid with a single button press.
- Supports healing classes: Shaman, Priest, Paladin, Druid.
- Two healing modes: Smart (uses smallest spell that covers the deficit) and Efficient (best mana-to-healing ratio).
- Configurable thresholds: Healing below 95%, HoT/Shield below 75%.
- Line-of-sight and distance checks.
- Supports HoTs (Renew, Rejuvenation) and Shields (Power Word: Shield).
- Chat announcements for heals.
- Debug mode and spell dumping for troubleshooting.

## Dependencies
ClassicAPI (required). Place `ClassicAPI.dll` in the WoW client root. No SuperWoW, UnitXP_SP3 or Nampower needed.

## Installation
Place the HealHelper folder in your World of Warcraft/Interface/AddOns directory.

## Usage
- /hh - Cast a heal on the lowest health target.
- /hh status - Show current settings.
- /hh set smart|efficient - Set healing mode.
- /hh set <50-100> - Set healing threshold (%).
- /hh set hot <0-100> - Set HoT threshold (%).
- /hh msg - Toggle healing messages.
- /hh debug - Toggle debug mode.
- /hh dump - Display scanned spells.
- /hh scan - Rescan healing spells.
