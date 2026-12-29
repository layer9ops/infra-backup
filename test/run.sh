#!/usr/bin/env bash
# End-to-end test of pull-configs.sh without real servers.
# A stub "ssh" runs commands locally; the "server" files live in a temp directory.
# Uses real sops + age when installed (CI does this), otherwise a stand-in for sops.
set -uo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
FAILS=0
ok()   { printf '  \033[32mok\033[0m   %s\n' "$1"; }
fail() { printf '  \033[31mFAIL\033[0m %s\n' "$1"; FAILS=$((FAILS+1)); }
check() { if eval "$2"; then ok "$1"; else fail "$1"; fi; }

# ---- stub ssh ----
mkdir -p "$W/bin"
cat > "$W/bin/ssh" <<'EOF'
#!/usr/bin/env bash
args=("$@"); i=0
while [ $i -lt ${#args[@]} ]; do
  case "${args[$i]}" in -o) i=$((i+2));; -O) exit 0;; -*) i=$((i+1));; *) break;; esac
done
i=$((i+1)); cmd="${args[*]:$i}"
[ "$cmd" = "true" ] && exit 0
if [ -n "${FAIL_PATH:-}" ] && [[ $cmd == *"$FAIL_PATH"* ]]; then exit 255; fi
exec bash -c "$cmd"
EOF
chmod +x "$W/bin/ssh"

# ---- sops: real or stand-in ----
if command -v sops >/dev/null && command -v age-keygen >/dev/null; then
  age-keygen -o "$W/key.txt" 2>/dev/null
  PUB=$(grep -o 'age1[a-z0-9]*' "$W/key.txt" | head -1)
  echo "  (using real sops $(sops --version 2>/dev/null | head -1 | awk '{print $2}') + age)"
else
  echo "  (sops not installed: using a base64 stand-in)"
  touch "$W/key.txt"; PUB=age1standin
  cat > "$W/bin/sops" <<'EOF'
#!/usr/bin/env bash
mode=""; f=""
for a in "$@"; do case "$a" in -e) mode=e;; -d) mode=d;; --*|binary|json) ;; *) f=$a;; esac; done
if [ "$mode" = e ]; then printf '{"data":"ENC[%s]","sops":{}}\n' "$(base64 < "$f" | tr -d '\n')"
else sed -E 's/.*"data":"ENC\[([^]]*)\]".*/\1/' "$f" | base64 -d; fi
EOF
  chmod +x "$W/bin/sops"
fi
export PATH="$W/bin:$PATH" SOPS_AGE_KEY_FILE="$W/key.txt"

# ---- repo copy and a fake server ----
cp -R "$REPO" "$W/repo"; cd "$W/repo" || exit 1
rm -rf .git hosts/* secrets/*; git init -q . && git config user.email t@t && git config user.name t
sed -i.bak "s/AGE_PUBLIC_KEY_HERE/$PUB/" .sops.yaml && rm -f .sops.yaml.bak
S="$W/server"; mkdir -p "$S/etc/app/conf.d"
echo "listen 80;"        > "$S/etc/app/app.conf"
echo "include x;"        > "$S/etc/app/conf.d/a.conf"
echo "DB_PASSWORD=hunter2-very-secret" > "$S/etc/app/.env"
echo "admin_password = SuperSecret123" > "$S/etc/app/leaky.conf"
echo "web1 web1" > config/hosts.conf
: > config/common.list
cat > config/web1.list <<EOF
file      $S/etc/app/app.conf
dir       $S/etc/app/conf.d
secret    $S/etc/app/.env
file      $S/etc/app/missing.conf
cmd       hello.txt echo hello
secretcmd dump.sql  echo "row1"
EOF

echo "== first pull"
./scripts/pull-configs.sh > "$W/out1.txt" 2>&1
check "plain file mirrored"          "[ -f hosts/web1$S/etc/app/app.conf ]"
check "directory mirrored"           "[ -f hosts/web1$S/etc/app/conf.d/a.conf ]"
check "missing file reported"        "grep -q 'not on server' '$W/out1.txt'"
check "command output saved"         "grep -q hello hosts/web1/_state/hello.txt"
check "secret stored encrypted"      "[ -f secrets/web1$S/etc/app/.env.sops.json ]"
check "no plaintext secret in repo"  "! grep -rq 'hunter2' hosts secrets"
check "secret decrypts to original"  "./scripts/decrypt.sh secrets/web1$S/etc/app/.env.sops.json | grep -q hunter2-very-secret"
check "secretcmd skipped by default" "grep -q 'skip.*dump.sql' '$W/out1.txt' && [ ! -e secrets/web1/_state/dump.sql.sops.json ]"
check "no leak warning"              "! grep -q WARNING '$W/out1.txt'"
git add -A && git commit -qm first

echo "== second pull, nothing changed"
./scripts/pull-configs.sh > /dev/null 2>&1
check "no changes in git"            "[ -z \"\$(git status --porcelain)\" ]"

echo "== --dumps"
./scripts/pull-configs.sh --dumps > /dev/null 2>&1
check "dump stored encrypted"        "./scripts/decrypt.sh secrets/web1/_state/dump.sql.sops.json | grep -q row1"
git add -A && git commit -qm dumps
./scripts/pull-configs.sh > /dev/null 2>&1
check "dump kept when not re-run"    "[ -f secrets/web1/_state/dump.sql.sops.json ] && [ -z \"\$(git status --porcelain)\" ]"

echo "== secret changes on the server"
echo "DB_PASSWORD=rotated-secret-2" > "$S/etc/app/.env"
./scripts/pull-configs.sh > /dev/null 2>&1
check "only that secret changed"     "[ \"\$(git status --porcelain)\" = ' M secrets/web1$S/etc/app/.env.sops.json' ]"
git add -A && git commit -qm rotate

echo "== file deleted on the server"
rm "$S/etc/app/conf.d/a.conf"
./scripts/pull-configs.sh > /dev/null 2>&1
check "deleted file removed"         "[ ! -e hosts/web1$S/etc/app/conf.d/a.conf ]"
git add -A && git commit -qm del

echo "== transport error mid-run"
FAIL_PATH=app.conf ./scripts/pull-configs.sh > "$W/out2.txt" 2>&1
check "error reported"               "grep -q 'transport errors' '$W/out2.txt'"
check "previous backup kept"         "[ -f hosts/web1$S/etc/app/app.conf ] && [ -z \"\$(git status --porcelain)\" ]"

echo "== secret in a plaintext file"
echo "file      $S/etc/app/leaky.conf" >> config/web1.list
./scripts/pull-configs.sh > "$W/out3.txt" 2>&1
check "leak warning shown"           "grep -q 'leaky.conf' '$W/out3.txt' && grep -q WARNING '$W/out3.txt'"

echo
if [ "$FAILS" = 0 ]; then printf '\033[32mall checks passed\033[0m\n'; else printf '\033[31m%s check(s) failed\033[0m\n' "$FAILS"; exit 1; fi
