#!/usr/bin/env bash
# prune.sh — weekly repository maintenance: prune, then integrity check.
# Runs for the primary repository and, if configured, the secondary one.
#
# restic forget (run daily in backup.sh) marks old snapshots as unreferenced.
# restic prune (this script) repacks pack files and removes data that no
# snapshot refers to. restic check then verifies the repository structure and
# reads back a random subset of the actual data, so silent corruption on the
# storage backend is detected long before you need to restore.
#
# Status is pessimistic: RUNNING at start, OK only when every step succeeded.
set -euo pipefail

# shellcheck disable=SC1091
source /usr/local/lib/node-backup/lib.sh
load_env

PRUNE_STATUS_FILE="$(prune_status_file_path)"
write_status "$PRUNE_STATUS_FILE" RUNNING "started"

# CHECK_READ_DATA_SUBSET: e.g. "5%" reads a random 5% of all pack data each
# week. Empty = structural check only (no data download).
CHECK_ARGS=(--with-cache)
if [[ -n "${CHECK_READ_DATA_SUBSET:-}" ]]; then
  CHECK_ARGS+=(--read-data-subset="$CHECK_READ_DATA_SUBSET")
fi

problems=()

# maintain <label> <restic-function>
maintain() {
  local label="$1" fn="$2" rc
  log "[$label] Starting restic prune"
  set +e
  "$fn" prune
  rc=$?
  set -e
  if [[ $rc -ne 0 ]]; then
    problems+=("$label: restic prune failed (rc=$rc)")
    log "ERROR: [$label] restic prune failed (rc=$rc)"
    return
  fi

  log "[$label] Starting restic check ${CHECK_ARGS[*]}"
  set +e
  "$fn" check "${CHECK_ARGS[@]}"
  rc=$?
  set -e
  if [[ $rc -ne 0 ]]; then
    problems+=("$label: restic check failed (rc=$rc) — repository may be damaged")
    log "ERROR: [$label] restic check failed (rc=$rc)"
    return
  fi
  log "[$label] maintenance OK"
}

maintain primary restic_cmd
if has_secondary; then
  maintain secondary restic_secondary
fi

if [[ ${#problems[@]} -gt 0 ]]; then
  detail="$(IFS=';'; echo "${problems[*]}")"
  write_status "$PRUNE_STATUS_FILE" FAIL "$detail"
  log "Repository maintenance finished with problems: $detail"
  exit 1
fi

write_status "$PRUNE_STATUS_FILE" OK "prune+check OK"
log "Repository maintenance complete"
