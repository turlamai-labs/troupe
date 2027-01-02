# Changelog

All notable changes to Troupe are documented here. The version here, the
root `VERSION` file and `troupe/core/version.rkt` always hold the same value.

## [Unreleased]

- **Sessions & workspaces**: a signed-out device session stays on file
  flagged `offline` and can be reopened (`api/account/sessions/reopen`);
  a session whose recorded workspace is no longer a membership falls back
  to the account's first workspace at sign-in and request scope; plan
  expiry is compared against the live clock instead of the boot-time
  snapshot. Removing an account also drops the workspaces it was the only
  member of.
- **Apps**: build states are `building` / `waiting` / `ready` / `failed`;
  a build with no running turn is reconciled to `failed` on boot and on
  every listing; `waiting` starts when an online node can run the engine;
  `api/apps/retry` re-runs a failed or interrupted build; the build thread
  runs under the caller's account/workspace scope.
- **Nodes**: event and answer requests refresh the node heartbeat, so a
  turn blocked on an authorization reply is not judged offline; an
  unanswered permission request times out with a clear message instead of
  being reported as a silent node; a `null` optionId without `finished`
  keeps the node polling for the answer.
- **Server entry**: `racket server.rkt --public` listens on loopback
  for a reverse proxy (Caddy, nginx) that terminates TLS and forwards
  `X-Forwarded-Proto`; sign-in cookies then carry `Secure`. The token
  URL printed at start claims the installation; members sign in after
  that. `docs/ARCHITECTURE.md` and `docs/deployment.svg` describe the
  three deployment modes (desktop, server, hosted).
- **Sidebar**: agents and conversations are two flat lists instead of
  conversations folded under each agent. A conversation shows the
  avatar of the agent it belongs to and says when it waits for the
  owner; the chat head lines up with the thread and the composer.
  Right-clicking the page no longer opens the browser menu (text fields
  keep theirs).
- **Agents**: a fresh installation starts with the assistant alone.
  An agent without conversations can be deleted for good, memory and
  skills included (`agents.delete`); one with conversations is
  archived, as before, and listed under "Archived" on the agents page with
  a restore button. A conversation remembers the agent that
  answered it, so agents on the same engine no longer share a list.

- **Accounts**: an installation has an owner (admin) and the members the
  owner invites. Each account's data lives in its own directory under the
  installation root (`accounts/<id>/`); the files an older version left
  in the root move into the owner's directory on first start. A browser
  signs in with a name and a password (30-day session cookie); the
  desktop app and `troupe-cli` are the owner and never sign in. The
  Settings page claims the installation, changes passwords and invites or
  removes members. Passwords are stored as scrypt hashes.

## [0.2.4] — 2026-12-29

Claude Code is the engine Troupe is driven with first, and the one the
fresh-install assistant runs on. Codex is driven the same way.

- **Agents remember between conversations**: each agent has a memory
  directory and a skills directory of its own beside the roster
  (`agents/<id>/memory/MEMORY.md`, `agents/<id>/skills/<name>/SKILL.md`),
  markdown the agent writes with its file tools. Claude Code's native
  memory is pointed at the directory when a session starts; other engines
  are told the paths and the protocol in front of the agent's standing
  text. Checked on a real machine: what one conversation told the agent
  was recalled in a new one.
- **Conversation control**: a message sent while a turn runs waits
  behind it (or cuts in by stopping the turn); under any message of
  yours, rewind to before it or fork a second conversation from that
  point. Both work on Troupe's own record and the engine's new session
  is told what remains, so they need no engine support. A session that
  starts in the middle of a conversation (after a rewind, a fork or a
  restart) is told the record instead of answering without context.
  The conversation the window opens on belongs to the first agent of
  the roster, so the first message reaches a member that exists. A
  message to the delivery inbox that is not a delivery (a question, a
  remark) is answered as an ordinary turn instead of failing.
- **A phone on the LAN**: `racket server.rkt --lan` also listens on every
  interface (port + 1) and prints an address with the one-time token; a
  small proxy forwards to the loopback server with the origin headers
  rewritten, so the token stays the only way in and streaming works.
  Opened in a browser, the page asks for notification permission and
  announces a question or a finished reply while it is not in front.
- **Codex drives conversations** through the ACP project's `codex-acp`
  adapter, with the model and provider from Codex's own config (a local
  gateway included). Checked on a real machine: streaming reply, a tool
  call the owner approves through the question card, a call into Troupe's
  own MCP server and a cancelled turn.
- **Claude Code drives conversations**: the ACP client starts the ACP
  project's `claude-agent-acp` adapter (a command of its own when
  installed, otherwise `npx -y`) and points it at the `claude` on the
  machine through `CLAUDE_CODE_EXECUTABLE`, so the version, model and
  permissions are the owner's own (`~/.claude/settings.json`, a local
  gateway such as Magpie behind `ANTHROPIC_BASE_URL`). Checked on a real
  machine: streaming reply, a tool call recorded in the history, a call
  into Troupe's own MCP server and a cancelled turn. Doubao CLI moves
  down the list; it is not a standard agent (an empty environment for
  the session's MCP servers, its own `session/new` validation) and is
  no longer the default.
- **The Engines page says "installed" by the engine's own program**
  (`claude --version`), not by the adapter's; a missing adapter is
  fetched by npx and does not count as "not installed".
- **New members get the first installed engine**, not a fixed one, in
  the app and the prototype.
- **`scripts/engine-check.rkt <engine id>`** drives a real engine
  through the Core for the whole of a turn; `scripts/acp-smoke.rkt`
  stays the quick handshake check.
- **Tests no longer read the owner's data directory**: the operation
  table and app server tests start from the fresh-install roster and
  write to temporary files, so they pass on a machine with a stored
  roster and leave it alone.

## [0.2.3] — 2026-12-28

A conversation answers when the engine cannot start Troupe's MCP
server, and the member page works on first open.

- **A message gets its reply without MCP**: when the engine could not
  start the MCP servers (a security product holding the companion on
  Windows, a connector that hangs), the session was refused and the
  turn ended with no reply. The session is now opened again with
  fewer servers, first without Troupe's own, then without any; other
  failures still stop the turn.
- **The member page shows the owner's agents from the start**: it
  showed placeholder agents until something was edited.
- **New member, edit and archive work**: the page sent the fields
  in a shape the API did not read, and the answer was refused on
  the way back, so creating a member did nothing visible. The HTTP
  server test now covers the three operations.
- **The reply names its agent**: the name showed as an object.
- **The instructions of a turn are no longer drawn as a failed turn**:
  they are a quiet line above the first message.
- **The title-bar icon reads at 16 px**: the mark is a hub with three
  spokes there instead of rings one pixel wide.

## [0.2.2] — 2026-12-28

Two fixes for sending a message in the installed app.

- **Messages get a reply again**: the installed app told the engine to
  start Troupe's own MCP server with a Racket and a source file that
  only exist in a source tree, so every new session failed and nothing
  came back. The release now ships `troupe-mcp` next to the app (all
  three platforms) and the app starts that instead; from a source tree
  it still runs `app/mcp.rkt` with the Racket next to it. CI builds
  the companion on every platform and runs an `initialize` through it.
- **The chat finds its agent**: sending a message in a conversation
  did nothing, because the page looked the agent up by the wrong id and
  gave up before sending. It now reads the agent the conversation
  belongs to.

## [0.2.1] — 2026-12-28

A packaging fix for Windows.

- **Silent launch**: the Windows app no longer opens a console window
  showing `http://127.0.0.1:…` before the window, nor leaves one behind
  after it closes. The entry module now discards the values `run-app`
  and the engine's startup forms return, so nothing reaches Racket's
  top-level printer. A source-level regression test guards every entry
  module against value-producing top-level forms.

## [0.2.0] — 2026-12-28

The app grows from a chat with agents into the place their work lives.

- **Agents**: create, edit and archive agents in the app; the engine and
  model per agent stay, the settings page shows each engine's install state
  (Doubao CLI, ZCode, Claude Code, Codex, Antigravity).
- **Schedules**: weekly and interval runs per agent with last result and
  next run, created in the app.
- **Apps**: agents build small web apps from a one-line brief; every change
  is a new version you can open, restore or keep working on from the chat.
- **Connections**: MCP servers the engine reaches, and a Lark channel where
  a private chat's first writer becomes the owner.
- **Updates**: Settings → About shows the running version and checks the
  signed release feed; a new version opens its release page. The trust
  root lives in `shared/update.rktd` and `shared/update-public.pem`.
- **Fixes**: no console window on start, the title bar icon at every
  Windows scale, the apps list no longer clears its own draft, a missing
  conversation no longer breaks the chat head, the footer names the live
  engine, and the UI says 智能体 everywhere.
## [0.1.0] — 2026-12-26

First release. What you get:

- Desktop app (Windows MSI and portable zip, macOS Apple-silicon DMG and
  zip, Linux deb / rpm / AppImage / Flatpak and tarball) with the same
  `troupe-cli` and `troupe-server` next to it; all three share one data
  directory.
- Agents with their own instructions, engine and model, talking to the
  engines you already have installed and logged into (Claude Code, Codex,
  Antigravity CLI, ZCode, Doubao CLI), over ACP.
- Conversations with streamed replies, tool calls shown as they happen,
  permission questions answered in the conversation, handoffs between
  agents, produced files, rename and delete.
- Schedules (daily or weekly) that start a turn at the set time, or
  point at an app so its owner keeps it up to date.
- Apps an agent builds for you: open it, ask for changes, every change a
  version you can return to; apps can declare tools and a backend, call
  the agents, notify you and pin to the sidebar.
- Connectors (MCP servers handed to every engine session), the Lark
  channel, and Troupe's own MCP server so other agent tools can drive it.
- The self-hosted browser entry (`troupe-server`), loopback only, token
  bootstrapped into an HttpOnly cookie.
- Ed25519-signed update feed.

Not yet: LAN or public access with HTTPS, accounts and invitations, push
to phones, the Rivet phone client.

Known issue: the Windows MSI needs an administrator account (it writes a
machine registry key); on a machine without that, use the portable zip.

History of the work, in order:

Delivery pipeline decision (docs/PIPELINE.md): ideas land as GitHub
issues, Troupe members split them into board tasks, implement and self-verify on
self-hosted runners, and report three-state acceptance with screenshots.

Project skeleton: the design contract and interactive prototype for the
core screens, the Racket Core with its operation table (`status`,
`agents.list`, `agents.get`), the `troupe-cli` adapter, the Glaze desktop
shell over the shared web UI, and the signed release pipeline.

Mobile decision: the phone is a client only (no Racket on the phone), it
talks to the server over Rivet's device channel, and the two pieces Rivet
does not provide yet (the server side of that channel in Racket, and
reach plus push outside the local network) are Troupe's to build. The
first verification pass and what is still unverified are recorded in
`docs/ARCHITECTURE.md`.

Design: an Apps screen joins the prototype and the design contract. An agent
builds a small tool for the user, it opens inside Troupe in its own frame, the
user asks the owning agent for changes, and every change is a version that
can be restored.

Naming: the screens use plain names. Agents, Schedules (its own screen,
with background tasks), Apps, Manage (Schedules, Connectors, Channels,
Engines) and the account pages. The built-in agent is Assistant.

Sidebar: it follows Octopus. Every agent is a row with its own conversations
underneath, so a conversation is found by who it belongs to. Schedules,
Connectors, Channels and Engines sit in one Manage group; the account entry
at the bottom opens Notifications, Access and Account and appearance.
Channels is a page of its own now (it used to be a setting under Access).

Agents no longer carry per-agent capability switches: file and command
permissions follow the engine's own settings, and Troupe asks the owner
before an action that cannot be taken back.

One word in the Core as well: troupe/core/agents.rkt, the agent record,
agents.list / agents.get / agents.create / agents.update /
agents.archive, POST api/agents, troupe_agents_* tools and
troupe-cli agents.list (they were member, members.*). A roster stored
before the rename (members.json) is read once; the next save writes
agents.json. Agents are created, changed and archived one at a time;
an archived agent keeps its conversations and can be restored.

The separate Needs you screen is gone. A question or a confirmation is
answered in the conversation, and the agent's row in the sidebar shows how
many of its conversations wait for the owner.

The Files screen is gone too. Agents keep clear of each other's files as
a rule the Core enforces, not as a screen.

Core: the built-in agent's id is now `assistant` (was `stagehand`).

Engines: Gemini CLI is out. It stopped serving individual accounts on 2026-06-18 and sends them to Antigravity CLI, so the first version covers Claude Code, Codex, Antigravity CLI, ZCode and Doubao CLI.

Chat: the first real turn. Inside the desktop shell, a message goes to the
Core (`troupe/core/chat.rkt`), which runs the agent's engine over ACP and
streams the reply back to the page (`POST /api/chat`, server-sent events
`chunk` / `done` / `error`; `POST /api/chat/cancel` stops a turn). The
engine process and session stay alive per conversation. The Assistant
agent now runs on Doubao CLI, the engine verified on this machine; the
other engines are listed in `troupe/engines/registry.rkt` with their
launch command marked unverified until `scripts/acp-smoke.rkt` passes. The
file:// preview without the shell keeps the fixture turn.
Permissions: when the engine asks before a tool call, reads are allowed
without asking and edits or commands become a confirmation card in the
thread (`question` event on `POST /api/chat`, answered through
`POST /api/chat/answer`; an unanswered question is refused after ten
minutes). The idea of a tool policy comes from Octopus; the card in the
conversation is Troupe's own.
Engines: the adapter layer speaks ACP (JSON-RPC over the engine's stdio).
One client, `troupe/engines/acp.rkt`, serves every engine that speaks it, so
an engine is a launch command. It is tested against a stand-in engine
process (handshake, session, a turn with streamed text, a permission
request answered from the client) and with the real Doubao CLI end to end
(handshake, session, a turn whose reply streams back, `end_turn`). The
engine's `session/new` needs `mcpServers` as an array even when empty, and
the client now sends it. `scripts/acp-smoke.rkt` runs one turn against any
installed engine: `racket scripts/acp-smoke.rkt <cwd> doubao acp serve`.
