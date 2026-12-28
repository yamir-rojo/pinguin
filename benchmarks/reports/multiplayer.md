# Historical multiplayer test

An earlier Pingüin build passed a local test with 128 simultaneous integration clients. That workload exercised mixed session handling and simulated movement. It is an observed test level and does not establish production capacity, real-client compatibility, or the maximum supported player count.

The suite also covered shared edits, visibility, independent sessions, reconnection, persistence, command processing, and atomic save failure recovery. [Saved regression output](tests.txt) and [test coverage](../../docs/TESTING.md) are available.

For current one-player numbers, see the [V9 local comparison](../../docs/BENCHMARKS.md#v9-local-comparison).
