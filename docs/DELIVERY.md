# Optional GitHub delivery worker

Use one trusted repository per active worker. Ordinary chat members keep their normal engines. The designated inbox accepts a rough idea, drafts tasks and criteria, and asks about unresolved product choices. GitHub tracks approved issues, PRs and checks. No automation starts during module import.

## Local setup

1. Configure Git identity and sign into gh. Use a repository with main, squash merging and labels `ready`, `in-progress`, `review`, `needs-owner`, `done`. Review branch protection, CI isolation and automatic deployments first.
2. Choose members in Troupe. Set each engine and exact model. Read IDs with `racket app/cli.rkt agents.list`. Keep the reviewer separate from both authors. No delivery role is preassigned.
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
  "adapters": { "ENGINE_ID": 8000 },
  "files": ["src/example.rkt", "tests/example.rkt"],
  "scope": "contract",
  "checks": ["unit"],
  "worker": false,
  "autoMerge": false
}
```

Each engine ID must map to a trusted local adapter. A port selects a loopback gateway using OpenAI-compatible chat completions at `/v1/chat/completions`. It must honor the requested model and return a JSON object in the first message's content. Keep authentication in the gateway. Alternatively supply an argument array with an absolute CLI executable and a separate `{model}` placeholder. It reads the model and messages as JSON on stdin, returning the requested JSON object on stdout. A general interactive CLI needs a compatible bridge. No automatic model substitution occurs.

Allow only small non-sensitive files. Their entire content goes to the configured adapter. The model proposes complete replacements. Troupe creates a temporary worktree and pushes a branch. It never runs a model-proposed command. Treat generated code and tests as untrusted. Use trusted adapters with autonomous tools disabled.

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

One draft becomes one issue with a task list. Multi-repository routing, board sync, webhooks, direct screenshot delivery in chat, visual role configuration and distributed locking remain open. Keep one active worker. A missing required check waits for the matching job. Inspect filters if it never starts.

Tests isolate model and GitHub fixtures and exercise an actual adapter subprocess and authenticated HTTP chat request. Run `raco test troupe/core/delivery-test.rkt troupe/core/ops-test.rkt app/mcp-test.rkt server-test.rkt`.
