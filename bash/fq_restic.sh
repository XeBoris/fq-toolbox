#!/usr/bin/env bash

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  set -euo pipefail
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FQ_RESTIC_CONFIG_FILE="${FQ_RESTIC_CONFIG_FILE:-${SCRIPT_DIR}/fq_restic_config.sh}"

is_sourced() {
  [[ "${BASH_SOURCE[0]}" != "$0" ]]
}

load_restic_defaults() {
  if [[ ! -f "${FQ_RESTIC_CONFIG_FILE}" ]]; then
    echo "[fq_restic] ERROR: Config file not found: ${FQ_RESTIC_CONFIG_FILE}" >&2
    echo "[fq_restic] Create it from example:" >&2
    echo "[fq_restic]   cp ${SCRIPT_DIR}/fq_restic_config.example.sh ${SCRIPT_DIR}/fq_restic_config.sh" >&2
    return 1
  fi

  # shellcheck source=/dev/null
  . "${FQ_RESTIC_CONFIG_FILE}"

  local required_vars=(
    DEFAULT_BACKUP_DISK_PATH
    DEFAULT_PHOTO_PATH
    DEFAULT_RESTIC_PASSWORD
    DEFAULT_BACKUP_ROOT_SUFFIX
  )
  local var_name
  for var_name in "${required_vars[@]}"; do
    if [[ -z "${!var_name:-}" ]]; then
      echo "[fq_restic] ERROR: Missing '${var_name}' in ${FQ_RESTIC_CONFIG_FILE}" >&2
      return 1
    fi
  done
}

usage() {
  cat <<'EOF'
Usage:
  source ./bash/fq_restic.sh <command> [options]

Commands:
  init                     Initialize local Restic environment variables
  init-repo                Initialize variables and run 'restic init'
  backup                   Run incremental backup (requires prior init)
  snapshots                List all snapshots in current repository
  snapshot                 Show one snapshot by ID (optional file listing)
  restore                  Restore full snapshot or selected folders

Options for init / init-repo:
  --year <YYYY>            Target repository year (required), e.g. 2026
  --password <value>       Restic password (default from config file)
  --backup-disk-path <p>   Mounted backup disk path (default from config file)
  --photo-path <p>         Mounted photo source path (default from config file)
  --backup-root <p>        Parent path containing year-specific Restic repos
                           (default: <backup-disk-path>/<DEFAULT_BACKUP_ROOT_SUFFIX>)

Options for backup:
  --source <path>          Source path to backup
                           (default: $PHOTO_PATH/$YEAR)

Options for snapshot:
  --id <snapshot-id>       Snapshot ID to inspect (required)
  --files                  Also list files in snapshot (restic ls)

Options for restore:
  --id <snapshot-id>       Snapshot ID to restore (required)
  --target <path>          Restore target directory (required)
  --path <abs-path>        Path from snapshot to restore (repeatable)
                           You can also pass comma-separated values.
  --subpath <rel-path>     Relative path under default source root ($PHOTO_PATH/$YEAR)
                           (repeatable, comma-separated supported)
  --source-root <path>     Source root used to expand --subpath
                           (default: $PHOTO_PATH/$YEAR)

General:
  --help                   Show this help

Examples:
  source ./bash/fq_restic.sh init --year 2026
  source ./bash/fq_restic.sh init-repo --year 2027
  source ./bash/fq_restic.sh backup
  source ./bash/fq_restic.sh snapshots
  source ./bash/fq_restic.sh snapshot --id <snapshot-id> --files
  source ./bash/fq_restic.sh restore --id <snapshot-id> --target /tmp/restore-all
EOF
}

print_summary() {
  cat <<EOF
[fq_restic] Environment configured
  YEAR=${YEAR}
  BACKUP_DISK_PATH=${BACKUP_DISK_PATH}
  PHOTO_PATH=${PHOTO_PATH}
  BACKUP_ROOT=${BACKUP_ROOT}
  RESTIC_REPOSITORY=${RESTIC_REPOSITORY}
  RESTIC_PASSWORD=${RESTIC_PASSWORD}
EOF
}

run_init() {
  load_restic_defaults || return 1

  local year=""
  local password="${DEFAULT_RESTIC_PASSWORD}"
  local backup_disk_path="${DEFAULT_BACKUP_DISK_PATH}"
  local photo_path="${DEFAULT_PHOTO_PATH}"
  local backup_root=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --year)
        year="${2:-}"
        shift 2
        ;;
      --password)
        password="${2:-}"
        shift 2
        ;;
      --backup-disk-path)
        backup_disk_path="${2:-}"
        shift 2
        ;;
      --photo-path)
        photo_path="${2:-}"
        shift 2
        ;;
      --backup-root)
        backup_root="${2:-}"
        shift 2
        ;;
      --help|-h)
        usage
        return 0
        ;;
      *)
        echo "[fq_restic] ERROR: Unknown option: $1" >&2
        return 1
        ;;
    esac
  done

  if [[ -z "${year}" ]]; then
    echo "[fq_restic] ERROR: --year is required (example: --year 2026)." >&2
    return 1
  fi
  if [[ ! "${year}" =~ ^[0-9]{4}$ ]]; then
    echo "[fq_restic] ERROR: --year must be four digits (got: ${year})." >&2
    return 1
  fi

  if [[ -z "${backup_root}" ]]; then
    backup_root="${backup_disk_path%/}/${DEFAULT_BACKUP_ROOT_SUFFIX}"
  fi

  if [[ ! -d "${backup_disk_path}" ]]; then
    echo "[fq_restic] ERROR: Backup disk path does not exist: ${backup_disk_path}" >&2
    return 1
  fi
  if [[ ! -d "${photo_path}" ]]; then
    echo "[fq_restic] ERROR: Photo source path does not exist: ${photo_path}" >&2
    return 1
  fi

  mkdir -p "${backup_root%/}/${year}"

  export YEAR="${year}"
  export BACKUP_DISK_PATH="${backup_disk_path}"
  export PHOTO_PATH="${photo_path}"
  export BACKUP_ROOT="${backup_root}"
  export RESTIC_PASSWORD="${password}"
  export RESTIC_REPOSITORY="${backup_root%/}/${year}"

  print_summary
}

run_init_repo() {
  run_init "$@" || return 1
  if ! command -v restic >/dev/null 2>&1; then
    echo "[fq_restic] ERROR: 'restic' not found in PATH." >&2
    return 1
  fi

  echo "[fq_restic] Running: restic init"
  restic init
}

run_backup() {
  local source_path=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --source)
        source_path="${2:-}"
        shift 2
        ;;
      --help|-h)
        usage
        return 0
        ;;
      *)
        echo "[fq_restic] ERROR: Unknown option for backup: $1" >&2
        return 1
        ;;
    esac
  done

  if ! command -v restic >/dev/null 2>&1; then
    echo "[fq_restic] ERROR: 'restic' not found in PATH." >&2
    return 1
  fi
  if [[ -z "${YEAR:-}" || -z "${RESTIC_REPOSITORY:-}" || -z "${RESTIC_PASSWORD:-}" || -z "${PHOTO_PATH:-}" ]]; then
    echo "[fq_restic] ERROR: Missing environment. Run: source ./bash/fq_restic.sh init --year <YYYY>" >&2
    return 1
  fi

  if [[ -z "${source_path}" ]]; then
    source_path="${PHOTO_PATH%/}/${YEAR}"
  fi
  if [[ ! -d "${source_path}" ]]; then
    echo "[fq_restic] ERROR: Backup source does not exist: ${source_path}" >&2
    return 1
  fi

  echo "[fq_restic] Running incremental backup of: ${source_path}"
  restic backup "${source_path}"
}

run_snapshots() {
  if [[ $# -gt 0 && ( "$1" == "--help" || "$1" == "-h" ) ]]; then
    usage
    return 0
  fi
  if [[ $# -gt 0 ]]; then
    echo "[fq_restic] ERROR: snapshots does not accept additional options." >&2
    return 1
  fi
  if ! command -v restic >/dev/null 2>&1; then
    echo "[fq_restic] ERROR: 'restic' not found in PATH." >&2
    return 1
  fi
  if [[ -z "${RESTIC_REPOSITORY:-}" || -z "${RESTIC_PASSWORD:-}" ]]; then
    echo "[fq_restic] ERROR: Missing environment. Run: source ./bash/fq_restic.sh init --year <YYYY>" >&2
    return 1
  fi

  restic snapshots
}

run_snapshot() {
  local snapshot_id=""
  local show_files=0

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --id)
        snapshot_id="${2:-}"
        shift 2
        ;;
      --files)
        show_files=1
        shift
        ;;
      --help|-h)
        usage
        return 0
        ;;
      *)
        echo "[fq_restic] ERROR: Unknown option for snapshot: $1" >&2
        return 1
        ;;
    esac
  done

  if [[ -z "${snapshot_id}" ]]; then
    echo "[fq_restic] ERROR: snapshot requires --id <snapshot-id>." >&2
    return 1
  fi
  if ! command -v restic >/dev/null 2>&1; then
    echo "[fq_restic] ERROR: 'restic' not found in PATH." >&2
    return 1
  fi
  if [[ -z "${RESTIC_REPOSITORY:-}" || -z "${RESTIC_PASSWORD:-}" ]]; then
    echo "[fq_restic] ERROR: Missing environment. Run: source ./bash/fq_restic.sh init --year <YYYY>" >&2
    return 1
  fi

  restic snapshots "${snapshot_id}"
  if [[ "${show_files}" -eq 1 ]]; then
    restic ls "${snapshot_id}"
  fi
}

append_csv_items() {
  local csv="$1"
  local -n out_arr="$2"
  local item
  IFS=',' read -r -a items <<< "${csv}"
  for item in "${items[@]}"; do
    item="$(printf '%s' "${item}" | sed -E 's/^[[:space:]]+|[[:space:]]+$//g')"
    [[ -n "${item}" ]] && out_arr+=("${item}")
  done
}

run_restore() {
  local snapshot_id=""
  local target_path=""
  local source_root=""
  local -a include_paths=()
  local -a subpaths=()
  local item

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --id)
        snapshot_id="${2:-}"
        shift 2
        ;;
      --target)
        target_path="${2:-}"
        shift 2
        ;;
      --path)
        append_csv_items "${2:-}" include_paths
        shift 2
        ;;
      --subpath)
        append_csv_items "${2:-}" subpaths
        shift 2
        ;;
      --source-root)
        source_root="${2:-}"
        shift 2
        ;;
      --help|-h)
        usage
        return 0
        ;;
      *)
        echo "[fq_restic] ERROR: Unknown option for restore: $1" >&2
        return 1
        ;;
    esac
  done

  if [[ -z "${snapshot_id}" || -z "${target_path}" ]]; then
    echo "[fq_restic] ERROR: restore requires --id <snapshot-id> and --target <path>." >&2
    return 1
  fi
  if ! command -v restic >/dev/null 2>&1; then
    echo "[fq_restic] ERROR: 'restic' not found in PATH." >&2
    return 1
  fi
  if [[ -z "${RESTIC_REPOSITORY:-}" || -z "${RESTIC_PASSWORD:-}" ]]; then
    echo "[fq_restic] ERROR: Missing environment. Run: source ./bash/fq_restic.sh init --year <YYYY>" >&2
    return 1
  fi

  if [[ ${#subpaths[@]} -gt 0 ]]; then
    if [[ -z "${source_root}" ]]; then
      if [[ -z "${PHOTO_PATH:-}" || -z "${YEAR:-}" ]]; then
        echo "[fq_restic] ERROR: --subpath requires PHOTO_PATH and YEAR, or set --source-root." >&2
        return 1
      fi
      source_root="${PHOTO_PATH%/}/${YEAR}"
    fi
    for item in "${subpaths[@]}"; do
      item="${item#/}"
      include_paths+=("${source_root%/}/${item}")
    done
  fi

  mkdir -p "${target_path}"

  local -a cmd=(restic restore "${snapshot_id}" --target "${target_path}")
  for item in "${include_paths[@]}"; do
    cmd+=(--include "${item}")
  done

  echo "[fq_restic] Running: ${cmd[*]}"
  "${cmd[@]}"
}

main() {
  local cmd="${1:-}"
  if [[ -z "${cmd}" || "${cmd}" == "--help" || "${cmd}" == "-h" ]]; then
    usage
    return 0
  fi
  shift || true

  case "${cmd}" in
    init)
      run_init "$@"
      ;;
    init-repo)
      run_init_repo "$@"
      ;;
    backup)
      run_backup "$@"
      ;;
    snapshots)
      run_snapshots "$@"
      ;;
    snapshot)
      run_snapshot "$@"
      ;;
    restore)
      run_restore "$@"
      ;;
    *)
      echo "[fq_restic] ERROR: Unknown command: ${cmd}" >&2
      usage
      return 1
      ;;
  esac
}

if is_sourced; then
  main "$@"
else
  echo "[fq_restic] WARNING: Run this script with 'source' so exports persist in your shell." >&2
  echo "[fq_restic] Example: source ./bash/fq_restic.sh init --year 2026" >&2
  main "$@"
fi
