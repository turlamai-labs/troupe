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

Naming: the screens use plain names. Conversations, Agents, Schedules (its own
screen, with background tasks), Apps and Settings. The built-in agent
is Assistant.

Agents no longer carry per-agent capability switches: file and command
permissions follow the engine's own settings, and Troupe asks the owner
before an action that cannot be taken back.

The separate Needs you screen is gone. A question or a confirmation is
answered in the conversation, and Conversations shows how many wait for the
owner.

The Files screen is gone too. Agents keep clear of each other's files as
a rule the Core enforces, not as a screen.

Core: the built-in agent's id is now `assistant` (was `stagehand`).
