# Per-agent model and skills

Status: decided 2026-12-31; implemented across three PRs (data model and migration → node injection → interface). The reference is [archeryue/Octopus](https://github.com/archeryue/Octopus), where the model and the skills are part of an agent's definition and follow the agent whichever engine runs it.

## What was true before

- An agent record had a `model` string, shown in the conversation header and typed as free text in the editor. Nothing passed it to an engine: the model was whatever the engine on the node was configured with (`~/.claude/settings.json`, `~/.codex/config.toml`).
- Each agent owned a skills directory on the **hub** (`accounts/<acct>/workspaces/<ws>/agents/<id>/skills/`) and the standing text pointed the engine at that hub path. The engine runs on a **node**, where the path does not exist, so the engine only ever saw the skills installed on the node for its own user.
- The conversation page had no skills list and no skills entry; the agent card showed a static list of names.

## The model now

| Piece | Where | What |
| --- | --- | --- |
| Agent fields | `troupe/core/agents.rkt` | `model` (a model id or `"default"`) and `skills` (names enabled for this agent, from the workspace skills library). Migration: every existing agent keeps its engine, gets `"default"` and an empty list, so no conversation changes. |
| Skills library | `workspaces/<ws>/skills/<name>/SKILL.md` | One directory per skill, `SKILL.md` with `name` and `description` front matter (the [agentskills.io](https://agentskills.io) shape). Workspace admins add and remove skills; members enable them on their own agents. The per-agent `agents/<id>/skills/` directory stays for skills the agent writes for itself. |
| Model options | `troupe/engines/models.rkt` + `workspaces/<ws>/models.json` | A built-in list per engine (the ids the engine's own picker offers) plus admin extensions stored per workspace. `GET /api/engines` returns `models` for each engine; `PUT /api/engines/<id>/models` sets the extensions (admin). |
| Job payload | `troupe/core/node-server.rkt` | A job the hub hands a node carries `model`, `vault` and `skills: [{name, hash, files?}]`, read from the library at dispatch, so a node never needs the hub's files. Each skill ships its whole directory (text `{path, content}`, binary `{path, binary, base64}`) plus a SHA-256 over the sorted file pairs; the node reports cached `{name: hash}` on poll and the hub omits `files` for an unchanged skill. |
| Node injection | `troupe/core/node.rkt`, `troupe/core/chat.rkt`, `troupe/engines/acp.rkt`, `troupe/engines/headless.rkt` | See below. |

### How each engine receives it

| Engine | Model | Skills |
| --- | --- | --- |
| claude-code | `ANTHROPIC_MODEL` in the engine's environment for the session ([docs](https://code.claude.com/docs/en/model-config): the variable applies to the session launched with it). | The whole unpacked skill directory is copied to `<conversation dir>/.claude/skills/<name>/` before `session/new`; Claude Code reads project skills from `.claude/skills` under the working directory. |
| codex | Sent as `model` on `session/new`; a server that refuses the field gets the request again without it and the engine keeps its own config. | The whole directory is copied to both `<conversation dir>/.agents/skills/<name>/` and `.codex/skills/<name>/` ([docs](https://developers.openai.com/codex/skills): Codex scans `.agents/skills` from the working directory up). |
| zcode | Not injected: the bundled CLI has no model option Troupe knows of; the agent's provider config decides. | Inlined: only each enabled `SKILL.md` body is appended to the standing text under "Skills for this task" (scripts, references and assets are not copied), since the headless CLI has no skills directory Troupe can point it at. The same fallback covers any other engine. |

The standing text no longer names a hub path. It names the directory the node wrote the skills to (or the inline section), so the engine reads them before a task they cover.

The node caches one unpacked directory per `<name>-<hash>` and copies from the cache each turn; a skill that drops out of the job is removed from the conversation dir. In the copied files the hub substitutes `{skills_root}` with the engine's skill root absolute path, `{vault}` with the job's notes directory (empty when unset; a notice is appended to the standing rules), and `{secrets_ini}` from the node's own environment (`TROUPE_SECRETS_INI`, else `secrets.ini` beside the node state file); unresolved placeholders stay literal with a notice, and secret contents never travel in a job. Each unpacked directory gets a short `AGENTS.md` fragment (or `AGENTS-troupe.md` when the skill ships its own).

## Interface

- Agent editor: engine select, then a model select filled from that engine's options ("Engine default" first, the admin extensions last), and a skills list of the workspace library with a switch per skill. Native selects, 44 px targets, bottom sheet on phones.
- Conversation header shows `engine · model` as chosen; `"default"` shows the engine's name for its own default.
- A skills page (workspace admin) lists the library: name, description, add (paste `SKILL.md`), remove.
- Engines page: per engine the model options with an edit box for extensions.

## Permissions and isolation

- Members change model and skills on their own agents; workspace admins on any agent.
- Adding and removing library skills and extending model options: workspace admins.
- A node only ever receives the skills of the job it runs, inside the job. Nothing is written under the node user's own engine configuration.

## Migration

- `agents.json` records without `skills` load as `[]`; `model` keeps its value, `"default"` where empty.
- No `models.json` means built-in options only.
- Nodes on the previous version ignore the extra job fields; hubs on the previous version send jobs without them and the node runs as before.

## PR order

1. Data model, skills library, model options, job payload, migration, tests.
2. Node injection and standing text, tests with the fake agents.
3. Interface: editor, header, skills page, engines page; phone-width checks at 390, 360 and 320.
