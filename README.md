# OpenClaw Workspace Backup

Minimal, no-magic backup of `~/.openclaw/workspace` to a private GitHub repo via cron.

## Prerequisites

- `git`, `crontab`
- A private GitHub repo (create it yourself via github.com)

## SSH setup (deploy key)

Generate a dedicated key for backups (no passphrase — required for cron):

```bash
ssh-keygen -t ed25519 -f ~/.ssh/openclaw-backup -N "" -C "openclaw-backup"
```

Add it as a **deploy key** with write access in your repo settings:
`github.com → your repo → Settings → Deploy keys → Add deploy key`

Then configure SSH to use this key for your repo. Add to `~/.ssh/config`:

```
Host openclaw-backup
  HostName github.com
  User git
  IdentityFile ~/.ssh/openclaw-backup
  IdentitiesOnly yes
```

This scopes the key to one repo only — it has no access to anything else on your account.

## Usage

```bash
chmod +x setup.sh

./setup.sh openclaw-backup:username/openclaw-backup.git

# Custom frequency (every 30 min instead of default 60)
./setup.sh openclaw-backup:username/openclaw-backup.git 30
```

`setup.sh` will show a summary and ask for confirmation before doing anything.

## What's inside

| File                 | Purpose                                         |
|----------------------|-------------------------------------------------|
| `setup.sh`           | One-time provisioning: git init, remote, cron   |
| `backup.sh`          | Cron job: commit & push changes                 |
| `workspace.gitignore`| Template installed as `.gitignore` in workspace |

## Security notes

- `workspace.gitignore` blocks `*.env`, `*.key`, `*.pem`, `*.token`, SSH keys, databases, etc.
- No `sudo` anywhere — if a tool is missing, it fails and tells you
- No auto-install of system packages
- `setup.sh` shows what it will do and asks for confirmation
- `backup.sh` has a push timeout (120s) to prevent hung cron jobs
- PID-based lock prevents overlapping cron runs
- Uses SSH authentication — no tokens or credential helpers involved

## Restore

To restore the workspace on a new machine (or after a reinstall):

```bash
# 1. Clone the backup repo (using SSH host alias from ~/.ssh/config)
git clone openclaw-backup:username/openclaw-backup.git ~/.openclaw/workspace

# 2. Get the setup files (this repo, wherever you keep it)
#    Then re-run setup to reinstall cron — it will reuse the existing repo
./setup.sh openclaw-backup:username/openclaw-backup.git
```

To restore a specific version:

```bash
cd ~/.openclaw/workspace
git log --oneline          # find the commit you want
git checkout <commit> -- . # restore files from that commit
```

## Caveats

- **SQLite databases are excluded** (`.sqlite`, `.db`). Git cannot safely
  backup files that may be written mid-transaction. If OpenClaw uses SQLite
  for memory/state, consider a separate `sqlite3 .dump` backup strategy.
- **Logs are not excluded** (only `backup.log` itself is). If OpenClaw writes
  large log files to the workspace, add them to `.gitignore`.
- **To change backup frequency**, re-run `./setup.sh <url> <new-minutes>`.
  It will update the cron schedule automatically.

## Uninstall

```bash
# Remove cron job
crontab -l | grep -v 'openclaw/backup/backup.sh' | crontab -

# Remove backup scripts
rm -rf ~/.openclaw/backup

# Optionally delete the GitHub repo via github.com settings
```
