# Server deployment

Troupe runs as a systemd service behind the reverse proxy that already
terminates TLS on the machine (Caddy or nginx). The service listens on
the loopback interface only; the proxy is the one thing that faces the
Internet. Nothing here names a host: the domain, the ports in use and
the credentials belong to the machine's own configuration.

## Layout on the machine

| Path | What |
| --- | --- |
| `/opt/racket` | Racket (full distribution) with the family packages installed (see below) |
| `/opt/troupe/releases/<commit>` | one directory per deployed build; a build is a `git archive` of the commit |
| `/opt/troupe/current` | symlink to the build in use; the service's working directory |
| `/var/lib/troupe` | state directory of the `troupe` service user; the data root is `data/` under it |
| `/etc/systemd/system/troupe.service` | `deploy/troupe.service` from this directory |

## Install

```sh
# Packages the server needs: the same pins as CI (keel first, glaze
# requires it). crypto comes from a pinned git commit.
raco pkg install --auto --no-docs --skip-installed \
  git+https://github.com/turlamai-labs/keel.git#09c6f93aead2faaed75cc143ed05ffe243bd0404 \
  git+https://github.com/turlamai-labs/mcp-stdio.git#3df8c5cb7710c0e62c702476db48835e17be9d24 \
  git+https://github.com/turlamai-labs/glaze.git#86ea649ec45439a2cedbbe65ca6726c54d7fb63d \
  "git+https://github.com/rmculpepper/crypto.git?path=crypto#713eaaf45a5e6c55bd3e97a32b2a90f61ef13c4f"

useradd --system --home-dir /var/lib/troupe --shell /usr/sbin/nologin troupe
mkdir -p /opt/troupe/releases /var/lib/troupe && chown troupe:troupe /var/lib/troupe

# A build from a checkout: git archive of the commit, unpacked as a release.
git archive --format=tar.gz -o troupe.tar.gz <commit>
mkdir /opt/troupe/releases/<commit> && tar -xzf troupe.tar.gz -C /opt/troupe/releases/<commit>
ln -sfn /opt/troupe/releases/<commit> /opt/troupe/current

# Compile once so the first start does not pay for it.
(cd /opt/troupe/current && raco make server.rkt app/mcp.rkt app/cli.rkt)

cp /opt/troupe/current/deploy/troupe.service /etc/systemd/system/troupe.service
systemctl daemon-reload && systemctl enable --now troupe
journalctl -u troupe -n 5      # prints the one-time URL that claims the installation
```

The `PATH` in the unit is the one the service user gets: an engine
adapter that is installed as an npm package (`codex-acp`,
`claude-agent-acp`) needs the Node `bin` directory in it, and the
engine CLI itself has to be installed and signed in **as the `troupe`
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

Unpack the new commit under `/opt/troupe/releases/`, move the
`current` symlink, `systemctl restart troupe`. Data stays in the state
directory. Rolling back is moving the symlink back.

## Engines

The server has no desktop, so the engines it can use are the CLIs
installed and signed in on it. The Engines page of the installation
shows which ones are available. A desktop app that connects to this
server and offers its own local engine as a compute node is planned,
not implemented.
