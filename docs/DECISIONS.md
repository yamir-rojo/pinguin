# Design decisions

- **Loopback only.** Player identity is not verified online.
- **Single world owner.** A nonblocking main loop handles packet ordering, simulation, and committed state.
- **Atomic saves.** The writer replaces a complete snapshot. Profile write latency and memory before moving to region files or a different indexing strategy.
- **External benchmarks.** Use a separate TCP client and track resident RAM, private resident RAM, and private committed memory independently.
- **Bounded workers and queues.** Goose v2026.6 worker IDs start at zero. Use −1 for no worker. `qlimit` bounds typed queues. Delay region concurrency until profiling establishes a bottleneck.
- **Local graph integration.** Graphify and Node.js are optional developer tools. The compiler and server run independently.
- **Local registry bootstrap.** Release packages contain the native executable and the setup script. Setup obtains registry identifiers from a disposable official server. The generated file is never embedded or checked in.
