# Dependencies

| Dependency | Use |
| --- | --- |
| [Goose v2026.6](https://github.com/aardappel/goose/releases/tag/v2026.6) | Pinned compiler and native runtime. Bootstrap verifies the release archive before extraction. |
| [MSVC and Windows SDK](https://learn.microsoft.com/en-us/cpp/build/building-on-the-command-line) | Compile generated C and the Windows adapters. Winsock is provided by Windows. |
| [PowerShell 7.2+](https://github.com/PowerShell/PowerShell) | Build, setup, packaging, and TCP integration tests. |
| Java 25 and the official 26.4.1 server | One-time registry setup only. Downloaded server files stay in a temporary directory. |
| Node.js and Graphify | Optional source graph indexing and adapter tests. |

A release download does not need the compiler, MSVC, or the Windows SDK. Once registry setup finishes, Pingüin runs without Java. Compression libraries are candidates for future work and are not linked today.
