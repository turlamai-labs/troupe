#!/usr/bin/env bash
# Generate the Ed25519 keypair that signs Troupe update manifests
# (family pattern: patchbay/bitsmith scripts/update-keys.sh, no-lingering
# edition).
#
#   scripts/update-keys.sh [private-key-path]
#
# Default private key location: ${TMPDIR:-/tmp}/Troupe-update-signing-key.pem
# — a one-shot artifact OUTSIDE the repository. The generated key must be
# vaulted immediately and the source file deleted after both steps:
#
#   cd ~/Sync/Keys
#   openssl pkey -in <key> -outform DER | openssl base64 -A | ./keys set troupe UPDATE_ED25519_PRIVATE_KEY_B64 -
#   openssl pkey -in <key> -pubout -outform DER | openssl base64 -A \
#     | ./keys set troupe UPDATE_ED25519_PUBLIC_KEY_B64 -
#   ./keys set troupe UPDATE_KEY_ID troupe-2026-12
#   gh secret set UPDATE_ED25519_PRIVATE_KEY_B64 --repo turlamai-labs/troupe < <(openssl pkey -in <key> -outform DER | openssl base64 -A)
#   rm <key>          # 散件即到即收 — secrets.ini is the only long-term home
#
# The public key is written to shared/update-public.pem (Ed25519 SPKI, PEM)
# and pinned, with its key id, in shared/update.rktd — the trust root
# app/update.rkt and scripts/make-update-manifest.sh read.
set -euo pipefail

KEY_PATH="${1:-${TMPDIR:-/tmp}/Troupe-update-signing-key.pem}"

# Ed25519 needs OpenSSL 3+ (macOS ships LibreSSL, which cannot do it).
OPENSSL_BIN="${OPENSSL_BIN:-}"
if [[ -z "$OPENSSL_BIN" ]]; then
  for candidate in /opt/homebrew/opt/openssl@3/bin/openssl \
                   /usr/local/opt/openssl@3/bin/openssl openssl; do
    if command -v "$candidate" >/dev/null 2>&1 \
       && "$candidate" version 2>/dev/null | grep -q "OpenSSL 3"; then
      OPENSSL_BIN="$candidate"
      break
    fi
  done
fi
[[ -n "$OPENSSL_BIN" ]] || {
  echo "error: OpenSSL 3.x required for Ed25519 (brew install openssl@3," >&2
  echo "       or set OPENSSL_BIN=/path/to/openssl)" >&2
  exit 1
}

if [[ -f "$KEY_PATH" ]]; then
  echo "Private key already exists: $KEY_PATH" >&2
  echo "Delete it first if you really want to rotate (rotating requires a" >&2
  echo "public-key rollout release)." >&2
  exit 1
fi

umask 077
"$OPENSSL_BIN" genpkey -algorithm ed25519 -out "$KEY_PATH"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KEY_ID="${KEY_ID:-troupe-$(date +%Y-%m)}"
"$OPENSSL_BIN" pkey -in "$KEY_PATH" -pubout -out "$ROOT/shared/update-public.pem"
sed -i.bak -E "s#^\(key-id\. .*#(key-id . \"$KEY_ID\")#" "$ROOT/shared/update.rktd"
rm -f "$ROOT/shared/update.rktd.bak"
PUB_B64="$("$OPENSSL_BIN" pkey -in "$KEY_PATH" -pubout -outform DER 2>/dev/null | openssl base64 -A)"
FPR="$("$OPENSSL_BIN" pkey -in "$KEY_PATH" -pubout -outform DER 2>/dev/null | shasum -a 256 | cut -c1-16)"

echo "Private key (one-shot artifact): $KEY_PATH"
echo "Vault it now (see header of this script), then delete it."
echo "Public key fingerprint sha256(DER pub) first 16: $FPR"
echo "Pinned: shared/update-public.pem, key id $KEY_ID in shared/update.rktd"
echo "  ./keys set troupe UPDATE_KEY_ID $KEY_ID"
echo "Public key (base64 SPKI DER):"
echo "  $PUB_B64"
