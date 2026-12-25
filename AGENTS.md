# Troupe

## Family entry

- Work through `{skills_root}/tlai-product/SKILL.md` to locate the rules for the current task. Design and UI work also read that skill's `references/design-standard.md` and this repo's design, behaviour and token truth sources. Product direction and commercial eligibility: `PORTFOLIO.md` in `turlamai.github.io`.

## What this is

Troupe is a self-hosted team of long-lived AI members (agents) that keep working while the owner is away: they run on schedules and background tasks, hand work to each other, and come to the owner only when a decision is needed. Delivered as a self-hosted service reached through a browser and as a Glaze desktop app that runs the same Core.

## Platforms and entry points

| Entry | Stack | Directory | Status |
| --- | --- | --- | --- |
| Desktop app (Windows, macOS, Linux) | Glaze shell + shared web UI | `main.rkt`, `public/` | shell boots over the prototype UI |
| Self-hosted service | Racket HTTP server + WebSocket events | `server/` | planned |
| Agent entry (CLI) | Racket, `keel/cli` over the operation table | `app/cli.rkt` | available: `status`, `members.list`, `members.get` |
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

## Current decision and release

- Current decision: project brief (`docs/PRODUCT.md`), mobile strategy recorded there (no PWA; native apps after a Rivet real-device check).
- Release: `release.yml`, tag `v*`, signing secret `UPDATE_ED25519_PRIVATE_KEY_B64`; follow `tlai-product` "发布" before publishing.
- Details: `docs/PRODUCT.md`, `docs/ARCHITECTURE.md`, `docs/PIPELINE.md` (idea-to-release delivery pipeline and the role of each member), `design/DESIGN.md`.
- Public docs default to English; `*.zh-CN.md` paths are the Chinese equivalents.
