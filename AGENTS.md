# Troupe

## Family entry

- Work through `{skills_root}/tlai-product/SKILL.md` to locate the rules for the current task. Design and UI work also read that skill's `references/design-standard.md` and this repo's design, behaviour and token truth sources. Product direction and commercial eligibility: `PORTFOLIO.md` in `turlamai.github.io`.

## What this is

Troupe is a self-hosted team of long-lived AI agents that keep working while the owner is away: they run on schedules and background tasks, hand work to each other, and come to the owner only when a decision is needed. Delivered as a self-hosted service reached through a browser and as a Glaze desktop app that runs the same Core.

## Platforms and entry points

| Entry | Stack | Directory | Status |
| --- | --- | --- | --- |
| Desktop app (Windows, macOS, Linux) | Glaze shell + shared web UI | `main.rkt`, `public/` | shell boots over the prototype UI |
| Self-hosted service | Racket HTTP server + WebSocket events | `server/` | planned |
| Agent entry (CLI) | Racket, `keel/cli` over the operation table | `app/cli.rkt` | available: `status`, `agents.list`, `agents.get`, delivery.message, delivery.tick (owner-only, see docs/DELIVERY.md) |
| Agent entry (MCP) | `mcp-stdio` over the same table | `app/mcp.rkt` | planned |
| Native phone app (iOS, iPadOS, Android) | Rivet, a remote control for the service | `mobile/` | planned; real-device verification first |

Core use cases live in the Core's operation table; CLI and MCP are thin adapters over it (family policy, "core capabilities callable by agents").

## Structure

- `troupe/core/` — domain model, operation table and version; no interface or transport dependencies
- `shared/engine/` — desktop engine: typed API routes over the table, signed update check
- `app/` — CLI and MCP adapters
- `public/` — the web UI shared by the desktop shell and the browser (`shared.css` is a verbatim copy of the design token source)
- `design/` — design contract and the interactive prototype (`design/prototype/`)
- `docs/` — product decision, architecture, pitfalls

## Completion gates

```sh
raco test troupe/core/ shared/engine/
raco make main.rkt verify.rkt app/cli.rkt
raco glaze schema check --json
diff design/prototype/shared.css public/shared.css
bash scripts/check-release-version.sh
racket verify.rkt            # native UI acceptance, needs a display
```

## Repo invariants

- Business rules live in `troupe/core/`; interfaces render and collect input only.
- Every use case is one row of the operation table; CLI, MCP, HTTP and the interfaces call the same handlers.
- Phone entry is a native app only: no PWA, no service worker, no web push.
- Notifications carry a wake-up signal only; conversation content stays on the owner's server.
- Public copy defines the category itself and names no competitor.
- Troupe follows Octopus (`archeryue/Octopus`) unless there is a reason to differ. Octopus is the reference for screens, names and how the sidebar is grouped. Change something only when the commercial product needs it or the change is clearly better, and write the reason next to the change. Every screen must be able to answer: does Octopus have this, or did we add it?

## Reference differences

| Troupe | Octopus | Why it differs |
| --- | --- | --- |
| Phone is a native app with push | browser on the phone | the owner is away from the desk; decided in `docs/PRODUCT.md` |
| First release builds static pages only | pages, backends, tools, cards | smaller first slice; the rest follows |
| Every app change is a version the owner can go back to | no version history | an agent can break a working app; going back is cheap to build |
| Built-in features are screens, not apps | Artifacts, AgentBoard, Usage and Monitor are apps | a missing built-in app must not be able to break the first launch |
| The owner confirms an action that cannot be taken back | no confirmation step | agents run unattended on schedules; nobody is there to answer the engine's own prompt |
| Engines also include ZCode and Doubao CLI (not Gemini CLI: it stopped serving individual accounts on 2026-06-18 and points them to Antigravity CLI) | Claude Code, Codex, Antigravity CLI | the three strongest first, plus the CLIs the owner uses daily; more engines follow one at a time |
| Account-side pages (Notifications, Access, Account and appearance) are tabs inside the account page; Manage items are chosen in the sidebar | one Account page, scrolled | keeps the sidebar short; may fold into one page later |

## Current decision and release

- Current decision: project brief (`docs/PRODUCT.md`), mobile strategy recorded there (no PWA; native apps after a Rivet real-device check).
- Release: `release.yml`, tag `v*`, signing secret `UPDATE_ED25519_PRIVATE_KEY_B64`; follow `tlai-product` "发布" before publishing. Version carriers are `VERSION`, `info.rkt`, `troupe/core/version.rkt` and the `CHANGELOG.md` heading — bump them together; CI runs `raco glaze check-release-version` and `raco test tests/update-test.rkt`. The update trust root is data: `shared/update.rktd` (application id, key id, feed URL) and `shared/update-public.pem`; `scripts/update-keys.sh` writes both and `scripts/make-update-manifest.sh` refuses a key that does not pair with the pinned public key. App icons come from `assets/icon-512.png` through `racket scripts/make-icons.rkt ico|icns` (no platform tools). The packaged exe passes glaze's `windows-console-smoke.ps1`, and a `raco exe --gui` probe showed Racket `subprocess` starts an engine without opening a console (2026-12-25); the console seen in development is `racket.exe`'s own.
- Details: `docs/PRODUCT.md`, `docs/ARCHITECTURE.md`, `docs/PIPELINE.md` (idea-to-release delivery pipeline and the role of each member), `design/DESIGN.md`.
- Public docs default to English; `*.zh-CN.md` paths are the Chinese equivalents.
