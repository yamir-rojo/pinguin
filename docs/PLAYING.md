# Play Pingüin V9

1. Extract the Windows ZIP. Install PowerShell 7.2+ and Java 25 for one-time setup.
2. Run `pwsh -File Setup-Pinguin.ps1` from the extracted folder. Review the EULA prompt. Use `-JavaPath` if needed.
3. Run `pinguin.exe`. From the same PC, connect using Minecraft Java 26.4 or 26.4.1 at `127.0.0.1:25573`.
4. Type `stop` in the server console for a clean shutdown. Later launches use the registry from setup and do not run Java.

## What you can do

- Chop wood, make planks and tools, and build a home. Mine coal with a wooden pickaxe and iron with a stone pickaxe. Cook food and smelt raw iron in a furnace.
- Explore caves and underground lava pools. Take torches and a bucket. Lava keeps you burning briefly after contact. Water puts out the fire.
- Use a hoe to till dirt or grass. Grow wheat, carrots, potatoes, and beetroot with nearby water and light. Bone meal speeds up growth.
- Store items in barrels. A hopper pulls from above and sends items down or toward the side it was placed against. An empty space above a hopper lets it collect a dropped stack that fits.
- Share the world with other local clients. Edits and inventories are saved.

## Configuration and commands

Edit `config/server.conf` while the server is stopped. Keys include `port`, `motd`, `generator` (`flat`, `procedural`, `volcanic`), `gamemode`, `seed`, `sea_level`, `generate_caves`, `generate_vegetation`, and `daylight_cycle`.

Try `help`, `status`, `list`, `seed`, `tps`, `mspt`, `memory`, `save`, and `stop` in the local console. Survival adds `give <name> <item> <count>`, `clear <name>`, and `craft <name>`. Procedural survival supports spawn, XP, and game rules.

Each working directory, port, generator, and game mode selects a world file. Keep the configuration with its save. V9's bundled preset uses `pinguin-25573-terrain2-survival.world`. To migrate a procedural survival save, use a copy in a separate folder with its original generator settings and port. PNGW versions 1–4 migrate to a separate version 5 file. See [known limitations](KNOWN_ISSUES.md).
