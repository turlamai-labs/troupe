# Optional GitHub delivery worker

Use one trusted repository per active worker. Ordinary chat members keep their normal engines. The designated inbox accepts a rough idea, drafts tasks and criteria, and asks about unresolved product choices. GitHub tracks approved issues, PRs and checks. No automation starts during module import.

## Local setup

1. Configure Git identity and sign into gh. Use a repository with main, squash merging and labels `ready`, `in-progress`, `review`, `needs-owner`, `done`. Review branch protection, CI isolation and automatic deployments first.
2. Choose members in Troupe. Each role is an existing member with its own engine; the engine picks its model by its own settings (the member's model field is a note, not a switch). The engine must be runnable on the worker machine; preflight rejects a role whose engine has no launch command. Read IDs with `racket app/cli.rkt agents.list`. Keep the reviewer separate from both authors. No delivery role is preassigned.
3. Create `delivery.json` in Troupe's local preference directory. Locate it with `racket -e '(display (build-path (find-system-path (quote pref-dir)) "Troupe"))'`. Replace the example identifiers. Never store credentials in this file or in command arguments.

```json
{
  "account": "OWNER",
  "repo": "OWNER/PROJECT",
  "inbox": "INTAKE_MEMBER_ID",
  "roles": {
    "planner": "PLANNER_ID",
    "developer": "BUILDER_ID",
    "repair": "FIXER_ID",
    "reviewer": "REVIEWER_ID"
  },
  "files": ["src/example.rkt", "tests/example.rkt"],
  "scope": "contract",
  "checks": ["unit"],
  "worker": false,
  "autoMerge": false,
  "bypassPermissions": {
    "default": true,
    "engines": {},
    "members": {}
  }
}
```

A role runs on the member's engine through the same chat turn the desktop uses: the engine registry, ACP or headless launch, sessions and history are shared with ordinary chat, so nothing is configured per role beyond the member. Each delivery step gets its own conversation (`delivery-<repo>-<role>-<subject>`) and the prompt, the reply and the engine are recorded in the history. The member's engine decides how to answer; the reply must contain one JSON object (prose or a code fence around it is accepted, anything else is rejected, never guessed). Screenshots for a `ui` review are written under the conversation's workspace and named in the prompt for a vision-capable engine to open. No model gateway, API key or model definition is configured for delivery.
Allow only small non-sensitive files. Their entire content goes to the member's engine. The model proposes complete replacements. Troupe creates a temporary worktree and pushes a branch. It never runs a model-proposed command. Treat generated code and tests as untrusted. The member must be trusted for unattended turns; its engine runs with the permission mode the owner configured for it.

`bypassPermissions` controls the one permission override the worker may apply: an engine whose registry entry carries unattended arguments (Doubao: `--permission-mode bypass_permissions`) is started with them so an unattended turn never waits on a client confirmation. The option is explicit in this file and on by default (`default`); `engines` (keyed by engine id) and `members` (keyed by member id) override it, a member entry overriding an engine entry. It is never read from the environment. The arguments are added only to turns the worker starts for a delivery conversation; a change turn runs with the isolated worktree as the engine's working directory, and ordinary chat never gets them. Every use is appended to `audit.jsonl` next to `delivery.json` (time, engine, member, role, conversation, arguments, worktree). The engine still only replies with JSON: files stay limited to `files`, no model-proposed command runs, and GitHub writes, merges, releases, signing and external delivery stay with the worker under `autoMerge` or the owner's approval.

Use `contract` only for non-UI work. For UI set `scope` to `ui`, supply `proofJob` (an exact entry in `checks`) and `verifier` (absolute local path to a trusted Racket verifier such as tlai-verify's verify.rkt). The verifier receives repository, SHA, workflow run ID and a new directory. It must return bound product evidence and PNGs. Use a vision-capable reviewer. Missing evidence blocks approval. Every check run must succeed. Skips, duplicate names and third-party checks need inspection.

## Operate

Send a rough idea to the inbox member in the desktop or browser chat. Refine by replying. Use `取消` to discard, or `确认` to publish the draft on GitHub and authorize implementation. A public issue is public. Use `进度 #7` for links and the current SHA. Manual approval uses `合并 #7 FULL_SHA` and repeats the gates. No release is created.

Enable `worker` and restart exactly one Troupe service or desktop host. Confirmation wakes it. Every 90 seconds the process reconciles GitHub state. Polling alone never calls a model. No cron job is needed. For manual operation the local CLI provides the same use cases.

```sh
racket app/cli.rkt delivery.message conversation=one 'text=I keep losing drafts after restart'
racket app/cli.rkt delivery.message conversation=one text=确认
racket app/cli.rkt delivery.tick
```

Each tick advances eligible issues. Only open owner-created issues with the Troupe marker and a single workflow state label are eligible. Repairs stop after two additional commits. After merge the issue stays open until main passes. Inspect interrupted pushes or ambiguous errors before restoring a label. The worker uses device notifications. Delivery operations are withheld from MCP.

## Limits and verification

One draft becomes one issue with a task list. Multi-repository routing, webhooks, direct screenshot delivery in chat, visual role configuration and distributed locking remain open. Keep one active worker. A missing required check waits for the matching job. Inspect filters if it never starts.

Tests isolate model and GitHub fixtures and exercise a stand-in turn, the reply parser and a real chat turn against a stand-in headless engine launched through `current-launcher`. Run `raco test troupe/core/delivery-test.rkt troupe/core/ops-test.rkt app/mcp-test.rkt server-test.rkt`.
