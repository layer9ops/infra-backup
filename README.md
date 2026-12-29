# infra-backup

**Back up your servers' configuration to git, with secrets encrypted.**

One script pulls config files, command output and database dumps from your hosts over SSH into a git repository. Anything sensitive is encrypted with [sops](https://github.com/getsops/sops) + [age](https://github.com/FiloSottile/age) before it touches the disk. You get a full history of every change on your servers, and a way to rebuild any of them from scratch.

Made for the common case: a handful of VPS or bare-metal hosts, configured by hand over the years, with no configuration management in place.

---

## Why pull, not push

Configuration management (Ansible and friends) pushes the desired state from git to servers. That is the goal, but most small setups don't start there. They start with servers that were set up by hand.

This tool works the other way round. **The servers stay the source of truth, and git is an exact mirror of them:**

- nothing to adopt or rewrite: keep working the way you do;
- `git diff` after a pull shows what changed on a server since last time, which is invaluable when something "suddenly" broke;
- the mirror is a ready-made inventory for moving to Ansible later.

The script is **read-only on the servers**. It never writes or restarts anything there.

## How it works

```mermaid
flowchart LR
    L[config/*.list<br/>what to pull] --> P[pull-configs.sh]
    P -- "SSH, read-only" --> S1[(web1)] & S2[(db1)]
    P --> H["hosts/&lt;host&gt;/…<br/>plain files, command output"]
    P --> E["secrets/&lt;host&gt;/….sops.json<br/>encrypted with age"]
    P --> G{leak check}
    H & E --> R[(git repository)]
```

Each line of a list says what to fetch and how to store it:

```
file      /etc/nginx/nginx.conf          # plain
secret    /opt/app/.env                  # encrypted
dir       /etc/nginx/sites-available     # whole directory
cmd       ufw.txt  ufw status numbered   # command output
secretcmd db.sql   pg_dumpall            # encrypted output, only with --dumps
```

### Details that matter

- **No noise in diffs.** sops produces different ciphertext on every run, so a naive script would show every secret as changed every time. Here a secret is re-encrypted only when its decrypted content differs from what is stored.
- **Deletions are mirrored.** A file removed on the server disappears from the backup on the next pull, and so does a stale secret.
- **Transport errors never wipe a backup.** If SSH fails halfway through a host, that host's previous backup is kept untouched. The script tells "file does not exist" apart from "could not read it".
- **Leak check.** After every pull, plaintext files are scanned for things that look like secrets: private keys, `PASSWORD=…`, `token: …`, AWS keys. You are told which file to move to `secret`. It is a heuristic and will sometimes flag harmless lines, so read the warning.
- **Dumps are separate.** Database dumps change all the time (counters, timestamps), so `secretcmd` lines run only with `--dumps`. Day-to-day pulls stay clean, and a dump can be taken weekly.
- **One SSH connection per host** (ControlMaster), so a password or key passphrase is asked once, not per file.
- **Plain bash 3.2+**: runs on the stock macOS bash and on any Linux.

## First-time setup

```bash
# 1. Your own private copy: "Use this template" on GitHub → Private, or clone and change the remote.
git clone git@github.com:<you>/<your-private-repo>.git infra && cd infra

# 2. Tools
brew install sops age                      # or your package manager

# 3. An encryption key
mkdir -p ~/.config/sops/age
age-keygen -o ~/.config/sops/age/keys.txt
chmod 600 ~/.config/sops/age/keys.txt
```

Put the printed `Public key: age1…` into `.sops.yaml` in place of `AGE_PUBLIC_KEY_HERE`.

> **Back up `keys.txt` right now**, for example in a password manager. Without it, the encrypted part of the backup cannot be read by anyone, you included.

Then describe your hosts in `config/hosts.conf` and what to pull in `config/common.list` (all hosts) and `config/<host>.list`. The examples in `config/` show the format.

**The repository holding your backup must be private.** Secrets are encrypted, but file names, paths and plaintext configs still describe your infrastructure.

## Everyday use

```bash
./scripts/pull-configs.sh            # all hosts
./scripts/pull-configs.sh web1       # one host
./scripts/pull-configs.sh --dumps    # also database dumps
git diff                             # what changed on the servers
git add -A && git commit -m "web1: nginx tls settings" && git push
```

Other helpers:

```bash
./scripts/decrypt.sh secrets/web1/opt/app/.env.sops.json             # print a secret
./scripts/encrypt.sh ~/Downloads/export.json manual/export.json      # add a secret that lives outside a server
```

For restoring, see the template in [`RESTORE.md`](RESTORE.md).

## Testing

```bash
./test/run.sh
```

This is an end-to-end test without real servers. A stub `ssh` runs commands locally against a fake server directory. The test checks mirroring, encryption, no-noise re-runs, secret rotation, deletions, transport errors and the leak check. CI runs it on every push with real sops and age.

## Limitations

- Paths in lists must not contain single quotes.
- Secrets are encrypted per file. File names and paths are visible in the repository.
- Restoring is a manual, documented process (`RESTORE.md`), not a one-click deploy. Moving from this mirror to Ansible is the natural next step.

## License

MIT
