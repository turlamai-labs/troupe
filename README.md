# Troupe

A self-hosted team of long-lived AI agents that keep working while you are away. Members run on schedules and background tasks, hand work to each other, and come to you only when a decision is needed. Your data stays on your own machine or server.

- **Members, not chat windows.** Each member has a role, capabilities you switch on or off, skills and connectors.
- **Watch.** Everything that waits for you is in one place; schedules and background tasks keep running without a browser.
- **Ledger.** See which files a member is changing so members do not overwrite each other.
- **Bring your own engine.** Drive Claude Code, Codex or Gemini CLI, or use the built-in engine with your own API key.
- **One Core, many entry points.** The desktop app, the browser, `troupe-cli` and MCP all call the same Racket Core.

**Status:** first pre-release (v0.1.0). The design contract and interactive prototype cover the core screens; the Core, the CLI adapter and the signed release pipeline are in place, and the desktop shell installs on macOS (Apple silicon), Windows and Linux. The self-hosted service, conversations and schedules land in the next slices.

## Install

Install the pre-release from the [releases page](https://github.com/turlamai-labs/troupe/releases):

- download the package for your platform: `.dmg` on macOS (Apple silicon), `.msi` on Windows, `.AppImage` / `.deb` / `.rpm` / `.flatpak` on Linux x64, plus a `.zip` / `.tar.gz` archive per platform;
- verify it before installing against the release's `SHA256SUMS` (`sha256sum -c --ignore-missing SHA256SUMS` on Linux, `shasum -a 256 -c --ignore-missing SHA256SUMS` on macOS, `Get-FileHash` on Windows); the Windows installer is not Authenticode-signed, so SmartScreen warns on first run;
- the app checks for updates itself against an Ed25519-signed manifest.

### Build from source

Requires Racket (full distribution) with the `glaze` and `crypto` packages:

```sh
raco pkg install --auto git+https://github.com/turlamai-labs/glaze.git crypto
racket main.rkt          # desktop shell over the current UI
racket app/cli.rkt status
```

Run the gates:

```sh
raco test troupe/core/ shared/engine/
raco glaze schema check --json
racket verify.rkt
```

## Design preview

Open `design/prototype/index.html` in a browser; `design/DESIGN.md` lists the review parameters (theme, language, screens, states, phone width).

## License

AGPL-3.0. Third-party licenses are listed in `THIRD-PARTY.md` when applicable.
