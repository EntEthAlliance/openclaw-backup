#!/usr/bin/env bash
set -euo pipefail

# OpenClaw backup — runs from cron, commits and pushes ~/.openclaw changes
# Snapshots workspace/ (which has its own .git) into workspace-snapshot/
# No sudo, no auto-install, no magic. Fails loud if something is wrong.

OPENCLAW_DIR="${HOME}/.openclaw"
STATE_DIR="${HOME}/.openclaw/backup"
LOG="${STATE_DIR}/backup.log"
LOCKFILE="${STATE_DIR}/backup.lock"
SNAPSHOT_DIR="${OPENCLAW_DIR}/workspace-snapshot"
MAX_LOG_BYTES=1048576   # 1 MB
PUSH_TIMEOUT=120        # seconds

ts() { date -u '+%Y-%m-%dT%H:%M:%SZ'; }

log_error() { echo "$(ts) ERROR: $1" >> "$LOG"; }

mkdir -p "$STATE_DIR"

# --- Log rotation ---
if [ -f "$LOG" ]; then
  log_size=$(stat -c%s "$LOG" 2>/dev/null || stat -f%z "$LOG" 2>/dev/null || echo 0)
  if [ "$log_size" -gt "$MAX_LOG_BYTES" ]; then
    mv "$LOG" "$LOG.old"
  fi
fi

# --- Pre-flight ---
for cmd in git rsync; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    log_error "$cmd not in PATH"
    exit 1
  fi
done

# gitleaks is a soft dependency: warn but do not fail if absent
if command -v gitleaks >/dev/null 2>&1; then
  GITLEAKS_AVAILABLE=true
else
  GITLEAKS_AVAILABLE=false
  echo "$(ts) WARNING: gitleaks not installed — content-level secret scan skipped" >> "$LOG"
fi

if [ ! -d "$OPENCLAW_DIR/.git" ]; then
  log_error "$OPENCLAW_DIR is not a git repo — run setup.sh first"
  exit 1
fi

# --- PID lock ---
if [ -f "$LOCKFILE" ]; then
  old_pid=$(cat "$LOCKFILE" 2>/dev/null || echo "")
  if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
    echo "$(ts) SKIP: previous run (PID $old_pid) still active" >> "$LOG"
    exit 0
  fi
  rm -f "$LOCKFILE"
fi
echo "$$" > "$LOCKFILE"
trap 'rm -f "$LOCKFILE"; rm -rf "$SNAPSHOT_DIR"' EXIT

# --- Snapshot workspace (without its .git) ---
if [ ! -d "$OPENCLAW_DIR" ]; then
  log_error "$OPENCLAW_DIR disappeared after pre-flight check"
  exit 1
fi
cd "$OPENCLAW_DIR"

# Clean up stale index.lock from a previous crashed run
if [ -f .git/index.lock ]; then
  log_error "stale .git/index.lock found — removing"
  rm -f .git/index.lock
fi

# Clean up stale snapshot from a previous crashed run
rm -rf "$SNAPSHOT_DIR"

if [ -d workspace ]; then
  rsync -a --delete --exclude=.git workspace/ "$SNAPSHOT_DIR/"
fi

# --- Commit & push ---
if ! git add -A >> "$LOG" 2>&1; then
  log_error "git add failed"
  exit 1
fi

# --- Content-level secret scan ---
# Filename-based .gitignore cannot catch secrets pasted INTO file contents.
# gitleaks protect --staged inspects staged hunks and blocks the commit on
# any finding. Findings are redacted in the log.
if [ "$GITLEAKS_AVAILABLE" = true ] && ! git diff --cached --quiet; then
  if ! gitleaks protect --staged --redact --no-banner >> "$LOG" 2>&1; then
    log_error "gitleaks detected potential secrets in staged content — aborting"
    git reset >> "$LOG" 2>&1 || true
    exit 1
  fi
fi

if git diff --cached --quiet; then
  # Nothing new to stage — check if there are unpushed commits
  if git rev-parse --verify origin/main >/dev/null 2>&1; then
    # origin/main exists — compare
    if git log origin/main..HEAD --oneline 2>/dev/null | grep -q .; then
      echo "$(ts) Retrying push of previously committed changes..." >> "$LOG"
    else
      exit 0
    fi
  elif git log --oneline -1 >/dev/null 2>&1; then
    # origin/main doesn't exist but we have local commits — need to push
    echo "$(ts) Remote not yet initialized, pushing..." >> "$LOG"
  else
    exit 0
  fi
else
  git commit -m "backup $(ts)" >> "$LOG" 2>&1
fi

# Push with timeout to prevent hung cron jobs
if command -v timeout >/dev/null 2>&1; then
  if ! timeout "$PUSH_TIMEOUT" git push origin main >> "$LOG" 2>&1; then
    log_error "push failed or timed out after ${PUSH_TIMEOUT}s"
    exit 1
  fi
else
  if ! git push origin main >> "$LOG" 2>&1; then
    log_error "push failed"
    exit 1
  fi
fi

echo "$(ts) OK" >> "$LOG"
