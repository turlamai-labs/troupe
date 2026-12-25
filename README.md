# Troupe

A self-hosted team of long-lived AI agents that keep working while you are away. Agents run on schedules and background tasks, hand work to each other, and come to you only when a decision is needed. Your data stays on your own machine or server.

- **Agents, not chat windows.** Each agent has a role, skills and connectors.

- **Schedules.** Schedules and background tasks keep running without a browser; the result lands in the conversation.
- **Apps.** Ask an agent for a small web tool, open it inside Troupe and ask for changes; every change is a version you can go back to.
- **Bring your own engine.** Drive Claude Code, Codex, Antigravity CLI, ZCode and Doubao CLI, or reuse a CLI that is already signed in on your machine.
- **One Core, many entry points.** The desktop app, the browser, `troupe-cli` and MCP all call the same Racket Core.

**Status:** the desktop app works end to end with one or more engines. What is in place:

- **Engines.** Doubao (ACP) and ZCode (headless) drive conversations; the engine page shows which are installed and logged in. Claude Code, Codex and Antigravity are detected when installed.
- **Members.** Each member has a name, a one-line description, instructions, an engine and a model. Instructions are placed before the first message of every conversation the member starts. Members are created, changed and archived one at a time; an archived member leaves every list but keeps its conversations.
- **Conversations.** Streaming replies, tool calls shown as they happen, rename and delete, a desktop notification when an agent asks a question.
- **Connectors.** MCP servers (stdio command or HTTP URL) are passed to engines that accept them.
- **Applications.** Files a conversation produces are listed on the app page and previewed in place.
- **Schedules.** A repeating prompt runs for a member at the set time while the app is open.
- **Command line.** `troupe-cli status`, `members.list`, `members.get`, `members.create`, `members.update`, `members.archive`, `chat` (one blocking turn), `chat.send` + `conversation.read` (a turn started in the background and read when it ends).
- **Delegation.** Troupe runs its own MCP server (`app/mcp.rkt`) and offers it to every engine session next to the owner's connectors: a member can read the roster, hand a turn to another member and read the reply. A member that was itself called by a member does not get the delegating tool, so a chain cannot loop. The same server is what any MCP client adds to talk to members from outside.
- **Lark (Feishu) channel.** With the App ID and App Secret of a custom app, Troupe keeps one outbound long connection (no public address, no callback server) and answers in the chat: the owner writes to the bot privately, or names it in a group, and the member chosen on the Channels page replies in the thread. The first person to write privately is bound as the owner and can be unbound there. Images, files and audio are not read yet; a question from an engine is sent as numbered options and answered by reply number.

Known limits: Doubao CLI 2.40 accepts the server at session start and lists its tools, but its MCP helper does not complete a tool call on this machine ("Connector tool execution failed"), so delegation through Doubao waits for a Doubao fix; the same server answers correctly when driven by hand or from the CLI.

Not yet: phone apps, invitations and multi-user access. Those pages say so instead of showing empty controls.

## Install

No release has been published yet. When the first release ships, install it from the [releases page](https://github.com/turlamai-labs/troupe/releases):

- download the package for your platform and the matching `.sha256` file;
- verify it before installing (`sha256sum -c Troupe-<version>-<platform>.zip.sha256` on Linux, `shasum -a 256 -c ...` on macOS, `Get-FileHash` on Windows);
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
