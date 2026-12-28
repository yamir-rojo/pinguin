# Build on Windows

Install PowerShell 7.2+, Visual Studio Build Tools 2022, the Desktop development with C++ workload, and a Windows SDK. Run these commands from the repository root.

```powershell
./scripts/build.ps1 -Profile Release
./Setup-Pinguin.ps1
./scripts/test.ps1 -Profile Release
```

The build script locates Goose v2026.6 in `.tools`, LocalAppData, or PATH. If it downloads Goose, it verifies the official SHA-256. It builds offline against MSVC after bootstrap.

Java 25 is required for first-time registry setup only. Setup downloads and verifies the official 26.4.1 server, asks for EULA acceptance, starts a throwaway loopback instance, captures registry identifiers, and stops it. The generated `registry-779.txt` stays local. You can provide `-JavaPath` if Java is not on PATH. If you already run an authorized disposable 26.4.1 server with only the core pack, no compression, and offline mode on loopback, use `./scripts/import-registries.ps1 -Port <port>`.

| Profile | Purpose |
| --- | --- |
| Debug | Goose checks and debug information |
| Release | Optimized native build |
| Profile | Optimized with PDB symbols |
| ReleaseNative | Optimized for AVX2 |
| ReleasePortable | Optimized Windows x64 standalone build with static CRT |

Build profiles copy the local registry beside the executable when available. Re-run the build after setup, or start from the project root to use the registry there. The executable looks beside itself if the working directory has no registry.

```powershell
./scripts/package.ps1 -Preset daylight -Tag local
```

Extract the ZIP in its own directory, run setup once there, and start `pinguin.exe`. The package leaves out external servers, registries, worlds, and development tools. [Playing guide](PLAYING.md).
