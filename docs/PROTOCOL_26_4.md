# Java Edition 26.4 and 26.4.1 protocol

| Version | Protocol | Known pack | Verification |
| --- | ---: | --- | --- |
| 26.4 | 778 | `minecraft:core`, version `26.4` | Automated multiplayer, movement, chunks, inventory, and persistence |
| 26.4.1 | 779 | `minecraft:core`, version `26.4.1` | Automated status, login, configuration, play, and gameplay. An earlier prototype was tested in Horizon |

Current builds still require visual testing in real clients. Use [the protocol reference](https://protocol.derklaro.dev/) and checked-in integration tests to confirm packet layouts before extending support.

## Session flow

A connection progresses through Handshake, Status or Login, Configuration, and Play. Login uses local client identity and no encryption or compression. The server requests the known core pack and sends identifiers from the locally generated registry. Missing or unsupported packs require a separate negotiation path before external deployment.

Play sends the initial teleport, dimension and player data, and a batch of nine chunk columns. Teleport confirmation precedes movement. Keepalive is independent per player. Status can be queried during play.

## Frequently used packets

| Play clientbound | ID | Notes |
| --- | ---: | --- |
| Add entity | 1 | VarInt entity ID, UUID, type, position, velocity, rotations, and data |
| Block update | 9 | Packed position and VarInt state |
| Chunk batch end | 12 | VarInt batch count |
| Absolute entity motion | 36 | Entity ID, trajectory discriminator, position, angles, and ground flag |
| Chunk data and light | 47 | Coordinates, heightmaps, sections, block entities, and light arrays |
| Light update | 50 | Coordinates and light masks and arrays |
| Relative entity motion | 55 / 56 | Ground property, signed i16 deltas at 1/4096 block precision, and optional angles |
| Entity rotation | 58 | Ground flag and compact body angles |
| Player info remove / update | 71 / 72 | UUIDs or a player-info bitmask. Add profile before spawning a player entity |
| Player position | 74 | Teleport ID, position, velocity, orientation, and relative flags |
| Remove entities / rotate head | 79 / 86 | VarInt entity IDs and compact head angle for rotation |
| Entity data / equipment / experience / health | 102 / 105 / 106 / 107 | Entity flags and item data, equipment, XP, and survival state |

| Play serverbound | ID | Notes |
| --- | ---: | --- |
| Accept teleport | 0 | Teleport ID, X/Y/Z f64, yaw and pitch |
| Chunk batch feedback | 11 | Client capacity as f32 |
| Keepalive | 28 | Eight-byte echo |
| Player movement family | 30–33 | Position, rotation, and/or ground flags depending on variant |
| Player action | 41 | Action, packed position, face, and sequence |
| Player loaded | 44 | Empty body |
| Use item on / use item | 66 / 67 | Hand, hit data or look angles, and sequence |

`tests/WireClient.cs` and the gameplay tests show the exact packet flows exercised by the server. Test both protocol versions after changes. See [known limitations](KNOWN_ISSUES.md).
