#!/usr/bin/env bash
# Shared helpers for node-backup scripts. Sourced, not executed.

log() {
  echo "[$(date -Is)] $*"
}

require_file() {
  local f="$1"
  [[ -f "$f" ]] || { echo "Missing required file: $f" >&2; return 1; }
}

load_env() {
  local f=/etc/default/node-backup err
  require_file "$f"
  # Trial-source in a subshell first so a quoting mistake produces a clear
  # message instead of a bare "unbound variable".
  # shellcheck disable=SC1090
  if ! err="$( (set -u; source "$f") 2>&1 >/dev/null )"; then
    echo "ERROR: $f could not be read: $err" >&2
    echo "Hint: put values containing \$ \` \\ or \" (e.g. passwords) in 'single quotes'." >&2
    return 1
  fi
  # shellcheck disable=SC1090
  source "$f"
  # rclone reads RCLONE_<FLAG> variables as flags; an RCLONE_VERSION left over
  # from an older config becomes --version and makes every rclone call fail.
  # systemd exports it via EnvironmentFile, so unset it for child processes.
  if [[ -n "${RCLONE_VERSION+x}" ]]; then
    echo "WARNING: RCLONE_VERSION in $f is ignored (rclone would read it as --version)." >&2
    echo "         Re-run install.sh to rename it to NODE_BACKUP_RCLONE_VERSION." >&2
    unset RCLONE_VERSION
  fi
}

status_file_path() {
  echo "${STATUS_DIR:-/var/log/node-backup}/primary.status"
}

prune_status_file_path() {
  echo "${STATUS_DIR:-/var/log/node-backup}/prune.status"
}

# write_status <file> <STATE> <detail>
# Status file format: "<STATE> <ISO timestamp> <detail>"
# STATE is one of: OK, FAIL, RUNNING
write_status() {
  local f="$1" state="$2" detail="${3:-}"
  mkdir -p "$(dirname "$f")"
  echo "$state $(date -Is) $detail" > "${f}.tmp" && mv "${f}.tmp" "$f"
}

# Run restic with the repository settings from the env file.
# --retry-lock makes restic wait for a lock held by a concurrent job
# (e.g. a backup still running when the weekly prune starts) instead of
# failing immediately.
restic_cmd() {
  env \
    RESTIC_REPOSITORY="$RESTIC_REPOSITORY" \
    RESTIC_PASSWORD="$RESTIC_PASSWORD" \
    RESTIC_CACHE_DIR="${RESTIC_CACHE_DIR:-/var/cache/restic}" \
    RCLONE_CONFIG="$RCLONE_CONFIG" \
    restic --retry-lock "${BACKUP_RETRY_LOCK:-${RESTIC_RETRY_LOCK:-1h}}" "$@"
}

# Optional secondary repository (e.g. a second machine via sftp), kept as a
# copy of the primary with `restic copy`. Enabled when SECONDARY_REPOSITORY
# is set.
has_secondary() {
  [[ -n "${SECONDARY_REPOSITORY:-}" ]]
}

restic_secondary() {
  env \
    RESTIC_REPOSITORY="$SECONDARY_REPOSITORY" \
    RESTIC_PASSWORD="${SECONDARY_PASSWORD:-}" \
    RESTIC_CACHE_DIR="${RESTIC_CACHE_DIR:-/var/cache/restic}" \
    RCLONE_CONFIG="$RCLONE_CONFIG" \
    restic --retry-lock "${BACKUP_RETRY_LOCK:-${RESTIC_RETRY_LOCK:-1h}}" "$@"
}

# Runs restic against the SECONDARY repository with the PRIMARY as source
# (--from-repo), for `restic copy` and `restic init --copy-chunker-params`.
restic_secondary_from_primary() {
  env \
    RESTIC_FROM_REPOSITORY="$RESTIC_REPOSITORY" \
    RESTIC_FROM_PASSWORD="$RESTIC_PASSWORD" \
    RESTIC_REPOSITORY="$SECONDARY_REPOSITORY" \
    RESTIC_PASSWORD="${SECONDARY_PASSWORD:-}" \
    RESTIC_CACHE_DIR="${RESTIC_CACHE_DIR:-/var/cache/restic}" \
    RCLONE_CONFIG="$RCLONE_CONFIG" \
    restic --retry-lock "${BACKUP_RETRY_LOCK:-${RESTIC_RETRY_LOCK:-1h}}" "$@"
}

# run_logged <label> <command...>
# Runs a command with stderr captured; on failure the captured stderr is
# written to the log (indented) so the reason for the failure is visible.
# Stdout passes through untouched (so it can be piped).
run_logged() {
  local label="$1"; shift
  local errf rc
  errf="$(mktemp)"
  "$@" 2>"$errf"
  rc=$?
  if [[ $rc -ne 0 && -s "$errf" ]]; then
    log "$label: stderr:" >&2
    sed 's/^/    /' "$errf" | tail -n 20 >&2
  fi
  rm -f "$errf"
  return $rc
}
