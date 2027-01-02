#!/bin/sh
# Assemble a zero-compile Troupe release from this checkout and
# the Racket packages installed on this machine (any Racket version: the
# tree carries sources only, so the target's own Racket loads them).
#
#   sh deploy/pack.sh [out-dir]            -> <out-dir>/troupe-server-<sha>.tar.gz
#   sh deploy/pack.sh --node [out-dir]     -> <out-dir>/troupe-node-<sha>.tar.gz
#
# The server release carries the web UI, the HTTP service and the family
# collections. The node release carries only what a headless engine node
# needs: the troupe sources, the node entry and a launcher. No server,
# no public/ page, no family packages: the node closure loads Racket's
# own collections plus crypto.
set -eu
cd "$(dirname "$0")/.."
SHA=$(git rev-parse --short HEAD)

pack_server() {
  OUT=${1:-$(mktemp -d)}
  REL="$OUT/troupe-server-$SHA/releases/$SHA"
  PKGROOT=${PKGROOT:-}
  if [ -z "$PKGROOT" ]; then
    for d in $(racket -e '(require setup/dirs) (displayln (find-user-pkgs-dir)) (displayln (find-pkgs-dir))'); do
      [ -d "$d/glaze" ] && PKGROOT="$d" && break
    done
  fi
  [ -n "$PKGROOT" ] && [ -d "$PKGROOT/glaze" ] || { echo "package directory with glaze/keel/waybill/mcp-stdio not found; set PKGROOT" >&2; exit 1; }
  rm -rf "$OUT/troupe-server-$SHA"
  mkdir -p "$REL/collections"
  cp -R server.rkt VERSION public shared troupe app "$REL/"
  # The page's script and stylesheet carry the release in their URL, so a
  # browser never keeps the previous release's page code.
  sed -i.bak -e "s#href=\"shared.css\"#href=\"shared.css?v=$SHA\"#" \
             -e "s#src=\"app.js\"#src=\"app.js?v=$SHA\"#" "$REL/public/index.html"
  rm -f "$REL/public/index.html.bak"
  # Multi-collection packages: the named directory inside the package is
  # the collection. Single-collection packages: the package root is.
  for spec in glaze:glaze keel:keel waybill:waybill mcp-stdio:.; do
    pkg=${spec%%:*}; sub=${spec#*:}
    rsync -a --exclude compiled --exclude .git --exclude '*.zo' --exclude node_modules \
      "$PKGROOT/$pkg/$sub/" "$REL/collections/$pkg/"
  done
  cat > "$REL/run.sh" <<EOF
#!/bin/sh
# Zero-compile Troupe launcher: the collections ride in the release tree
# and load from source; this host never runs raco setup.
DIR="\$(cd "\$(dirname "\$0")" && pwd)"
exec /opt/racket/bin/racket -S "\$DIR/collections" "\$DIR/server.rkt" --public "\${TROUPE_PORT:-18090}"
EOF
  chmod +x "$REL/run.sh"
  find "$OUT/troupe-server-$SHA" -name compiled -type d -prune -exec rm -rf {} +
  find "$OUT/troupe-server-$SHA" -name '*.zo' -delete
  tar -czf "$OUT/troupe-server-$SHA.tar.gz" -C "$OUT" "troupe-server-$SHA"
  echo "$OUT/troupe-server-$SHA.tar.gz"
}

pack_node() {
  OUT=${1:-$(mktemp -d)}
  REL="$OUT/troupe-node-$SHA"
  rm -rf "$REL"
  mkdir -p "$REL/troupe"
  cp -R troupe/core troupe/engines "$REL/troupe/"
  # Tests, fake engines and their fixture are dev-only; no bytecode either.
  find "$REL" -name '*-test.rkt' -delete
  find "$REL" -name '*-fake-agent.rkt' -delete
  find "$REL" -name 'prompt.txt' -delete
  # Core modules that only the server/desktop shell loads: account HTTP
  # wrapping, license routes, the Lark channel, the app backend server,
  # the operation table and the node registry. The node closure never
  # requires them, so they stay out of the bundle.
  for f in account-http app-callbacks app-server app-tools import import-client \
           license license-http lark net node-server ops; do
    rm -f "$REL/troupe/core/$f.rkt"
  done
  find "$REL" -name compiled -type d -prune -exec rm -rf {} +
  find "$REL" -name '*.zo' -delete
  cp node.rkt "$REL/node.rkt"
  cp VERSION "$REL/"
  cat > "$REL/run.sh" <<EOF
#!/bin/sh
# Headless Troupe node launcher. The bundle carries sources only: no
# package directory, no compilation step on the host.
DIR="\$(cd "\$(dirname "\$0")" && pwd)"
RACKET_BIN="\${RACKET_BIN:-/opt/racket/bin/racket}"
[ -x "\$RACKET_BIN" ] || RACKET_BIN="\$(command -v racket)"
exec "\$RACKET_BIN" "\$DIR/node.rkt"
EOF
  chmod +x "$REL/run.sh"
  tar -czf "$OUT/troupe-node-$SHA.tar.gz" -C "$OUT" "troupe-node-$SHA"
  echo "$OUT/troupe-node-$SHA.tar.gz"
}

case "${1:-}" in
  --node) shift; pack_node "$@" ;;
  *) pack_server "$@" ;;
esac
