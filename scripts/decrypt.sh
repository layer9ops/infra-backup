#!/usr/bin/env bash
# Decrypt one secret to stdout.
#   ./scripts/decrypt.sh secrets/web1/etc/nginx/ssl/site.key.sops.json > site.key
# Straight to a server, without a plaintext copy on your machine:
#   ./scripts/decrypt.sh secrets/web1/etc/app/.env.sops.json | ssh web1 'cat > /etc/app/.env'
set -euo pipefail
export SOPS_AGE_KEY_FILE="${SOPS_AGE_KEY_FILE:-$HOME/.config/sops/age/keys.txt}"
[ $# -eq 1 ] || { echo "usage: $0 <file.sops.json>" >&2; exit 1; }
exec sops -d --input-type json --output-type binary "$1"
