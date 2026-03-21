# OpenClaw Backup

Minimal, no-magic backup of `~/.openclaw/` to a private GitHub repo via cron.

## Prerequisites

- `git`, `crontab`
- A private GitHub repo for your backups (create it via github.com)

## SSH setup (deploy key)

Generate a dedicated key (no passphrase — required for cron):

```bash
ssh-keygen -t ed25519 -f ~/.ssh/openclaw-backup -N "" -C "openclaw-backup"
```

Add it as a **deploy key** with write access in your backup repo settings:
`github.com → your backup repo → Settings → Deploy keys → Add deploy key`

Configure SSH to use this key. Add to `~/.ssh/config`:

```
Host openclaw-backup
  HostName github.com
  User git
  IdentityFile ~/.ssh/openclaw-backup
  IdentitiesOnly yes
```

This scopes the key to one repo only — it has no access to anything else on your account.

## Setup

```bash
# Clone this tool repo (anywhere you like)
git clone https://github.com/AlexeyKrasnoperov/openclaw-backup.git ~/openclaw-backup
cd ~/openclaw-backup

chmod +x setup.sh
./setup.sh openclaw-backup:username/my-openclaw-data.git

# Custom frequency (every 30 min instead of default 60)
./setup.sh openclaw-backup:username/my-openclaw-data.git 30
```

`setup.sh` will show a summary and ask for confirmation before doing anything.

## What's inside

| File                 | Purpose                                              |
|----------------------|------------------------------------------------------|
| `setup.sh`           | One-time provisioning: git init, remote, cron        |
| `backup.sh`          | Cron job: commit & push changes                      |
| `workspace.gitignore`| Template installed as `.gitignore` in `~/.openclaw/` |

## Security notes

- `workspace.gitignore` blocks `*.env`, `*.key`, `*.pem`, `*.token`, SSH keys, databases, logs, etc.
- No `sudo` anywhere — if a tool is missing, it fails and tells you
- No auto-install of system packages
- `setup.sh` shows what it will do and asks for confirmation
- `backup.sh` has a push timeout (120s) to prevent hung cron jobs
- PID-based lock prevents overlapping cron runs
- Uses SSH authentication — no tokens or credential helpers involved

## Restore

### Clean machine (`~/.openclaw` doesn't exist yet)

```bash
git clone openclaw-backup:username/my-openclaw-data.git ~/.openclaw

# Re-run setup to reinstall cron (it will reuse the existing repo)
cd ~/openclaw-backup
./setup.sh openclaw-backup:username/my-openclaw-data.git
```

### Existing OpenClaw install (`~/.openclaw` already exists)

```bash
cd ~/.openclaw
git init
git remote add origin openclaw-backup:username/my-openclaw-data.git
git fetch origin main
git checkout origin/main -- .

# Re-run setup to reinstall cron
cd ~/openclaw-backup
./setup.sh openclaw-backup:username/my-openclaw-data.git
```

### Restore a specific version

```bash
cd ~/.openclaw
git log --oneline          # find the commit you want
git checkout <commit> -- . # restore files from that commit
```

## Caveats

- **SQLite databases are excluded** (`.sqlite`, `.db`). Git cannot safely
  backup files that may be written mid-transaction. If OpenClaw uses SQLite
  for memory/state, consider a separate `sqlite3 .dump` backup strategy.
- **All log files are excluded** (`*.log`). If OpenClaw stores important data
  in `.log` files (unlikely), remove the pattern from `.gitignore`.
- **To change backup frequency**, re-run `./setup.sh <url> <new-minutes>`.
  It will update the cron schedule automatically.

## Uninstall

```bash
# Remove cron job
crontab -l | grep -v 'openclaw/backup/backup.sh' | crontab -

# Remove backup scripts
rm -rf ~/.openclaw/backup

# Optionally delete the backup repo via github.com settings
```
