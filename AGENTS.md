# Working on Pingüin

Read [PROJECT_STATE.md](PROJECT_STATE.md) and [ROADMAP.md](ROADMAP.md) before editing. Use PowerShell 7. Keep prior builds, worlds, and active sessions intact.

Use a bounded Graphify query if the local graph exists. `./scripts/graphify.ps1` updates the graph and adds Goose symbols. Verify critical behavior in the source, and keep generated indexes out of Git.

Keep gameplay, state, and protocol in Goose. Use C for small system adapters. Test against temporary loopback servers. Run the relevant Release checks, use ReleasePortable for distributable Windows builds, and report the limits of the verification.

Do not commit worlds, credentials, client assets, binaries, or generated registry data. Obtain authorization before changing security settings or publishing a new release.
