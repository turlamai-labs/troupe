#!/bin/sh
# Assemble a zero-compile Troupe server release from this checkout and
# the Racket packages installed on this machine (any Racket version: the
# tree carries sources only, so the server's own Racket loads them).
#
#   sh deploy/pack.sh [out-dir]        -> <out-dir>/troupe-server-<sha>.tar.gz
#
# The target host needs only Racket (9.0 or later) with its full
# distribution; nothing is compiled there and no package is installed
# into its package directory. Extract under /opt/troupe/releases/<sha>,
# point /opt/troupe/current at it and run run.sh from a systemd unit
# with a memory cap (see deploy/README.md).
set -eu
cd "$(dirname "$0")/.."
SHA=$(git rev-parse --short HEAD)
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
