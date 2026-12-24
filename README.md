# Troupe

A self-hosted team of long-lived AI agents that keep working while you are away. Agents run on schedules and background tasks, hand work to each other, and come to you only when a decision is needed. Your data stays on your own machine or server.

- **Agents, not chat windows.** Each agent has a role, capabilities you switch on or off, skills and connectors.
- **Needs you.** Everything an agent is waiting for you to answer or confirm is in one place.
- **Schedules.** Schedules and background tasks keep running without a browser; the result lands in the conversation.
- **Files.** See which files an agent is changing so agents do not overwrite each other.
- **Apps.** Ask an agent for a small web tool, open it inside Troupe and ask for changes; every change is a version you can go back to.
- **Bring your own engine.** Drive Claude Code, Codex or Gemini CLI, or use the built-in engine with your own API key.
- **One Core, many entry points.** The desktop app, the browser, `troupe-cli` and MCP all call the same Racket Core.

**Status:** project skeleton. The design contract and interactive prototype cover the core screens; the Core, the CLI adapter and the signed release pipeline are in place. The self-hosted service, conversations and schedules land in the next slices.

## Install

No release has been published yet. When the first release ships, install it from the [releases page](https://github.com/turlamai/troupe/releases):

- download the package for your platform and the matching `.sha256` file;
- verify it before installing (`sha256sum -c Troupe-<version>-<platform>.zip.sha256` on Linux, `shasum -a 256 -c ...` on macOS, `Get-FileHash` on Windows);
- the app checks for updates itself against an Ed25519-signed manifest.

### Build from source

Requires Racket (full distribution) with the `glaze` and `crypto` packages:

```sh
raco pkg install --auto git+https://github.com/turlamai/glaze.git crypto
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
