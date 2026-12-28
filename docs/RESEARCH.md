# Engineering references

## Goose and Windows

- [Goose v2026.6 command line](https://github.com/aardappel/goose/blob/v2026.6/docs/command_line.md) describes the compiler flags for the pinned version. Verify bounds-check elimination and generated C before attributing performance to language differences.
- [Goose OS API](https://github.com/aardappel/goose/blob/v2026.6/stdlib/os.goose) provides file I/O and monotonic timing. Range reads in this version open files on each call. Profile them before using them for large world files.
- [Winsock](https://learn.microsoft.com/en-us/windows/win32/winsock/windows-sockets-start-page-2) supplies nonblocking sockets. Maintain deadlines and output bounds when considering other I/O models.
- [Windows Performance Toolkit](https://learn.microsoft.com/en-us/windows-hardware/test/wpt/) can profile CPU, memory, and I/O. Measure release builds with client generation in a separate process.

## Comparable implementations

- [Pumpkin](https://github.com/Pumpkin-MC/Pumpkin) provides a native Rust comparison. Its [benchmarks](https://docs.pumpkinmc.org/about/benchmarks) use different hardware and workloads from our Windows tests.
- [Paper](https://papermc.io/) and [Folia](https://docs.papermc.io/folia/) are references for server administration, extensibility, and regional ownership. Profile the current single-owner simulation before introducing regions.
- [Protocol documentation](https://protocol.derklaro.dev/) and [ViaVersion](https://github.com/ViaVersion/ViaVersion) help verify wire changes. Keep real-client results separate from automated integration tests.
- [zlib](https://zlib.net/) and [libdeflate](https://github.com/ebiggers/libdeflate) are options for bounded protocol compression. Neither is bundled.

Reproduce the benchmark workload before comparing figures. Use seed, view distance, unique chunks, player activity, enabled systems, and exact executable versions when reporting results.
