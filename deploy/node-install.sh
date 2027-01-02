#!/bin/sh
# Install the headless Troupe node on a Linux box with systemd (a VPS or
# a home machine). Idempotent: re-running upgrades the bundle in
# /opt/troupe-node and keeps the saved client.json in the state directory.
#
#   curl -fsSL <hub>/download/node-install.sh -o node-install.sh
#   sudo bash node-install.sh                                   # interactive; bundle from <hub>
#   sudo TROUPE_SERVER=https://host TROUPE_ACCOUNT=alice \
#        TROUPE_PASSWORD=… bash node-install.sh                 # non-interactive
#
# The hub address is never written into this repo; it lives in the unit's
# credentials drop-in or in client.json on the machine.
set -eu

NODE_DIR=/opt/troupe-node
STATE_DIR=/var/lib/troupe-node
NODE_USER=${TROUPE_NODE_USER:-troupe-node}
RACKET_DIR=/opt/racket
MEM_MAX=${TROUPE_NODE_MEMORY_MAX:-512M}
RACKET_VERSION=${RACKET_VERSION:-9.3}

# ---------- sanity -----------------------------------------------------------------------------

[ "$(id -u)" -eq 0 ] || { echo "run as root: sudo bash node-install.sh" >&2; exit 1; }

OS=$(uname -s)
[ "$OS" = "Linux" ] || { echo "this installer supports Linux only (got $OS)" >&2; exit 1; }

ARCH=$(uname -m)
case "$ARCH" in
  x86_64|amd64) RACKET_ARCH=x86_64 ;;
  aarch64|arm64) RACKET_ARCH=aarch64 ;;
  *) echo "unsupported architecture: $ARCH" >&2; exit 1 ;;
esac

# ---------- Racket ------------------------------------------------------------------------------

find_racket() {
  if command -v racket >/dev/null 2>&1; then command -v racket; return 0; fi
  [ -x "$RACKET_DIR/bin/racket" ] && { echo "$RACKET_DIR/bin/racket"; return 0; }
  return 1
}

racket_version() { "$1" -e '(displayln (version))' 2>/dev/null | tr -d '[:space:]'; }

# $1 installed version, $2 minimum; awk compares dotted numbers.
ver_at_least() {
  awk -v a="$1" -v b="$2" 'BEGIN {
    split(a, x, "."); split(b, y, ".");
    for (i = 1; i <= 3; i++) { if ((x[i] + 0) > (y[i] + 0)) exit 0; if ((x[i] + 0) < (y[i] + 0)) exit 1 }
    exit 0 }'
}

install_racket_minimal() {
  TGZ="racket-minimal-${RACKET_VERSION}-${RACKET_ARCH}-linux-cs.tgz"
  URL="https://download.racket-lang.org/installers/${RACKET_VERSION}/$TGZ"
  echo "installing Racket minimal $RACKET_VERSION into $RACKET_DIR"
  TMP=$(mktemp -d)
  trap 'rm -rf "$TMP"' EXIT
  curl -fsSL "$URL" -o "$TMP/$TGZ"
  rm -rf "$RACKET_DIR"
  mkdir -p "$RACKET_DIR"
  tar -xzf "$TMP/$TGZ" -C "$RACKET_DIR" --strip-components=1
  RACKET_BIN="$RACKET_DIR/bin/racket"
}

RACKET_BIN=""
if CANDIDATE=$(find_racket); then
  V=$(racket_version "$CANDIDATE" || echo "")
  if [ -n "$V" ] && ver_at_least "$V" "8.8"; then
    echo "using existing Racket $V at $CANDIDATE"
    RACKET_BIN="$CANDIDATE"
  else
    echo "existing Racket '${V:-unknown}' is older than 8.8; leaving it in place, installing a private copy"
  fi
fi

if [ -z "$RACKET_BIN" ] && command -v apt-get >/dev/null 2>&1; then
  echo "trying apt for a Racket ≥ 8.8"
  apt-get update -qq || true
  apt-get install -y -qq racket || true
  if CANDIDATE=$(find_racket); then
    V=$(racket_version "$CANDIDATE" || echo "")
    if [ -n "$V" ] && ver_at_least "$V" "8.8"; then
      echo "using apt Racket $V"
      RACKET_BIN="$CANDIDATE"
    fi
  fi
fi

if [ -z "$RACKET_BIN" ]; then
  install_racket_minimal
fi

# Collections the node closure loads beyond racket/base. A minimal
# distribution may miss them; install what is missing best-effort instead
# of breaking the Racket already on the box.
missing=""
for coll in base64 crypto; do
  "$RACKET_BIN" -e "(require $coll)" 2>/dev/null || missing="$missing $coll"
done
if [ -n "$missing" ]; then
  echo "missing Racket collections:$missing; installing them"
  "$(dirname "$RACKET_BIN")/raco" pkg install --auto --no-docs $missing \
    || echo "warning: could not install$missing; the node may fail to start" >&2
fi

# ---------- service user ------------------------------------------------------------------------

if ! id -u "$NODE_USER" >/dev/null 2>&1; then
  echo "creating system user $NODE_USER"
  useradd --system --home-dir "$STATE_DIR" --shell /usr/sbin/nologin "$NODE_USER"
fi
mkdir -p "$STATE_DIR"
chown -R "$NODE_USER:$NODE_USER" "$STATE_DIR"
chmod 750 "$STATE_DIR"

# ---------- credentials -------------------------------------------------------------------------

SERVER=${TROUPE_SERVER:-}
ACCOUNT=${TROUPE_ACCOUNT:-}
PASSWORD=${TROUPE_PASSWORD:-}

# A saved client.json (upgrades, or a first run that already signed in)
# keeps working; only prompt when there is no saved session.
CFG="$STATE_DIR/client.json"
have_saved=no
[ -f "$CFG" ] && grep -q '"token"' "$CFG" && have_saved=yes

if [ "$have_saved" = no ]; then
  if [ -z "$SERVER" ] && [ -t 0 ]; then
    printf 'Server address (e.g. https://troupe.example.com): '; read SERVER
  fi
  if [ -z "$ACCOUNT" ] && [ -t 0 ]; then
    printf 'Account name: '; read ACCOUNT
  fi
  if [ -z "$PASSWORD" ] && [ -t 0 ]; then
    stty -echo 2>/dev/null || true
    printf 'Password: '; read PASSWORD; stty echo 2>/dev/null || true; echo
  fi
fi

# ---------- bundle -------------------------------------------------------------------------------

find_bundle() {
  if [ -n "${TROUPE_NODE_TARBALL:-}" ] && [ -f "$TROUPE_NODE_TARBALL" ]; then
    echo "$TROUPE_NODE_TARBALL"; return
  fi
  SCRIPT_DIR=$(dirname "$0")
  local_tgz=$(ls "$SCRIPT_DIR"/troupe-node-*.tar.gz 2>/dev/null | head -n1)
  [ -n "$local_tgz" ] && { echo "$local_tgz"; return; }
  [ -f /opt/troupe-node/troupe-node.tar.gz ] && { echo /opt/troupe-node/troupe-node.tar.gz; return; }
  # Nothing local: the hub serves its own node bundle.
  if [ -n "$SERVER" ]; then
    dl=$(mktemp -d)/troupe-node.tar.gz
    curl -fsSL "${SERVER%/}/download/troupe-node.tar.gz" -o "$dl" && echo "$dl"
  fi
}

TARBALL=$(find_bundle || true)
[ -n "$TARBALL" ] && [ -f "$TARBALL" ] || {
  echo "node bundle not found: place troupe-node-*.tar.gz next to this script, set TROUPE_NODE_TARBALL, or give TROUPE_SERVER so it can be downloaded from the hub" >&2
  exit 1
}

echo "unpacking $TARBALL into $NODE_DIR"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
tar -xzf "$TARBALL" -C "$TMP"
SRC=$(find "$TMP" -maxdepth 1 -type d -name 'troupe-node-*' | head -n1)
[ -n "$SRC" ] || { echo "bundle does not contain a troupe-node-* directory" >&2; exit 1; }
rm -rf "$NODE_DIR"
mkdir -p "$NODE_DIR"
cp -R "$SRC/." "$NODE_DIR/"
chmod +x "$NODE_DIR/run.sh"

# ---------- systemd unit ------------------------------------------------------------------------

UNIT=/etc/systemd/system/troupe-node.service
cat > "$UNIT" <<EOF
[Unit]
Description=Troupe headless engine node
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=60
StartLimitBurst=3

[Service]
Type=simple
User=$NODE_USER
Group=$NODE_USER
WorkingDirectory=$STATE_DIR
Environment=TROUPE_ROOT=$STATE_DIR
Environment=HOME=$STATE_DIR
Environment=PATH=/opt/racket/bin:/usr/local/bin:/usr/bin:/bin
ExecStart=$NODE_DIR/run.sh
Restart=always
RestartSec=5
TimeoutStopSec=10
# Racket exits cleanly on SIGINT; its SIGTERM handling waits out the stop timeout.
KillSignal=SIGINT
MemoryMax=$MEM_MAX
UMask=0077
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=strict
ReadWritePaths=$STATE_DIR
ProtectKernelTunables=yes
ProtectControlGroups=yes
RestrictSUIDSGID=yes

[Install]
WantedBy=multi-user.target
EOF

DROPDIR=/etc/systemd/system/troupe-node.service.d
mkdir -p "$DROPDIR"
if [ -n "$SERVER" ] || [ -n "$ACCOUNT" ] || [ -n "$PASSWORD" ]; then
  cat > "$DROPDIR/credentials.conf" <<EOF
[Service]
Environment="TROUPE_SERVER=$SERVER"
Environment="TROUPE_ACCOUNT=$ACCOUNT"
Environment="TROUPE_PASSWORD=$PASSWORD"
EOF
  chmod 600 "$DROPDIR/credentials.conf"
else
  rm -f "$DROPDIR/credentials.conf"
fi

# ---------- start -------------------------------------------------------------------------------

systemctl daemon-reload
systemctl enable troupe-node
# Restart also when the service already ran: an upgrade or a first credential
# must reach the running process.
systemctl restart troupe-node
sleep 2
systemctl status troupe-node --no-pager || true
echo
echo "Node installed. Follow the log with: journalctl -u troupe-node -f"
