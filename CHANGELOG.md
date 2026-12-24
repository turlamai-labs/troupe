# Changelog

All notable changes to Troupe are documented here. The version here, the
root `VERSION` file and `troupe/core/version.rkt` always hold the same value.

## [0.1.0] — unreleased

Project skeleton: the design contract and interactive prototype for the
core screens, the Racket Core with its operation table (`status`,
`members.list`, `members.get`), the `troupe-cli` adapter, the Glaze desktop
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
with background tasks), Apps, Manage (Schedules, Connectors, Channels, AI tools) and the account pages. The built-in agent is Assistant.

Sidebar: it follows Octopus. Every agent is a row with its own conversations
underneath, so a conversation is found by who it belongs to. Schedules,
Connectors, Channels and AI tools sit in one Manage group; the account entry
at the bottom opens Notifications, Access and Account and appearance.
Channels is a page of its own now (it used to be a setting under Access).

Agents no longer carry per-agent capability switches: file and command
permissions follow the AI tool's own settings, and Troupe asks the owner
before an action that cannot be taken back.

The separate Needs you screen is gone. A question or a confirmation is
answered in the conversation, and the agent's row in the sidebar shows how
many of its conversations wait for the owner.

The Files screen is gone too. Agents keep clear of each other's files as
a rule the Core enforces, not as a screen.

Core: the built-in agent's id is now `assistant` (was `stagehand`).

Naming again: the tools agents run on (Claude Code, Codex, Doubao CLI...)
are called AI tools, not engines. An engine is a part you embed; these
are other companies' products the owner signs into, and `shared/engine/`
already means the Glaze engine in this repo. The driver layer speaks ACP
(JSON-RPC over the tool's stdio). One client, `troupe/drivers/acp.rkt`,
serves every AI tool that speaks it, so an AI tool is a launch command.
It is tested against a stand-in tool process (handshake, session, a turn
with streamed text, a permission request answered from the client) and
has completed the handshake with the real Doubao CLI; `session/new`
against Doubao is still being worked out.
