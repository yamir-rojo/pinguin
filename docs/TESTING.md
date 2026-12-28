# Local tests

Run setup once so test binaries can find `registry-779.txt`, then use an isolated test profile.

```powershell
./scripts/test.ps1 -Profile Debug
./scripts/test.ps1 -Profile Release -Gameplay
node scripts/test-graphify.mjs
```

| Suite | Coverage |
| --- | --- |
| Test-Pinguin | Status, ping, malformed frames, login, spawn, chunks, light, edits, exploration, keepalive |
| Test-Admin | Config validation, Unicode MOTD, console, shutdown, TPS, MSPT |
| Test-Multiplayer | Mixed 778/779 login, visibility, movement, edits, independent sessions, restart, handle reuse, save rollback |
| Gameplay | Terrain, survival, crafting, gravity, furnaces, fauna, lighting, fluids, progression, armor, storage, crops, hoppers, burning |
| Test-Migration | Optional historical migration fixtures. Requires the V3–V6 executables in their original build folders |
| test-graphify | Goose symbol, call, cross-language, worker, and incremental-index checks |

Use throwaway worlds and random loopback ports. Keep changes to fixtures, logs, or timing assumptions visible in the test result. Keep load tests separate from regression runs.
