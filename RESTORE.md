# Restore runbook — template

Fill this in for your own hosts. The rule of thumb: if it is not written here, you will not remember it at 3 a.m.

Paths in the repo mirror paths on the server:
`hosts/web1/etc/nginx/nginx.conf` → `/etc/nginx/nginx.conf` on web1.

```bash
# a plain file
scp hosts/web1/etc/nginx/nginx.conf web1:/etc/nginx/nginx.conf

# a secret, straight to the server (no plaintext copy on your machine)
./scripts/decrypt.sh secrets/web1/opt/app/.env.sops.json | ssh web1 'cat > /opt/app/.env && chmod 600 /opt/app/.env'

# a database dump
./scripts/decrypt.sh secrets/db1/_state/db.sql.sops.json | ssh db1 'sudo -u postgres psql'
```

Always validate before restarting: `nginx -t`, `sshd -t`, `haproxy -c -f /etc/haproxy/haproxy.cfg`, `docker compose config`. Run the test and the restart as **separate** commands, so a failed test never leaves a service stopped.

---

## web1

1. Base: OS, users, SSH keys (`hosts/web1/etc/ssh/sshd_config.d/`), firewall (see `_state/ufw.txt` / `nft.txt`).
2. Packages: see `_state/packages.txt`.
3. Files: …
4. Secrets: …
5. Start and check: …

## db1

…

## If your laptop is gone

1. Install `git`, `sops`, `age`.
2. Restore the age key from your password manager to `~/.config/sops/age/keys.txt` (`chmod 600`).
3. Clone this repository with a new SSH key.
