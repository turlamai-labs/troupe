# Troupe

**Your own AI agents, on your own machine, working while you are away.**

Troupe turns the coding CLIs you already pay for into a team of long-lived
agents. You talk to them in a desktop app or from Lark (Feishu); they keep
working on schedules, hand work to each other and come to you only when a
decision is needed. Troupe runs each CLI itself, so it costs nothing beyond
the subscription or API key you already have. Everything it stores stays on
your machine.

## Why

A coding CLI is a capable agent, but it lives in one terminal window: it
stops when you close the window, forgets you between sessions, and cannot
reach you when it needs a decision. Troupe keeps the agent and takes away
the terminal:

- **It keeps running.** A conversation goes on after you look away, and a
  schedule starts a turn for an agent at the set time while the app is open.
- **It remembers.** Every agent has its own instructions, placed before the
  first message of each conversation it starts, and every conversation is
  kept on disk.
- **It can act.** An agent can ask another agent and get the reply in the
  same turn, use the MCP servers you connect, and leave files for you.
- **It reaches you.** A question from an agent becomes a desktop notification;
  from Lark you write to the bot and the reply lands in the thread.

## What it looks like

- Every weekday morning a schedule starts a turn for your ops agent. It
  reads what changed overnight, writes the note into `notes/`, and the
  result is in the conversation when you sit down.
- You ask one agent for a code review. It hands the tests to a second agent
  through Troupe's own MCP server, and both replies land in your conversation.
- From your phone you write to the bot in Lark. The agent chosen on the
  Channels page answers in the thread, and a question comes back as numbered
  options you answer by reply number.
- On the Apps page you write one sentence about what you want and pick an
  agent. It builds the first version in a build conversation of its own;
  every change you ask for is a new version, and an older version can be
  restored. A page an agent already wrote in a conversation can be registered
  as an app too.

## The ideas

     
 --- --- 
  **Agent**   A durable assistant: a name, a one-line description, instructions, an engine and a model. It owns its conversations and schedules. An archived agent leaves every list but keeps its conversations; an agent without conversations can be deleted for good.  
  **Engine**   The CLI that does the thinking: Claude Code, Doubao CLI, ZCode, Codex or Antigravity CLI, with the sign-in the CLI already has on your machine. The Engines page shows which are installed and logged in. An agent does not know which engine runs it.  
  **Conversation**   A session with one agent and a working directory. Replies stream in, tool calls are shown as they happen, and the history is kept on disk.  
  **Delegation**   An agent hands a turn to another agent through Troupe's own MCP server and reads the reply. An agent that was itself called by an agent does not get this tool, so a chain cannot loop.  
  **Connector**   An MCP server (stdio command or HTTP URL) that is passed to every engine session that accepts one.  
  **Application**   A set of files an agent built, with an entry page. Two ways in: register a directory the agent already wrote in a conversation, or give a one-line brief and the owning agent builds it. Any change to the files is a new version; an older version can be restored. The page opens in its own sandbox and cannot reach your Troupe sign-in or your conversations.  
  **Schedule**   A repeating prompt that starts one turn for an agent at the set time.  
  **Channel**   An outside app that talks to the agents: Lark (Feishu) over one outbound long connection, or any MCP client.  
  **`troupe-cli`**   The command line over the same operation table the app uses: `troupe-cli agents.list`, `troupe-cli chat`, `troupe-cli chat.send`.  

## How it fits together

```mermaid
flowchart TB
    you["You<br/>desktop app (Glaze) · troupe-cli"]
    lark["Lark / Feishu<br/>long connection"]
    outside["Any MCP client<br/>Claude Code · Codex · …"]

    subgraph core["Troupe Core — Racket"]
        ops["Operation table (keel)<br/>agents · chat · apps · status"]
        sched["Schedules"]
        larkc["Lark channel"]
        conn["Connectors<br/>MCP servers"]
    end

    subgraph session["Engine session — one process per conversation"]
        cli["doubao acp serve · zcode -p<br/>claude · codex · agy"]
        troupe["Troupe MCP server<br/>app/mcp.rkt"]
    end

    work[("Working directories<br/>history · files · settings")]

    you --> ops
    lark --> larkc --> ops
    sched --> ops
    outside --> troupe
    ops -- "ACP or headless, stdio" --> cli
    cli -- "tools: delegation" --> troupe
    troupe --> ops
    cli -- "tools" --> conn
    cli --- work
    ops --- work
```

**What happens when you send a message:**

1. The Core finds the conversation's agent and builds the first message:
   the agent's instructions, then your text.
2. It starts the engine's CLI in the conversation's working directory, or
   reuses the process it kept open, and passes it the connectors.
3. The engine's output streams back as text and tool calls, and is written
   to the history as it arrives.
4. When the engine runs a tool of Troupe's own MCP server, the call goes back
   to the operation table: it can read the roster or start a turn for
   another agent and wait for the reply.
5. Some turns start without you: a schedule that is due, a Lark message, or
   a command from `troupe-cli`.

![Architecture](docs/architecture.svg)

The details are in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) (Chinese).

## Status

What works today, end to end with Claude Code, Codex, Doubao CLI and ZCode:

- **Engines.** Claude Code (ACP through the ACP project's `claude-agent-acp`
  adapter, running the `claude` installed on the machine with its own settings,
  so any model behind a local gateway works), Doubao (ACP) and ZCode (headless)
  drive conversations, and Codex too (through the ACP project's `codex-acp`
  adapter, with the model and provider from Codex's own config); Antigravity is
  detected when installed and will be driven through the same adapter. The
  fresh-install assistant runs on Claude Code.
- **Agents.** Created, changed and archived one at a time in the app or from
  the command line; one without conversations can be deleted, memory and
  skills included. A fresh installation starts with the assistant alone. Each keeps its own memory and skills between
  conversations (markdown directories beside the roster; Claude Code's
  native memory is pointed at it, other engines are told the paths).
- **Conversations.** Streaming replies, tool calls as they happen, rename
  and delete, a desktop notification when an agent asks a question. A
  message sent while a turn runs waits behind it (or cuts in by stopping
  the turn). Under any message of yours: rewind to before it, or fork a
  second conversation from that point; the engine's new session is told
  the record that remains.
- **Conversations import.** A desktop app signed in to a server copies its
  local conversations over in batches; the server keeps conversations it
  already has, matches agents by name, and drops an agent with no name match.
  The local history is read-only during the import.
- **Delegation.** Verified between two Doubao sessions: one agent calls the
  other through `troupe_chat` and gets its reply.
- **Connectors.** MCP servers are passed to engines that accept them.
- **Applications.** Built from a brief (the owning agent builds it in a
  conversation of its own) or registered from a directory written in a
  conversation; a change to the files makes a new version; versions can be
  restored and the app archived; the page opens in a sandbox. Other files a
  conversation wrote are still listed and previewed.
- **Schedules.** A repeating prompt runs for an agent at the set time while
  the app is open. A schedule that targets an app has its owner
  change the app on every run.
- **Command line.** `troupe-cli` with JSON output: `status`, `agents.list`,
  `agents.get`, `agents.create`, `agents.update`, `agents.archive`, `agents.delete`, `chat`
  (one blocking turn), `chat.send` + `conversation.read` (a turn started in
  the background and read when it ends), `apps.list`, `apps.create`
  (`from=` an existing directory or `brief=` a one-line brief), `apps.change`,
  `apps.restore`, `apps.archive`.
- **Lark channel.** One outbound long connection (no public address, no
  callback server). The owner writes to the bot privately or names it in a
  group, and the agent chosen on the Channels page replies in the thread.
  The first person to write privately is bound as the owner and can be
  unbound there.

**Known limits:**

- The Lark channel is covered by protocol tests; it has not yet been run
  against a real Feishu app. Images, files and audio are not read yet.
- Antigravity has not been driven yet.
- Claude Code is driven through the ACP adapter on Windows (through a local
  gateway); macOS and Linux installs are not verified yet.
- Doubao CLI runs `doubao acp serve`; only the unattended delivery worker adds
  `--permission-mode bypass_permissions` inside its isolated worktree, as an
  explicit `delivery.json` option that is on by default, audited on every use
  and switchable per engine or member (see `docs/DELIVERY.md`). In its default
  mode the engine asks the client before a session-level MCP tool call and then
  fails the call anyway (see `docs/ARCHITECTURE.md`). File and command
  permissions stay with the engine's own settings.
- Schedules run only while the app is open.
- **Accounts**: an installation has an owner (admin) and the members the
  owner invites; each account's data lives in its own directory under the
  installation root. The desktop app and `troupe-cli` are the owner and
  never sign in; a browser signs in with a name and a password (the
  Settings page claims the installation and invites members). In the
  hosted service an account registers with an admin-generated activation
  code; the code binds a plan (seats, nodes, expiry) to that account's own
  workspace. When the plan expires the workspace is read-only until the
  plan is extended. Payment plugs into code generation later. See
  `docs/ARCHITECTURE.md`.

**Not yet:** push of events, licensing, and a native phone app. The phone reaches a server
today over HTTPS behind a reverse proxy (`troupe-server --public`), or
over the LAN entry (`troupe-server --lan`). Those pages say so instead
of showing empty controls.

## Quick start

You need Racket (full distribution) and at least one engine CLI that is
installed and signed in (`doubao`, `zcode`, `claude`, `codex` or `agy`).
There is no release yet; build from source:

```sh
git clone https://github.com/turlamai-labs/troupe.git && cd troupe
raco pkg install --auto git+https://github.com/turlamai-labs/glaze.git \
  git+https://github.com/turlamai-labs/keel.git \
  git+https://github.com/turlamai-labs/mcp-stdio.git crypto
racket main.rkt                 # the desktop app
racket server.rkt              # or: the browser entry (prints a token URL; loopback only)
racket server.rkt --lan         # ...also on the LAN for a phone: prints lan: http://<address>:8088/?glaze-token=…
racket server.rkt --public      # server deployment: loopback port for a reverse proxy (Caddy/nginx does HTTPS)
racket client.rkt               # the desktop app as a client of a troupe-server: the window shows the
                               # server's page and this computer's engines are offered to it as a node
racket app/cli.rkt status       # the same Core from the terminal
```

**Desktop as a client of a server.** `racket client.rkt` opens a
connect page: the server address, an account of that server and a
name for this computer. After that the window shows the server's page
(data and conversations live on the server) and this computer signs in
to the server as an *engine node*: it polls the server over HTTPS,
runs a dispatched turn with a local engine (Claude Code, Codex, …) and
streams the events back. The same connection is on the local app's Devices page
(「云服务」): connect a server there and the window opens that server's
page — its conversations, agents, applications, skills and members,
read from the server, nothing copied — with a Window menu to return to
this computer's page; the window starts there whenever the app opens
connected. Nothing connects into this computer, so it
works behind a company network. The node appears on the server's
Devices page, where it can be signed out; its engines appear in the
engine list as `<engine> · <computer>`. When the computer is offline,
a conversation on one of its engines says so instead of failing.
`racket main.rkt` stays the local app with its own data.

To package the desktop app on macOS with its icon (the same source as
the Windows `.ico`), build and then put the icon into the bundle:

```sh
racket scripts/make-icons.rkt icns
raco glaze build --entry main.rkt --name Troupe --version "$(cat VERSION)" --icon dist/Troupe.icns --sign - --out dist
racket scripts/macos-icon.rkt   # .icns into Contents/Resources + Info.plist
```

`--lan` is for a trusted network (home Wi-Fi): no HTTPS, and the token
crosses the LAN once in the clear. For reach from anywhere, run the
server on a machine with a public address and put a reverse proxy in
front of it (`reverse_proxy 127.0.0.1:8088`); the printed token URL
claims the installation, and members sign in after that.

1. On the **Engines** page, see which engines are installed and signed in.
2. Create an agent: a name, an engine and one line on what it is for.
3. Start a conversation and say what you want done.

## From a terminal: `troupe-cli`

The command line talks to the same Core as the app and prints JSON.

```sh
racket app/cli.rkt agents.list
racket app/cli.rkt agents.create name=Scout engine=doubao description="Research: dependencies, sources, comparisons"
racket app/cli.rkt chat.send agent=scout conversation=research text="Which WebSocket library fits Racket 9?"
racket app/cli.rkt conversation.read conversation=research
```

Exit codes: `0` the operation succeeded, `1` it failed, `2` the command
line was wrong. `racket app/cli.rkt --help` prints every operation with its
parameters.

## Add Troupe to another MCP client

`app/mcp.rkt` is the same server the engines use. Any MCP client can run it
and gets the operation table as tools (`troupe_status`, `troupe_agents_list`,
`troupe_chat`, …):

```json
{
  "mcpServers": {
    "troupe": {
      "command": "racket",
      "args": ["/path/to/troupe/app/mcp.rkt"]
    }
  }
}
```

## Development

```sh
raco make main.rkt verify.rkt app/cli.rkt app/mcp.rkt
raco test troupe/core/ troupe/engines/ shared/engine/ app/
raco glaze schema check --json
racket verify.rkt
```

CI runs the same gates on Linux, Windows and macOS, and fails if
`public/shared.css` differs from `design/prototype/shared.css`.
[AGENTS.md](AGENTS.md) has the rules for contributing, human or agent.

**Stack:** Racket with the Glaze desktop shell, keel (the operation table),
and mcp-stdio. No Node, no browser runtime beyond the system webview.

## Documentation

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): how the system fits together,
  the engine adapter and the engine status table (Chinese)
- [docs/NODE-PROTOCOL.md](docs/NODE-PROTOCOL.md): the node protocol, the hub/node
  topology and the headless Linux node install (Chinese)
- [docs/PRODUCT.md](docs/PRODUCT.md): who it is for, what it ships as, and
  the trust boundary (Chinese)
- [design/DESIGN.md](design/DESIGN.md): the review parameters of the
  interface prototype (theme, language, screens, states, phone width), the
  spacing system and the feedback rules (toast, inline hint, confirm)
- [CHANGELOG.md](CHANGELOG.md): what changed

## Install a release

No release has been published yet. When the first release ships, install it
from the [releases page](https://github.com/turlamai-labs/troupe/releases):

- download the package for your platform and the matching `.sha256` file;
- verify it before installing (`sha256sum -c Troupe-<version>-<platform>.zip.sha256`
  on Linux, `shasum -a 256 -c ...` on macOS, `Get-FileHash` on Windows);
- the app checks for updates itself against an Ed25519-signed manifest.

The package carries two more programs next to the app; all three share one
data directory:

| Program | Where | What it is |
| --- | --- | --- |
| `troupe-cli` | Windows: top of the install directory; macOS: `Troupe.app/Contents/MacOS/`; Linux: the install directory | the command line, JSON output (`troupe-cli status`, `troupe-cli agents.list`) |
| `troupe-server` | same | the browser entry: `troupe-server [port]` prints a token URL to open in a browser on the same machine |

The desktop app and the browser entry are the same interface over the same
data; the installer and the portable archive (`.zip` / `.tar.gz`) carry the
same files.

## License

AGPL-3.0. Third-party licenses are listed in `THIRD-PARTY.md` when applicable.
