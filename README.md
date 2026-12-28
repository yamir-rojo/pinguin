<p align="center"><img src="assets/pinguin.png" width="128" height="128" alt="Pixel-art penguin profile on a blue background"></p>

<h1 align="center">Pingüin</h1>

<p align="center"><strong>A Minecraft Java server written in Goose.</strong><br>
Native Windows x64 survival multiplayer. Around 10 MiB of resident RAM in our one-player spawn test.</p>

<p align="center"><a href="https://github.com/yamir-rojo/pinguin/releases/tag/v0.1.0-dev">Download for Windows</a> · <a href="docs/BUILD.md">Build from source</a> · <a href="ROADMAP.md">Contribute</a> · <a href="LICENSE">Apache 2.0</a></p>

Explore caves, mine iron, build a home, grow crops, and automate furnaces with hoppers. The server saves the world and inventories across restarts.

### How much does it use?

| Server | Idle RAM | RAM with 1 player | CPU with 1 player |
| --- | ---: | ---: | ---: |
| **Pingüin V9 · Goose** | **5.7 MiB** | **10.4 MiB** | **0.16%** |
| Pumpkin 0.3.1 · Rust | 33.7 MiB | 110.7 MiB | 4.53% |
| Vanilla 26.4.1 · Java | 666.4 MiB | 826.2 MiB | 14.82% |

One local run per server on the same PC. CPU is a percentage of one logical core. Pingüin sent 9 chunk columns to the player at spawn. Pumpkin and Vanilla sent 49 and offer more gameplay features. [Method and raw data](docs/BENCHMARKS.md#v9-local-comparison).

### Try it

Download the Windows ZIP, extract it, and run `pwsh -File Setup-Pinguin.ps1` once with Java 25 installed. Setup generates the protocol registry locally. Then open `pinguin.exe` and connect to `127.0.0.1:25573` with Minecraft Java 26.4 or 26.4.1. Pingüin itself runs without Java.

**Experimental and localhost only.** Both protocol versions passed automated TCP tests. Official authentication, dimensions, and much of Vanilla gameplay are still missing.

### Please help continue this project

I can't afford to keep funding development right now. If you'd like to keep Pingüin going, testing, bug reports, and pull requests are welcome. Start with the [roadmap](ROADMAP.md), [architecture](docs/ARCHITECTURE.md), or [tests](docs/TESTING.md).

<sub>Independent project. Unaffiliated with Mojang or Microsoft.</sub>
