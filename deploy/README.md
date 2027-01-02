# Server deployment

Troupe runs as a systemd service behind the reverse proxy that already
terminates TLS on the machine (Caddy or nginx). The service listens on
the loopback interface only; the proxy is the one thing that faces the
Internet. Nothing here names a host: the domain, the ports in use and
the credentials belong to the machine's own configuration.

## Share the machine's Racket

The machine already runs Racket for its other services (a full
distribution, `/opt/racket`). Troupe shares that installation rather
than bringing a second Racket: the service runs
`/opt/racket/bin/racket` and uses the distribution's own copies of
crypto, ed25519 and the `*-lib` collections; the family packages ride
inside each release (next section) instead of its package directory.

This works because nothing in Troupe or the family packages needs a
Racket newer than the distribution's. Verified on Racket 9.0: every
collection loads, the service starts and serves the page and the API.
If a later change needs a newer Racket, split the deployment out into
its own installation and write the reason here.

## Nothing compiles on the machine

A small machine cannot compile the family packages: a 1.6 GB host
spent itself into swap doing so and took its other services down. So
nothing is installed into the machine's package directory and `raco
setup` is never run there. A release is a directory of **sources**:
Troupe's own tree plus the `glaze`, `keel`, `waybill` and `mcp-stdio
collections, each copied without its `compiled/` directory, and a
launcher that adds them to the collection search path:

```
/opt/troupe/releases/<commit>/
  server.rkt  public/  shared/  troupe/  app/  VERSION
  collections/{glaze,keel,waybill,mcp-stdio}/
  run.sh      exec /opt/racket/bin/racket -S collections server.rkt --public 18090
```

`deploy/pack.sh` builds this tarball on any machine with the family
packages installed (any Racket version: only sources are copied).
The machine's Racket (9.0, shared with its other services) loads the
sources directly; startup takes about ten seconds and about 250 MB,
which the unit's `MemoryMax=300M` allows. Packages the distribution
already has (crypto, ed25519, the `*-lib` collections) are not shipped.

## Layout on the machine

| Path | What |
| --- | --- |
| `/opt/racket` | the machine's Racket (full distribution), untouched; nothing is installed into its package directory |
| `/opt/troupe/releases/<commit>` | one directory per deployed build, sources only |
| `/opt/troupe/current` | symlink to the build in use |
| `/var/lib/troupe` | state directory of the `troupe` service user and the data root (`TROUPE_ROOT`) |
| `/etc/systemd/system/troupe.service` | `deploy/troupe.service` from this directory |
| the machine's Node | shared: engine adapters (`codex-acp`, `claude-agent-acp`) install into it with `npm -g` |

## Install

```sh
id -u troupe >/dev/null 2>&1 || useradd --system --home-dir /var/lib/troupe --shell /usr/sbin/nologin troupe
mkdir -p /opt/troupe/releases /var/lib/troupe && chown troupe:troupe /var/lib/troupe && chmod 750 /var/lib/troupe

# On a machine with the family packages: sh deploy/pack.sh
tar -xzf troupe-server-<commit>.tar.gz -C /tmp && cp -R /tmp/troupe-server-<commit>/releases/<commit> /opt/troupe/releases/
ln -sfn /opt/troupe/releases/<commit> /opt/troupe/current

cp /opt/troupe/current/deploy/troupe.service /etc/systemd/system/troupe.service
systemctl daemon-reload && systemctl enable --now troupe
journalctl -u troupe -n 5      # prints the one-time URL that claims the installation
```

`run.sh` reads `TROUPE_PORT` (18090 by default); the reverse proxy
talks to port + 1. An engine CLI, when the machine gets one, has to be
installed and signed in **as the `troupe` user** (its credentials live
in that user's home, which is the state directory).

## Reverse proxy

Caddy, on the same machine:

```
troupe.example.com {
	reverse_proxy 127.0.0.1:18091
	encode zstd gzip
}
```

The proxy forwards to port + 1 of the service's port (18091 for 18090).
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

Before packing, on a development machine: `raco make` every entry
module (`main.rkt server.rkt verify.rkt node.rkt mcp.rkt`) must exit 0
and `raco test` of `server-test.rkt`, `troupe/core/node-server-test.rkt`
and `troupe/core/node-test.rkt` must pass. A release that fails to start
makes systemd restart it in a loop, so nothing is packed or deployed
before these pass. Only a commit merged to `main` is deployed; a branch
is deployed for a rehearsal only and `main` follows before the work is
reported as done.

`sh deploy/pack.sh` at the new commit, unpack under
`/opt/troupe/releases/`, move the `current` symlink, `systemctl
restart troupe`. Data stays in the state directory. Rolling back is
moving the symlink back. A new family package version rides in the
next tarball the same way.

## Engines

The machine has no desktop, so the engines it can use are the CLIs
installed and signed in on it. The Engines page of the installation
shows which ones are available.

A desktop client can also act as an engine node for this server: signed
in to the same account, it reports its local engines over the node
routes and long-polls for turns. The server adds those engines to the
engine list, so an agent bound to one of them runs on that desktop
machine rather than on the server. The node connects out to whatever
server address the desktop client is configured against; this README
names no address. On the server side there is nothing extra to
configure: connected nodes appear under Settings › Devices › Engine
nodes, where a node can be signed out. The protocol is documented in
`docs/NODE-PROTOCOL.md`.
