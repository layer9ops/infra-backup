#!/usr/bin/env bash
# Pull configuration from your servers into this git repository.
#
#   ./scripts/pull-configs.sh                 all hosts in config/hosts.conf
#   ./scripts/pull-configs.sh web1            one host
#   ./scripts/pull-configs.sh --dumps         also run "secretcmd" lines (database dumps etc.)
#   ./scripts/pull-configs.sh --dumps db1
#
# Plain files     -> hosts/<host>/<path>
# Secrets         -> secrets/<host>/<path>.sops.json   (encrypted with sops + age)
# Command output  -> hosts/<host>/_state/<name>
#
# Read-only on the servers: nothing there is changed.
# Works with bash 3.2 (the default bash on macOS).

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd)
ONLY=""; WITH_DUMPS=0
for a in "$@"; do
  case "$a" in
    --dumps|--db) WITH_DUMPS=1 ;;
    -h|--help)    sed -n '2,15p' "$0"; exit 0 ;;
    -*)           echo "Unknown flag: $a"; exit 1 ;;
    *)            ONLY="$a" ;;
  esac
done

export SOPS_AGE_KEY_FILE="${SOPS_AGE_KEY_FILE:-$HOME/.config/sops/age/keys.txt}"

# One SSH connection per host: the password or key passphrase is asked once.
SSH_OPTS=(-o ControlMaster=auto -o "ControlPath=$HOME/.ssh/cm-%r@%h:%p"
          -o ControlPersist=120 -o ConnectTimeout=15)

red() { printf '\033[31m%s\033[0m\n' "$*"; }
yel() { printf '\033[33m%s\033[0m\n' "$*"; }
grn() { printf '\033[32m%s\033[0m\n' "$*"; }

# ---------- environment checks ----------
for t in ssh sops tar cmp; do
  command -v "$t" >/dev/null || { red "Missing '$t'. On macOS: brew install sops age"; exit 1; }
done
[ -f "$SOPS_AGE_KEY_FILE" ] || { red "No age key at $SOPS_AGE_KEY_FILE (see README, 'First-time setup')"; exit 1; }
if grep -q 'AGE_PUBLIC_KEY_HERE' .sops.yaml 2>/dev/null; then
  red "Put your age public key into .sops.yaml (see README)"; exit 1
fi
[ -f config/hosts.conf ] || { red "No config/hosts.conf"; exit 1; }

TMP=$(mktemp -d); chmod 700 "$TMP"
trap 'rm -rf "$TMP"' EXIT
WARN=0

# Fetch a remote file. Exit codes: 0 = ok, 3 = not on the server, other = SSH/transport error.
rcat() {
  ssh "${SSH_OPTS[@]}" "$1" "if [ -f '$2' ]; then cat -- '$2'; else exit 3; fi" </dev/null
}

# Re-encrypt a secret only if its content actually changed (sops output differs on every run).
store_secret() {   # $1 = plaintext temp file, $2 = destination .sops.json
  local plain="$1" dest="$2"
  if [ -f "$dest" ] && sops -d --input-type json --output-type binary "$dest" 2>/dev/null | cmp -s - "$plain"; then
    return 0
  fi
  mkdir -p "$(dirname "$dest")"
  if sops -e --input-type binary --output-type json "$plain" > "$dest.tmp"; then
    mv "$dest.tmp" "$dest"
  else
    rm -f "$dest.tmp"; red "  ! could not encrypt $dest"; WARN=1
  fi
}

# ---------- one host ----------
pull_host() {
  local name="$1" target="$2"
  local stage="$TMP/hosts/$name" seen="$TMP/seen-$name" err=0 rc
  mkdir -p "$stage/_state"; : > "$seen"

  echo; grn "== $name ($target)"
  if ! ssh "${SSH_OPTS[@]}" "$target" true </dev/null; then
    red "  ! no SSH access, skipping (existing backup left untouched)"; WARN=1; return
  fi

  local list
  for list in config/common.list "config/$name.list"; do
    [ -f "$list" ] || continue
    # read the list on fd 3, so ssh inside the loop cannot swallow its lines
    while read -r type arg rest <&3; do
      case "$type" in ''|\#*) continue ;; esac
      case "$type" in
        file)
          mkdir -p "$stage$(dirname "$arg")"
          rcat "$target" "$arg" > "$stage$arg" 2>/dev/null; rc=$?
          case $rc in
            0) echo "  file      $arg" ;;
            3) rm -f "$stage$arg"; yel "  -         $arg (not on server)" ;;
            *) rm -f "$stage$arg"; red "  ! error   $arg (rc=$rc)"; err=1 ;;
          esac ;;
        dir)
          mkdir -p "$stage$arg"
          if ! ssh "${SSH_OPTS[@]}" "$target" "[ -d '$arg' ]" </dev/null 2>/dev/null; then
            rm -rf "$stage$arg"; yel "  -         $arg/ (not on server)"
          elif ssh "${SSH_OPTS[@]}" "$target" "tar -C '$arg' -cf - ." </dev/null 2>/dev/null | tar -C "$stage$arg" -xf - 2>/dev/null; then
            echo "  dir       $arg"
          else
            red "  ! error   $arg/"; err=1
          fi ;;
        secret)
          local plain="$TMP/plain"
          rcat "$target" "$arg" > "$plain" 2>/dev/null; rc=$?
          case $rc in
            0) store_secret "$plain" "secrets/$name$arg.sops.json"
               echo "secrets/$name$arg.sops.json" >> "$seen"
               echo "  secret    $arg" ;;
            3) yel "  -         $arg (not on server)" ;;
            *) red "  ! error   $arg (rc=$rc)"; err=1
               [ -f "secrets/$name$arg.sops.json" ] && echo "secrets/$name$arg.sops.json" >> "$seen" ;;
          esac
          rm -f "$plain" ;;
        cmd)
          ssh "${SSH_OPTS[@]}" "$target" "$rest" > "$stage/_state/$arg" 2>&1 </dev/null || true
          echo "  cmd       $arg" ;;
        secretcmd)
          local dest="secrets/$name/_state/$arg.sops.json"
          if [ "$WITH_DUMPS" != 1 ]; then
            [ -f "$dest" ] && echo "$dest" >> "$seen"     # keep the previous dump
            echo "  skip      $arg (run with --dumps)"
            continue
          fi
          local plain="$TMP/plain"
          if ssh "${SSH_OPTS[@]}" "$target" "$rest" > "$plain" 2>/dev/null </dev/null; then
            store_secret "$plain" "$dest"; echo "$dest" >> "$seen"
            echo "  secretcmd $arg"
          else
            red "  ! command failed: $arg"; WARN=1
            [ -f "$dest" ] && echo "$dest" >> "$seen"
          fi
          rm -f "$plain" ;;
        *)
          yel "  ? unknown line type: $type" ;;
      esac
    done 3< "$list"
  done
  ssh "${SSH_OPTS[@]}" -O exit "$target" 2>/dev/null </dev/null || true

  if [ "$err" = 1 ]; then
    red "  ! transport errors on $name: previous backup kept as is, nothing replaced"
    WARN=1; return
  fi

  # Replace the mirror as a whole, so files deleted on the server disappear here too
  rm -rf "hosts/$name"; mkdir -p hosts; mv "$stage" "hosts/$name"

  # Secrets that no longer exist on the server
  if [ -d "secrets/$name" ]; then
    find "secrets/$name" -type f -name '*.sops.json' | while read -r f; do
      grep -qxF "$f" "$seen" || { rm -f "$f"; yel "  removed stale secret $f"; }
    done
    find "secrets/$name" -type d -empty -delete 2>/dev/null || true
  fi
}

# ---------- all hosts ----------
FOUND=0
while read -r name target <&4; do
  case "$name" in ''|\#*) continue ;; esac
  [ -n "$ONLY" ] && [ "$ONLY" != "$name" ] && continue
  FOUND=1
  pull_host "$name" "${target:-$name}"
done 4< config/hosts.conf
[ "$FOUND" = 1 ] || { red "No host '${ONLY}' in config/hosts.conf"; exit 1; }

# ---------- guard: anything secret-looking in the plaintext part? ----------
echo
LEAK=$(grep -rIilE \
  'BEGIN [A-Z ]*PRIVATE KEY|"privateKey"|AKIA[0-9A-Z]{16}|SSL_CERT|(password|passwd|secret|token|api_?key)[A-Z_]*["'"'"']?[[:space:]]*[:=][[:space:]]*["'"'"']?[^[:space:]"'"'"'$]{8,}' \
  hosts/ 2>/dev/null || true)
if [ -n "$LEAK" ]; then
  red "WARNING: these plaintext files look like they contain secrets. Mark them 'secret' in config/*.list:"
  echo "$LEAK" | sed 's/^/  /'
  WARN=1
fi

echo; git -C "$ROOT" status --short
echo
if [ "$WARN" = 1 ]; then yel "Done, with warnings (see above). Review before committing."
else grn "Done. Review with: git diff   then: git add -A && git commit"; fi
