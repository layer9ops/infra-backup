#!/usr/bin/env bash
# Encrypt a local file into the repo — for things that do not live in a server file,
# e.g. an export from a web panel or a DNS zone dump.
#   ./scripts/encrypt.sh ~/Downloads/panel-export.json manual/panel-export.json
#   -> manual/panel-export.json.sops.json   (then delete the plaintext original)
set -euo pipefail
[ $# -eq 2 ] || { echo "usage: $0 <plaintext file> <destination path in repo>" >&2; exit 1; }
cd "$(dirname "$0")/.."
mkdir -p "$(dirname "$2")"
sops -e --input-type binary --output-type json "$1" > "$2.sops.json"
echo "Encrypted to $2.sops.json — remember to delete the plaintext: $1"
