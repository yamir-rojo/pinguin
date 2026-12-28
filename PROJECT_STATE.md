# Project state

Pingüin 0.1.0-dev is an experimental Windows x64 Minecraft Java server implemented in Goose with small C adapters for Windows APIs. The release preset uses the volcanic generator, survival, and loopback port 25573. See [compatibility](docs/PROTOCOL_26_4.md) and [known limitations](docs/KNOWN_ISSUES.md).

V9 supports local multiplayer, persistent edits and profiles, chunks, mining, crafting, shared storage, automation, basic creatures, farming, liquids, and local lighting. Registry data is generated on the user's PC and read at startup. Public downloads contain only the native binary, license notices, configuration, and setup helpers.

## Verification and continuation

```powershell
./Setup-Pinguin.ps1
./scripts/test.ps1 -Profile Release
./scripts/test.ps1 -Profile Release -Gameplay
./scripts/package.ps1 -Preset daylight -Tag local
node scripts/test-graphify.mjs
```

The historical V9 comparison measured one local player on Pingüin, Pumpkin, and Vanilla. [Results and methodology](docs/BENCHMARKS.md). Real client validation, sustained exploration, and performance with equivalent workloads remain open.

A useful first contribution is an additional ore tier with deterministic generation, drop rules, a recipe, and a restart test. Leave existing world generators stable or version any terrain changes.
