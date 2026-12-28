# Benchmarks

[Raw V9 results](../benchmarks/v9-local-comparison.csv) · [Historical multiplayer results](../benchmarks/reports/multiplayer.md)

## V9 local comparison

Windows 11 x64 (build 26200), Ryzen 5 7600, 32 GiB. One run per server, seed 123456789, a fresh survival world on loopback, protocol 779, and no network compression. The same headless integration client joined each server and stood still near spawn.

| Server | Idle resident RAM | Resident RAM with 1 player | CPU with 1 player | Unique columns sent |
| --- | ---: | ---: | ---: | ---: |
| Pingüin V9 | 5.73 MiB | 10.37 MiB | 0.16% | 9 |
| Pumpkin 0.3.1 | 33.72 MiB | 110.70 MiB | 4.53% | 49 |
| Vanilla 26.4.1 | 666.39 MiB | 826.20 MiB | 14.82% | 49 |

- Pingüin used the Daylight V9 Windows x64 ReleasePortable build and volcanic terrain.
- [Pumpkin 0.3.1](https://github.com/Pumpkin-MC/Pumpkin/releases/tag/0.3.1%2B26.4.1-26.70) used the public Windows x64 build. Bedrock, plugins, Nether, and End were disabled. View and simulation distances were set to 2.
- [Vanilla](https://www.minecraft.net/en-us/download/server) used Temurin 25.0.5 with `-Xms64M -Xmx1024M`. View and simulation distances were set to 2. It also initialized Nether and End.

Idle RAM was sampled eight seconds after the first successful status response. After joining and receiving chunks, the client settled for another eight seconds. CPU was measured over the next ten seconds using the process CPU-time delta. 100% denotes one fully occupied logical core. RAM is the Windows working set. The player count was verified at the end.

The generators, loaded chunks, and simulation differ. The results apply to this spawn scenario. They do not establish equivalent-workload performance or predict long sessions and exploration. The downloadable release generates registries at runtime instead of embedding them. The numbers above refer to the historical V9 benchmark binary.

## Related measurements

A five-run Windows baseline reported 46.13 ms median startup to status, 4.99 MiB total resident RAM, and 0.61 MiB private resident RAM in a historical Release build. A 0.00% idle CPU reading meant no increment was recorded in that sampling window. See [baseline data](../benchmarks/baselines/reproduction.csv).

Use `./scripts/benchmark.ps1` for idle measurements. Use `./scripts/load-benchmark.ps1` for the separate TCP load client. Record the exact executable and scenario. Keep measured CPU, private committed memory, and private resident memory separate.
