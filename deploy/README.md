# Server deployment

Troupe runs as a systemd service behind the reverse proxy that already
terminates TLS on the machine (Caddy or nginx). The service listens on
the loopback interface only; the proxy is the one thing that faces the
Internet. Nothing here names a host: the domain, the ports in use and
the credentials belong to the machine's own configuration.

## Share the machine's Racket

The machine already runs Racket for its other services (a full
distribution, `/opt/racket`). Troupe shares that installation and its
package directory rather than bringing a second Racket: the family
packages go into `/opt/racket/share/pkgs` next to the distribution's
own, and the service runs `/opt/racket/bin/racket`.

This works because nothing in Troupe or the family packages needs a
Racket newer than the distribution's. Verified on Racket 9.0 with the
CI pins (keel `09c6f93`, glaze `86ea649`, mcp-stdio `3df8c5c`,
waybill current) and the distribution's own copies of crypto, ed25519,
asn1-lib, net-lib and web-server-lib: the whole suite passes (552
tests). If a later change needs a newer Racket, split the deployment
out into its own installation and write the reason here.

## Nothing compiles on the machine

A small machine cannot compile the family packages: a 1.6 GB host
spent itself into swap doing so and took its other services down. So
everything arrives compiled:

| File | Built where | Lands where |
| --- | --- | --- |
| `troupe-<commit>.tgz` | a Mac (or any box) with the **same Racket version** as the machine, `raco make` of the source tree | `/opt/troupe/releases/<commit>` |
| `family-pkgs.tgz` | the same Mac: `raco pkg install` of the pins into a Racket of that version, then `tar` of `keel`, `glaze`, `mcp-stdio`, `waybill` with their `compiled/` directories | `/opt/racket/share/pkgs/` |

Racket bytecode (`.zo`) is the same on every platform for one Racket
version, so a Mac build is what the Linux machine runs. Packages the
distribution already has (crypto, ed25519, the `*-lib` collections) are
not shipped; the build machine compiles against the distribution's
copies of those (copy them over first) so the shipped `.zo` match.

The only step left for the machine is `raco setup`, which verifies the
`.zo` are newer than their sources and compiles nothing. Run it under
a memory cap anyway:

```sh
systemd-run --quiet --wait --scope -p MemoryMax=400M -p MemorySwapMax=0 \
  /opt/racket/bin/raco setup --no-docs --no-index
```

## Layout on the machine

| Path | What |
| --- | --- |
| `/opt/racket` | the machine's Racket (full distribution), now also holding keel, glaze, mcp-stdio, waybill in `share/pkgs` |
| `/opt/troupe/releases/<commit>` | one directory per deployed build |
| `/opt/troupe/current` | symlink to the build in use; the service's working directory |
| `/var/lib/troupe` | state directory of the `troupe` service user; the data root is `data/` under it |
| `/etc/systemd/system/troupe.service` | `deploy/troupe.service` from this directory |
| the machine's Node | shared: engine adapters (`codex-acp`, `claude-agent-acp`) install into it with `npm -g` |

## Install

```sh
# Packages, compiled, next to the distribution's own.
tar -xzf family-pkgs.tgz -C /opt/racket/share/
systemd-run --quiet --wait --scope -p MemoryMax=400M -p MemorySwapMax=0 \
  /opt/racket/bin/raco setup --no-docs --no-index

id -u troupe >/dev/null 2>&1 || useradd --system --home-dir /var/lib/troupe --shell /usr/sbin/nologin troupe
mkdir -p /opt/troupe/releases /var/lib/troupe && chown troupe:troupe /var/lib/troupe && chmod 750 /var/lib/troupe

# A build from a checkout, compiled with the machine's Racket version:
#   git worktree add <dir> <commit>
#   raco make -j4 server.rkt app/mcp.rkt app/cli.rkt main.rkt
#   tar --exclude=.git -czf troupe-<commit>.tgz -C <dir> .
mkdir /opt/troupe/releases/<commit> && tar -xzf troupe-<commit>.tgz -C /opt/troupe/releases/<commit>
ln -sfn /opt/troupe/releases/<commit> /opt/troupe/current

# Engine adapters, into the shared Node.
npm -g install @openai/codex @agentclientprotocol/codex-acp

cp /opt/troupe/current/deploy/troupe.service /etc/systemd/system/troupe.service
systemctl daemon-reload && systemctl enable --now troupe
journalctl -u troupe -n 5      # prints the one-time URL that claims the installation
```

An engine CLI has to be installed and signed in **as the `troupe`
user** (its credentials live in that user's home, which is the state
directory).

## Reverse proxy

Caddy, on the same machine:

```
troupe.example.com {
	reverse_proxy 127.0.0.1:8088
	encode zstd gzip
}
```

The proxy forwards to port + 1 of the service's port (8088 for 8087).
It must pass `X-Forwarded-Proto` through (Caddy's `reverse_proxy` sets
it), which is what makes the sign-in cookie `Secure`.

## Claim and sign in

1. `journalctl -u troupe` shows a URL with `?glaze-token=…`. Open it
   once in a browser: that claims the installation for its admin. Only
   the person who can read the service's output can do this.
2. Afterwards the token is not needed any more: the domain's page asks
   for a name and password, and the admin invites members on the
   Settings page. The account session is the only gate; the token is
   never shown to a browser again.
3. A phone uses the same domain in its browser. The layout narrows
   itself to the screen width.

## Upgrade

Build and compile the new commit with the machine's Racket version,
unpack under `/opt/troupe/releases/`, move the `current` symlink,
`systemctl restart troupe`. Data stays in the state directory. Rolling
back is moving the symlink back. When a family package changes, ship
it the same way and run the capped `raco setup` again.

## Engines

The machine has no desktop, so the engines it can use are the CLIs
installed and signed in on it. The Engines page of the installation
shows which ones are available. A desktop app that connects to this
server and offers its own local engine as a compute node is planned,
not implemented.
