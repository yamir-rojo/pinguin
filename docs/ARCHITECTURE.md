# Architecture

The main loop in `Pinguin.goose` owns connections, players, and committed world state. Goose drives simulation with a monotonic clock. `tcp.c` adapts Winsock and `console.c` exposes Windows console and memory APIs.

| Scope | Bound |
| --- | --- |
| Process | 136 connection slots, 128 playable sessions, up to 2 MiB queued per connection |
| World | One flat column or a 12-column terrain cache. Each client receives a 3 × 3 window. Up to 65,536 block edits and 256 dropped stacks |
| Session | Independent UUID, entity ID, pose, framing, visibility, and keepalive |
| Tick | 50 ms target with up to 6,000 recent timing samples |
| Storage | Bounded action queue and a single outstanding save snapshot |

1. Nonblocking sockets are polled with `select`. Incoming fragments and outgoing offsets survive partial I/O.
2. `terrain.goose` and `chunks.goose` produce sections, heightmaps, palettes, and light. The main loop reconciles entity visibility and movement.
3. The storage worker atomically replaces the save. The main loop publishes inventory and block changes after the write succeeds.
4. The server reads the generated `registry-779.txt` before listening. Configuration and console commands live in `admin.goose`.

Run `./scripts/graphify.ps1` to index Goose symbols, C bindings, and worker relationships. Confirm the graph against source before editing.
