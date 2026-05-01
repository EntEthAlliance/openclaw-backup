#!/usr/bin/env bash
set -euo pipefail

# OpenClaw backup setup — run once to provision backup infrastructure
# Prerequisites: git, rsync, crontab, SSH key added to GitHub

# ============================================================
# Config
# ============================================================
REMOTE_URL="${1:-}"
CRON_FREQUENCY="${2:-60}"  # minutes, default 60
OPENCLAW_DIR="${HOME}/.openclaw"
BACKUP_SCRIPT_DIR="${HOME}/.openclaw/backup"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# ============================================================
# Input validation
# ============================================================
if [ -z "$REMOTE_URL" ]; then
  echo "Usage: ./setup.sh <git-remote-url> [frequency-minutes]"
  echo ""
  echo "Examples:"
  echo "  ./setup.sh openclaw-backup:user/repo.git        # SSH host alias"
  echo "  ./setup.sh git@github.com:user/repo.git         # direct SSH"
  echo "  ./setup.sh openclaw-backup:user/repo.git 30     # every 30 min"
  exit 1
fi

if ! [[ "$CRON_FREQUENCY" =~ ^[0-9]+$ ]] || [ "$CRON_FREQUENCY" -lt 1 ]; then
  echo "ERROR: frequency must be a positive integer (minutes). Got: '$CRON_FREQUENCY'"
  exit 1
fi

# ============================================================
# Pre-flight checks
# ============================================================
echo "==> Checking prerequisites..."

for cmd in git rsync crontab; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: '$cmd' is not installed. Install it first."
    exit 1
  fi
done

# gitleaks is a soft dependency — warn and prompt rather than hard-fail,
# so the operator makes a conscious choice about content-level scanning.
if command -v gitleaks >/dev/null 2>&1; then
  GITLEAKS_AVAILABLE=true
  echo "    gitleaks:    $(gitleaks version 2>/dev/null | head -1 || echo present)"
else
  GITLEAKS_AVAILABLE=false
  echo ""
  echo "WARNING: 'gitleaks' is not installed."
  echo "  Without it, this tool can only block files NAMED like secrets"
  echo "  (*.key, *.env, *.token, credentials.json) — it cannot detect"
  echo "  API keys, tokens, or credentials pasted INTO file contents."
  echo ""
  echo "  Install:  brew install gitleaks   (macOS)"
  echo "            https://github.com/gitleaks/gitleaks/releases   (Linux)"
  echo ""
  read -rp "Continue setup without gitleaks? [y/N] " gl_confirm
  if [[ ! "$gl_confirm" =~ ^[Yy]$ ]]; then
    echo "Aborted. Install gitleaks and re-run."
    exit 1
  fi
fi

# Test SSH connectivity if using SSH remote
if [[ "$REMOTE_URL" == *:* ]] && [[ "$REMOTE_URL" != https://* ]]; then
  SSH_HOST="${REMOTE_URL%%:*}"
  ssh_output=$(ssh -T "$SSH_HOST" 2>&1 || true)
  if ! echo "$ssh_output" | grep -qi "successfully authenticated"; then
    echo "ERROR: SSH authentication to '$SSH_HOST' failed."
    echo "       Check your SSH key and ~/.ssh/config"
    exit 1
  fi
fi

echo "    Remote:      $REMOTE_URL"
echo "    Directory:   $OPENCLAW_DIR"
echo "    Frequency:   every ${CRON_FREQUENCY} min"
echo ""
read -rp "Proceed? [y/N] " confirm
if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
  echo "Aborted."
  exit 0
fi

# ============================================================
# 1. Initialize git in OpenClaw directory
# ============================================================
echo "==> Initializing backup repo..."

mkdir -p "$OPENCLAW_DIR"
if [ ! -d "$OPENCLAW_DIR" ]; then
  echo "ERROR: failed to create $OPENCLAW_DIR"
  exit 1
fi
cd "$OPENCLAW_DIR"

if [ ! -d .git ]; then
  git init -b main
fi

git config user.name "openclaw-backup-bot"
git config user.email "openclaw-backup-bot@noreply"

# Set remote
if git remote get-url origin >/dev/null 2>&1; then
  git remote set-url origin "$REMOTE_URL"
else
  git remote add origin "$REMOTE_URL"
fi

# ============================================================
# 2. Copy .gitignore
# ============================================================
echo "==> Installing .gitignore..."

GITIGNORE_TEMPLATE="$SCRIPT_DIR/workspace.gitignore"
if [ -f "$GITIGNORE_TEMPLATE" ]; then
  cp "$GITIGNORE_TEMPLATE" "$OPENCLAW_DIR/.gitignore"
  echo "    Copied workspace.gitignore → .gitignore"
else
  echo "    WARNING: workspace.gitignore not found next to setup.sh — create .gitignore manually!"
fi

# ============================================================
# 3. Install backup script
# ============================================================
echo "==> Installing backup script..."

mkdir -p "$BACKUP_SCRIPT_DIR"
if [ -f "$SCRIPT_DIR/backup.sh" ]; then
  cp "$SCRIPT_DIR/backup.sh" "$BACKUP_SCRIPT_DIR/backup.sh"
  chmod +x "$BACKUP_SCRIPT_DIR/backup.sh"
  echo "    Installed to $BACKUP_SCRIPT_DIR/backup.sh"
else
  echo "ERROR: backup.sh not found next to setup.sh"
  exit 1
fi

# ============================================================
# 4. Create initial workspace snapshot & commit
# ============================================================
echo "==> Initial commit..."

# Fetch remote state first (only if remote has a main branch)
if git ls-remote origin main 2>/dev/null | grep -q main; then
  echo "    Remote has existing commits, syncing..."
  git fetch origin main
  if ! git merge --ff-only origin/main; then
    echo "ERROR: cannot fast-forward merge remote. Resolve manually."
    exit 1
  fi
fi

# Snapshot workspace without .git
SNAPSHOT_DIR="${OPENCLAW_DIR}/workspace-snapshot"
rm -rf "$SNAPSHOT_DIR"
if [ -d workspace ]; then
  rsync -a --exclude=.git workspace/ "$SNAPSHOT_DIR/"
  echo "    Snapshotted workspace → workspace-snapshot"
fi

git add -A

# Content-level secret scan on the initial commit. Hard-fail here: the
# initial push seeds remote history, so a leak now is much harder to clean
# up later than aborting setup.
if [ "$GITLEAKS_AVAILABLE" = true ] && ! git diff --cached --quiet; then
  echo "    Scanning staged content with gitleaks..."
  if ! gitleaks protect --staged --redact --no-banner; then
    echo "ERROR: gitleaks detected potential secrets in staged content."
    echo "       Remove them from ~/.openclaw/ and re-run setup."
    git reset >/dev/null 2>&1 || true
    rm -rf "$SNAPSHOT_DIR"
    exit 1
  fi
fi

NEED_PUSH=false
if git diff --cached --quiet; then
  echo "    Nothing new to commit."
  if git rev-parse --verify origin/main >/dev/null 2>&1; then
    if git log origin/main..HEAD --oneline 2>/dev/null | grep -q .; then
      NEED_PUSH=true
    fi
  elif git log --oneline -1 >/dev/null 2>&1; then
    # origin/main doesn't exist but we have local commits
    NEED_PUSH=true
  fi
else
  git commit -m "initial backup"
  NEED_PUSH=true
fi

if [ "$NEED_PUSH" = true ]; then
  if ! git push -u origin main; then
    echo "ERROR: initial push failed. Fix the issue before cron is installed."
    rm -rf "$SNAPSHOT_DIR"
    exit 1
  fi
  echo "    Pushed to $REMOTE_URL"
else
  echo "    Already in sync with remote."
fi

rm -rf "$SNAPSHOT_DIR"

# ============================================================
# 5. Install cron job
# ============================================================
echo "==> Setting up cron..."

CRON_CMD="$BACKUP_SCRIPT_DIR/backup.sh"

# Build cron expression from minutes
if [ "$CRON_FREQUENCY" -le 59 ]; then
  CRON_EXPR="*/$CRON_FREQUENCY * * * *"
else
  hours=$(( CRON_FREQUENCY / 60 ))
  [ "$hours" -lt 1 ] && hours=1
  CRON_EXPR="0 */$hours * * *"
fi

CRON_LINE="$CRON_EXPR $CRON_CMD"

EXISTING_LINE=$(crontab -l 2>/dev/null | grep -F "$CRON_CMD" || true)
if [ -n "$EXISTING_LINE" ]; then
  if [ "$EXISTING_LINE" = "$CRON_LINE" ]; then
    echo "    Cron job already exists with correct schedule, skipping."
  else
    echo "    Updating cron schedule..."
    { crontab -l 2>/dev/null | { grep -vF "$CRON_CMD" || true; }; echo "$CRON_LINE"; } | crontab -
    echo "    Updated: $CRON_LINE"
  fi
else
  (crontab -l 2>/dev/null; echo "$CRON_LINE") | crontab -
  echo "    Installed: $CRON_LINE"
fi

# ============================================================
# Done
# ============================================================
echo ""
echo "Setup complete."
echo "  Remote:  $REMOTE_URL"
echo "  Cron:    $CRON_LINE"
echo "  Script:  $BACKUP_SCRIPT_DIR/backup.sh"
echo "  Log:     $BACKUP_SCRIPT_DIR/backup.log"
echo ""
echo "Test manually:  $CRON_CMD"
