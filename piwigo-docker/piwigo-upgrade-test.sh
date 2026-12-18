#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATA_DIR="${REPO_DIR}/piwigo-data"
BACKUPS_DIR="${DATA_DIR}/backups"
ORIG_BACKUP_DIR="${BACKUPS_DIR}/repo-orig"
SCRIPTS_DIR="${DATA_DIR}/scripts"
ENV_FILE="${REPO_DIR}/.env"
COMPOSE_FILE="${REPO_DIR}/compose.yaml"
DOCKERFILE="${REPO_DIR}/Dockerfile"

COMPOSE_CMD=()

log() {
  printf '[piwigo-upgrade-test] %s\n' "$*"
}

warn() {
  printf '[piwigo-upgrade-test] WARNING: %s\n' "$*" >&2
}

die() {
  printf '[piwigo-upgrade-test] ERROR: %s\n' "$*" >&2
  exit 1
}

usage() {
  cat <<'EOF'
Usage: ./piwigo-upgrade-test.sh <command> [options]

Adjusts the local piwigo-docker files, initializes Piwigo 14.5.0 with a production
database dump after container initialization, and helps test step-by-step upgrades
up to the latest Piwigo version.

Commands:
  adjust [options]
      Adjust Dockerfile, compose.yaml, .env, and ./piwigo-data/scripts/user.sh
      without building or starting containers.

  init --dump <file> [options]
      Adjust Docker scripts, build & start Piwigo 14.5.0 (default), wait for
      container & DB initialization to finish, and import the prod DB dump.

  import-db --dump <file> [--table-prefix <prefix>]
      (Re-)import a production SQL dump (.sql, .sql.gz, .bz2, .xz) into the
      running piwigo-db container after initialization.

  step <target-version> [--php <ver>] [--alpine <ver>] [--no-backup]
      Snapshot the current DB + Piwigo files, update to <target-version>
      (e.g. 15.7.0, 16.5.0, 17.0.0beta1), rebuild, and start the container so
      you can run /upgrade.php in your browser.

  status
      Show configured/installed Piwigo versions, DB status, and backups.

  restore <backup-name>
      Restore DB, Piwigo files, and .env from ./piwigo-data/backups/<backup-name>.

  restore-repo
      Restore original Dockerfile and compose.yaml from repo-orig backup.
  
  rebuild [--no-cache]
      Rebuild the piwigo image and recreate the piwigo container.

  kill
      Stop and remove containers started by this script (keeps volumes/data).

Options for adjust / init:
  --dump <path>           Path to prod SQL dump (.sql, .sql.gz, .gz, .bz2, .xz)
  --version <ver>         Starting Piwigo version (default: 14.5.0)
  --php <ver>             Alpine PHP package suffix, e.g. 82, 83, 84, 85
  --alpine <tag>          Alpine base image tag, e.g. 3.22, latest
  --table-prefix <prefix> DB table prefix (auto-detected from dump if omitted)
  --port <bind:port>      Host port mapping (default: 127.0.0.1:8080)
  --timezone <tz>         Timezone (default: host timezone or UTC)
  --db-password <pass>    Database password (default: generated random password)
  --files-path <path>     Host path for /var/www/html/piwigo (themes/plugins/local files)
  --scripts-path <path>   Host path for /usr/local/bin/scripts
  --gallery-path <path>   Host gallery path to mount under /var/www/html/piwigo/<basename>/
                          (repeat option or pass comma-separated values)
  --upload-path <path>    Host path for /var/www/html/piwigo/upload

Typical workflow:
  1. ./piwigo-upgrade-test.sh init --dump /path/to/prod_dump.sql.gz
  2. Verify Piwigo 14.5.0 works at http://127.0.0.1:8080/
  3. ./piwigo-upgrade-test.sh step 15.7.0
     -> Open http://127.0.0.1:8080/upgrade.php and test
  4. ./piwigo-upgrade-test.sh step 16.5.0
     -> Open http://127.0.0.1:8080/upgrade.php and test
  5. ./piwigo-upgrade-test.sh step 17.0.0beta1   (optional, if testing beta)
     -> Open http://127.0.0.1:8080/upgrade.php and test
EOF
}

detect_compose() {
  if docker compose version >/dev/null 2>&1; then
    COMPOSE_CMD=(docker compose -f "${COMPOSE_FILE}")
  elif command -v docker-compose >/dev/null 2>&1; then
    COMPOSE_CMD=(docker-compose -f "${COMPOSE_FILE}")
  else
    die "Neither 'docker compose' nor 'docker-compose' was found in PATH."
  fi
}

normalize_version() {
  local v="$1"
  if [[ "${v}" =~ ^[0-9]+\.[0-9]+$ ]]; then
    printf '%s.0\n' "${v}"
  else
    printf '%s\n' "${v}"
  fi
}

resolve_defaults_for_piwigo() {
  local pwg_ver="$1"
  local major="${pwg_ver%%.*}"

  case "${major}" in
    14)
      DEFAULT_PHP="82"
      DEFAULT_ALPINE="3.22"
      ;;
    15)
      DEFAULT_PHP="83"
      DEFAULT_ALPINE="3.22"
      ;;
    16)
      DEFAULT_PHP="84"
      DEFAULT_ALPINE="latest"
      ;;
    *)
      DEFAULT_PHP="85"
      DEFAULT_ALPINE="latest"
      ;;
  esac
}

stream_dump() {
  local dump_file="$1"
  case "${dump_file}" in
    *.sql.gz|*.gz)
      gzip -dc "${dump_file}"
      ;;
    *.sql.bz2|*.bz2)
      bzip2 -dc "${dump_file}"
      ;;
    *.sql.xz|*.xz)
      xz -dc "${dump_file}"
      ;;
    *)
      cat "${dump_file}"
      ;;
  esac
}

detect_dump_prefix() {
  local dump_file="$1"
  local detected=""
  # Look for `<prefix>config` table definition in the dump.
  detected="$(
    stream_dump "${dump_file}" \
      | grep -m1 -E 'CREATE TABLE (IF NOT EXISTS )?`[^`]+config`' \
      | sed -E 's/.*`([^`]+)config`.*/\1/' || true
  )"
  if [[ -n "${detected}" ]]; then
    printf '%s\n' "${detected}"
  else
    printf 'piwigo_\n'
  fi
}

detect_dump_charset() {
  local dump_file="$1"
  local prefix="$2"
  local table_line=""
  table_line="$(
    stream_dump "${dump_file}" \
      | awk -v tbl="\`${prefix}config\`" '
          index($0, "CREATE TABLE") && index($0, tbl) { cap=1 }
          cap { print; if (/;/) exit }
        ' || true
  )"
  if printf '%s' "${table_line}" | grep -qi 'utf8mb4'; then
    printf 'utf8mb4\n'
  else
    printf 'utf8\n'
  fi
}

read_env_var() {
  local key="$1"
  local default_val="${2:-}"
  if [[ -f "${ENV_FILE}" ]]; then
    local val
    val="$(grep -E "^${key}=" "${ENV_FILE}" | tail -n1 | cut -d'=' -f2- || true)"
    if [[ -n "${val}" ]]; then
      printf '%s\n' "${val}"
      return 0
    fi
  fi
  printf '%s\n' "${default_val}"
}

set_env_var() {
  local key="$1"
  local val="$2"
  touch "${ENV_FILE}"
  if grep -qE "^${key}=" "${ENV_FILE}"; then
    awk -v k="${key}" -v v="${val}" '
      BEGIN { FS="="; OFS="=" }
      $1 == k { print k, v; next }
      { print }
    ' "${ENV_FILE}" > "${ENV_FILE}.tmp"
    mv "${ENV_FILE}.tmp" "${ENV_FILE}"
  else
    printf '%s=%s\n' "${key}" "${val}" >> "${ENV_FILE}"
  fi
}

generate_password() {
  LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 24
  printf '\n'
}

detect_host_timezone() {
  if [[ -f /etc/timezone ]]; then
    head -n1 /etc/timezone | tr -d '[:space:]'
  elif [[ -L /etc/localtime ]]; then
    readlink -f /etc/localtime | sed 's|.*/zoneinfo/||'
  else
    printf 'UTC\n'
  fi
}

backup_orig_repo_files() {
  mkdir -p "${ORIG_BACKUP_DIR}"
  if [[ ! -f "${ORIG_BACKUP_DIR}/Dockerfile" ]]; then
    cp -a "${DOCKERFILE}" "${ORIG_BACKUP_DIR}/Dockerfile"
    log "Backed up original Dockerfile to ${ORIG_BACKUP_DIR}/Dockerfile"
  fi
  if [[ ! -f "${ORIG_BACKUP_DIR}/compose.yaml" ]]; then
    cp -a "${COMPOSE_FILE}" "${ORIG_BACKUP_DIR}/compose.yaml"
    log "Backed up original compose.yaml to ${ORIG_BACKUP_DIR}/compose.yaml"
  fi
}

adjust_dockerfile() {
  local tmp_file="${DOCKERFILE}.tmp"

  # Rebuild Dockerfile cleanly from the original if available, or current file,
  # ensuring ALPINE_VERSION arg, conditional opcache for PHP < 8.5, and curl -fsSL.
  local src_file="${DOCKERFILE}"
  if [[ -f "${ORIG_BACKUP_DIR}/Dockerfile" ]]; then
    src_file="${ORIG_BACKUP_DIR}/Dockerfile"
  fi

  awk '
    BEGIN { added_alpine=0; added_opcache=0; added_chmod_fix=0 }
    /^FROM docker\.io\/alpine:/ && !added_alpine {
      print "ARG ALPINE_VERSION=\"latest\""
      print "FROM docker.io/alpine:${ALPINE_VERSION}"
      added_alpine=1
      next
    }
    /imagemagick-pdf imagemagick-raw imagemagick-svg imagemagick-tiff imagemagick-webp/ {
      print
      if (!added_opcache) {
        print ""
        print "# Install opcache for PHP < 8.5 (built-in starting with PHP 8.5)"
        print "RUN if [ \"${PHP_VERSION}\" != \"85\" ]; then apk add --update --no-cache php${PHP_VERSION}-opcache; fi"
        added_opcache=1
      }
      next
    }
    /RUN curl -o \/tmp\/piwigo\.zip/ {
      sub(/curl -o/, "curl -fsSL -o")
      print
      next
    }
    /COPY --chmod=0755 \.\/config\/s6-rc\.d\/ \/etc\/s6-overlay\/s6-rc\.d\// {
      sub(/COPY --chmod=0755 /, "COPY ")
      print
      next
    }
    /COPY --chmod=0755 \.\/config\/init-script\.sh \/init-script\.sh/ {
      sub(/COPY --chmod=0755 /, "COPY ")
      print
      next
    }
    /RUN sed -i .*\/etc\/s6-overlay\/s6-rc\.d\/php-fpm\/run/ {
      if (!added_chmod_fix) {
        print "RUN chmod -R 0755 /etc/s6-overlay/s6-rc.d /init-script.sh"
        added_chmod_fix=1
      }
      print
      next
    }
    /libheif-plugins-all/ {
      gsub(/libheif-plugins-all/, "libheif")
      print
      next
    }
    { print }
  ' "${src_file}" > "${tmp_file}"

  mv "${tmp_file}" "${DOCKERFILE}"
  log "Adjusted ${DOCKERFILE}"
}

write_gallery_volume_mounts() {
  local gallery_paths_csv="$1"
  local path_entry trimmed base_name

  IFS=',' read -r -a path_entries <<< "${gallery_paths_csv}"
  for path_entry in "${path_entries[@]}"; do
    trimmed="$(printf '%s' "${path_entry}" | sed -E 's/^[[:space:]]+|[[:space:]]+$//g')"
    [[ -n "${trimmed}" ]] || continue
    base_name="$(basename "${trimmed}")"
    printf '      - %s:/var/www/html/piwigo/%s/\n' "${trimmed}" "${base_name}"
  done
}

adjust_compose() {
  local gallery_paths_csv
  gallery_paths_csv="$(read_env_var "PIWIGO_GALLERY_PATHS" "$(read_env_var "PIWIGO_GALLERIES_PATH" "${DATA_DIR}/piwigo/galleries")")"

  cat > "${COMPOSE_FILE}" <<'EOF'
networks:
  piwigo-network:
    external: false

services:
  piwigo:
    build:
      context: .
      dockerfile: Dockerfile
      args:
        ALPINE_VERSION: ${ALPINE_VERSION:-3.22}
        PHP_VERSION: ${PHP_VERSION:-82}
        PIWIGO_VERSION: ${PIWIGO_VERSION:-14.5.0}
    image: piwigo:latest
    restart: unless-stopped
    environment:
      - TZ=${timezone}
      - PIWIGO_UID=${PIWIGO_UID}
      - PIWIGO_GID=${PIWIGO_GID}
      - DB_HOST=piwigo-db
      - DB_NAME=piwigodb
      - DB_USER=piwigodb_user
      - DB_PASSWORD=${db_user_password}
      - DB_TABLE_PREFIX=${PIWIGO_TABLE_PREFIX:-piwigo_}
      - DB_CHARSET=${PIWIGO_DB_CHARSET:-utf8}
    networks:
      - piwigo-network
    ports:
      - ${piwigo_port}:80
    depends_on:
      - piwigo-db
    volumes:
      - ${PIWIGO_FILES_PATH:-./piwigo-data/piwigo}:/var/www/html/piwigo/
      - ${PIWIGO_SCRIPTS_PATH:-./piwigo-data/scripts}:/usr/local/bin/scripts/
EOF
  write_gallery_volume_mounts "${gallery_paths_csv}" >> "${COMPOSE_FILE}"
  cat >> "${COMPOSE_FILE}" <<'EOF'
      - ${PIWIGO_UPLOAD_PATH:-./piwigo-data/piwigo/upload}:/var/www/html/piwigo/upload/
  piwigo-db:
    image: docker.io/library/mariadb:lts
    restart: unless-stopped
    command: --max-allowed-packet=256M
    environment:
      - MARIADB_RANDOM_ROOT_PASSWORD=true
      - MARIADB_USER=piwigodb_user
      - MARIADB_DATABASE=piwigodb
      # Defined in .env
      - MARIADB_PASSWORD=${db_user_password}
      - TZ=${timezone}
    networks:
      - piwigo-network
    volumes:
      - ./piwigo-data/mysql:/var/lib/mysql
EOF
  log "Adjusted ${COMPOSE_FILE}"
}

write_user_script() {
  local scripts_host_path
  scripts_host_path="$(read_env_var "PIWIGO_SCRIPTS_PATH" "${SCRIPTS_DIR}")"
  mkdir -p "${scripts_host_path}"
  cat > "${scripts_host_path}/user.sh" <<'EOF'
#!/bin/ash
set -eu

# Runs at the end of /init-script.sh (after Piwigo files are copied/updated
# and permissions are applied). Ensures local/config/database.inc.php points
# to the Docker MariaDB service with the prod dump's table prefix.

DB_CFG="/var/www/html/piwigo/local/config/database.inc.php"
MARKER="Managed by piwigo-upgrade-test"

if [ -z "${DB_HOST:-}" ] || [ -z "${DB_NAME:-}" ] || [ -z "${DB_USER:-}" ] || [ -z "${DB_PASSWORD:-}" ]; then
  echo "[user.sh] DB_* environment variables not set; skipping database.inc.php generation."
  exit 0
fi

if [ -f "${DB_CFG}" ] && ! grep -q "${MARKER}" "${DB_CFG}"; then
  echo "[user.sh] Existing custom ${DB_CFG} detected; leaving untouched."
  exit 0
fi

mkdir -p "$(dirname "${DB_CFG}")"

"php${PHP_VERSION}" -r '
$content = "<?php\n"
  . "// " . "Managed by piwigo-upgrade-test" . "\n"
  . "\$conf[\x27dblayer\x27] = \x27mysqli\x27;\n"
  . "\$conf[\x27db_base\x27] = " . var_export(getenv("DB_NAME"), true) . ";\n"
  . "\$conf[\x27db_user\x27] = " . var_export(getenv("DB_USER"), true) . ";\n"
  . "\$conf[\x27db_password\x27] = " . var_export(getenv("DB_PASSWORD"), true) . ";\n"
  . "\$conf[\x27db_host\x27] = " . var_export(getenv("DB_HOST"), true) . ";\n\n"
  . "\$prefixeTable = " . var_export(getenv("DB_TABLE_PREFIX") ?: "piwigo_", true) . ";\n\n"
  . "define(\x27PHPWG_INSTALLED\x27, true);\n"
  . "define(\x27PWG_CHARSET\x27, \x27utf-8\x27);\n"
  . "define(\x27DB_CHARSET\x27, " . var_export(getenv("DB_CHARSET") ?: "utf8", true) . ");\n"
  . "define(\x27DB_COLLATE\x27, \x27\x27);\n"
  . "?>\n";
file_put_contents("/var/www/html/piwigo/local/config/database.inc.php", $content);
'

UID_VAL="${PIWIGO_UID:-1000}"
GID_VAL="${PIWIGO_GID:-1000}"
chown "${UID_VAL}:${GID_VAL}" "${DB_CFG}"
chmod 640 "${DB_CFG}"
setfacl -m u:nginx:rw "${DB_CFG}" 2>/dev/null || chmod 644 "${DB_CFG}"

echo "[user.sh] Configured ${DB_CFG} (host=${DB_HOST}, db=${DB_NAME}, prefix=${DB_TABLE_PREFIX:-piwigo_})."
EOF
  chmod 0755 "${scripts_host_path}/user.sh"
  log "Wrote post-init hook ${scripts_host_path}/user.sh"
}

wait_for_db() {
  local db_pass
  db_pass="$(read_env_var "db_user_password")"
  [[ -n "${db_pass}" ]] || die "db_user_password is not set in ${ENV_FILE}"

  log "Waiting for piwigo-db initialization to complete..."
  local i
  for i in $(seq 1 90); do
    if "${COMPOSE_CMD[@]}" exec -T -e "MYSQL_PWD=${db_pass}" piwigo-db \
        mariadb -u piwigodb_user -D piwigodb -e "SELECT 1;" >/dev/null 2>&1; then
      log "piwigo-db is ready."
      return 0
    fi
    sleep 2
  done
  die "Timed out waiting for piwigo-db to become ready."
}

wait_for_piwigo_init() {
  local expected_ver="$1"
  local files_path
  files_path="$(read_env_var "PIWIGO_FILES_PATH" "${DATA_DIR}/piwigo")"
  local constants_file="${files_path}/include/constants.php"
  local db_cfg_file="${files_path}/local/config/database.inc.php"

  log "Waiting for piwigo init-script.sh and user.sh to finish..."
  local i
  for i in $(seq 1 90); do
    if [[ -f "${constants_file}" && -f "${db_cfg_file}" ]]; then
      local current_ver
      current_ver="$(
        sed -nE "s/.*define\(['\"]PHPWG_VERSION['\"], *['\"]([^'\"]+)['\"]\).*/\1/p" "${constants_file}" | head -n1 || true
      )"
      if [[ "${current_ver}" == "${expected_ver}" ]]; then
        log "piwigo initialized version ${current_ver} with database.inc.php."
        return 0
      fi
    fi
    sleep 2
  done
  die "Timed out waiting for piwigo to initialize version ${expected_ver}. Check logs with: ${COMPOSE_CMD[*]} logs piwigo"
}

drop_all_db_tables() {
  local db_pass="$1"
  local drop_sql
  drop_sql="$(
    "${COMPOSE_CMD[@]}" exec -T -e "MYSQL_PWD=${db_pass}" piwigo-db \
      mariadb -N -B -u piwigodb_user -D piwigodb -e \
      "SELECT CONCAT('DROP ', IF(TABLE_TYPE='VIEW','VIEW','TABLE'), ' IF EXISTS \`', REPLACE(TABLE_NAME,'\`','\`\`'), '\`;') FROM information_schema.TABLES WHERE TABLE_SCHEMA='piwigodb';"
  )"
  if [[ -n "${drop_sql}" ]]; then
    log "Clearing existing tables/views in piwigodb before import..."
    {
      printf 'SET FOREIGN_KEY_CHECKS=0;\n'
      printf '%s\n' "${drop_sql}"
      printf 'SET FOREIGN_KEY_CHECKS=1;\n'
    } | "${COMPOSE_CMD[@]}" exec -T -e "MYSQL_PWD=${db_pass}" piwigo-db \
      mariadb -u piwigodb_user -D piwigodb
  fi
}

set_local_gallery_url() {
  local db_pass="$1"
  local prefix local_port local_url
  prefix="$(read_env_var "PIWIGO_TABLE_PREFIX" "piwigo_")"
  local_port="$(read_env_var "piwigo_port" "127.0.0.1:8080")"
  local_url="http://localhost:${local_port##*:}/"

  log "Setting gallery_url to local URL: ${local_url}"
  "${COMPOSE_CMD[@]}" exec -T -e "MYSQL_PWD=${db_pass}" piwigo-db \
    mariadb -u piwigodb_user -D piwigodb -e \
    "UPDATE \`${prefix}config\` SET value='${local_url}' WHERE param='gallery_url';"
}

sanitize_and_import_dump() {
  local dump_file="$1"
  local db_pass
  db_pass="$(read_env_var "db_user_password")"
  [[ -n "${db_pass}" ]] || die "db_user_password is not set in ${ENV_FILE}"
  [[ -f "${dump_file}" ]] || die "Dump file not found: ${dump_file}"

  drop_all_db_tables "${db_pass}"

  log "Importing ${dump_file} into piwigodb..."
  # Strip database-selection and replication/GTID directives so the dump loads
  # cleanly into 'piwigodb' as 'piwigodb_user', and rewrite DEFINERs.
  stream_dump "${dump_file}" \
    | sed -E \
        -e '/^(CREATE|DROP) DATABASE[[:space:]]/Id' \
        -e '/^USE[[:space:]]+`?[^` ;]+`?;[[:space:]]*$/Id' \
        -e '/^SET @MYSQLDUMP_TEMP_LOG_BIN[[:space:]]*=/d' \
        -e '/^SET @@SESSION\.SQL_LOG_BIN[[:space:]]*=/d' \
        -e '/^SET @@GLOBAL\.GTID_PURGED[[:space:]]*=/d' \
        -e "s/DEFINER=[\`'][^\`']+[\`']@[\`'][^\`']+[\`']/DEFINER=CURRENT_USER/g" \
    | "${COMPOSE_CMD[@]}" exec -T -e "MYSQL_PWD=${db_pass}" piwigo-db \
        mariadb -u piwigodb_user --default-character-set=utf8mb4 piwigodb

  set_local_gallery_url "${db_pass}"

  local prefix table_count db_ver
  prefix="$(read_env_var "PIWIGO_TABLE_PREFIX" "piwigo_")"
  table_count="$(
    "${COMPOSE_CMD[@]}" exec -T -e "MYSQL_PWD=${db_pass}" piwigo-db \
      mariadb -N -B -u piwigodb_user -D piwigodb -e \
      "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='piwigodb';"
  )"
  db_ver="$(
    "${COMPOSE_CMD[@]}" exec -T -e "MYSQL_PWD=${db_pass}" piwigo-db \
      mariadb -N -B -u piwigodb_user -D piwigodb -e \
      "SELECT value FROM \`${prefix}config\` WHERE param='piwigo_db_version' LIMIT 1;" 2>/dev/null || true
  )"
  log "Import complete: ${table_count} tables/views in piwigodb (piwigo_db_version=${db_ver:-unknown})."
}

snapshot_state() {
  local label="$1"
  local snap_dir="${BACKUPS_DIR}/${label}"
  local db_pass
  db_pass="$(read_env_var "db_user_password")"
  local files_path
  files_path="$(read_env_var "PIWIGO_FILES_PATH" "${DATA_DIR}/piwigo")"

  mkdir -p "${snap_dir}"
  log "Creating snapshot in ${snap_dir}..."

  if [[ -n "${db_pass}" ]] && "${COMPOSE_CMD[@]}" ps piwigo-db 2>/dev/null | grep -qi "up"; then
    "${COMPOSE_CMD[@]}" exec -T -e "MYSQL_PWD=${db_pass}" piwigo-db \
      mariadb-dump -u piwigodb_user --single-transaction --routines --triggers piwigodb \
      | gzip -c > "${snap_dir}/db.sql.gz"
  else
    warn "piwigo-db is not running; skipping DB dump in snapshot."
  fi

  if [[ -d "${files_path}" ]]; then
    tar -C "${files_path}" -czf "${snap_dir}/piwigo-files.tar.gz" .
  fi

  if [[ -f "${ENV_FILE}" ]]; then
    cp -a "${ENV_FILE}" "${snap_dir}/env.bak"
  fi
  log "Snapshot saved: ${label}"
}

cmd_adjust_or_init() {
  local mode="$1"
  shift

  local dump_file=""
  local pwg_version="14.5.0"
  local php_override=""
  local alpine_override=""
  local prefix_override=""
  local port_override=""
  local tz_override=""
  local db_pass_override=""
  local files_path_override=""
  local scripts_path_override=""
  local -a gallery_paths_override=()
  local upload_path_override=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dump)
        dump_file="${2:-}"
        shift 2
        ;;
      --version)
        pwg_version="${2:-}"
        shift 2
        ;;
      --php)
        php_override="${2:-}"
        shift 2
        ;;
      --alpine)
        alpine_override="${2:-}"
        shift 2
        ;;
      --table-prefix)
        prefix_override="${2:-}"
        shift 2
        ;;
      --port)
        port_override="${2:-}"
        shift 2
        ;;
      --timezone)
        tz_override="${2:-}"
        shift 2
        ;;
      --db-password)
        db_pass_override="${2:-}"
        shift 2
        ;;
      --files-path)
        files_path_override="${2:-}"
        shift 2
        ;;
      --scripts-path)
        scripts_path_override="${2:-}"
        shift 2
        ;;
      --gallery-path|--galleries-path)
        gallery_paths_override+=("${2:-}")
        shift 2
        ;;
      --upload-path)
        upload_path_override="${2:-}"
        shift 2
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "Unknown option: $1"
        ;;
    esac
  done

  if [[ "${mode}" == "init" && -z "${dump_file}" ]]; then
    die "init requires --dump <path/to/prod_dump.sql[.gz]>"
  fi

  if [[ -n "${dump_file}" ]]; then
    [[ -f "${dump_file}" ]] || die "Dump file not found: ${dump_file}"
    dump_file="$(cd "$(dirname "${dump_file}")" && pwd)/$(basename "${dump_file}")"
  fi

  pwg_version="$(normalize_version "${pwg_version}")"
  resolve_defaults_for_piwigo "${pwg_version}"

  local php_ver="${php_override:-${DEFAULT_PHP}}"
  local alpine_ver="${alpine_override:-${DEFAULT_ALPINE}}"

  local existing_port existing_pass existing_tz existing_uid existing_gid existing_prefix existing_charset
  local existing_files_path existing_scripts_path existing_gallery_paths existing_upload_path
  existing_port="$(read_env_var "piwigo_port" "127.0.0.1:8080")"
  existing_pass="$(read_env_var "db_user_password" "")"
  existing_tz="$(read_env_var "timezone" "$(detect_host_timezone)")"
  existing_uid="$(read_env_var "PIWIGO_UID" "$(id -u)")"
  existing_gid="$(read_env_var "PIWIGO_GID" "$(id -g)")"
  existing_prefix="$(read_env_var "PIWIGO_TABLE_PREFIX" "piwigo_")"
  existing_charset="$(read_env_var "PIWIGO_DB_CHARSET" "utf8")"
  existing_files_path="$(read_env_var "PIWIGO_FILES_PATH" "${DATA_DIR}/piwigo")"
  existing_scripts_path="$(read_env_var "PIWIGO_SCRIPTS_PATH" "${DATA_DIR}/scripts")"
  existing_gallery_paths="$(read_env_var "PIWIGO_GALLERY_PATHS" "$(read_env_var "PIWIGO_GALLERIES_PATH" "${DATA_DIR}/piwigo/galleries")")"
  existing_upload_path="$(read_env_var "PIWIGO_UPLOAD_PATH" "${DATA_DIR}/piwigo/upload")"

  local final_port="${port_override:-${existing_port}}"
  local final_pass="${db_pass_override:-${existing_pass}}"
  if [[ -z "${final_pass}" ]]; then
    final_pass="$(generate_password)"
  fi
  local final_tz="${tz_override:-${existing_tz}}"
  local final_files_path="${files_path_override:-${existing_files_path}}"
  local final_scripts_path="${scripts_path_override:-${existing_scripts_path}}"
  local final_gallery_paths="${existing_gallery_paths}"
  if [[ ${#gallery_paths_override[@]} -gt 0 ]]; then
    final_gallery_paths="$(IFS=,; printf '%s' "${gallery_paths_override[*]}")"
  fi
  local final_upload_path="${upload_path_override:-${existing_upload_path}}"

  local final_prefix="${prefix_override:-${existing_prefix}}"
  local final_charset="${existing_charset}"
  if [[ -n "${dump_file}" ]]; then
    if [[ -z "${prefix_override}" ]]; then
      final_prefix="$(detect_dump_prefix "${dump_file}")"
      log "Auto-detected table prefix from dump: ${final_prefix}"
    fi
    final_charset="$(detect_dump_charset "${dump_file}" "${final_prefix}")"
    log "Auto-detected DB charset from dump: ${final_charset}"
  fi

  backup_orig_repo_files
  adjust_dockerfile

  set_env_var "piwigo_port" "${final_port}"
  set_env_var "db_user_password" "${final_pass}"
  set_env_var "timezone" "${final_tz}"
  set_env_var "PIWIGO_UID" "${existing_uid}"
  set_env_var "PIWIGO_GID" "${existing_gid}"
  set_env_var "PIWIGO_VERSION" "${pwg_version}"
  set_env_var "PHP_VERSION" "${php_ver}"
  set_env_var "ALPINE_VERSION" "${alpine_ver}"
  set_env_var "PIWIGO_TABLE_PREFIX" "${final_prefix}"
  set_env_var "PIWIGO_DB_CHARSET" "${final_charset}"
  set_env_var "PIWIGO_FILES_PATH" "${final_files_path}"
  set_env_var "PIWIGO_SCRIPTS_PATH" "${final_scripts_path}"
  set_env_var "PIWIGO_GALLERY_PATHS" "${final_gallery_paths}"
  set_env_var "PIWIGO_GALLERIES_PATH" "${final_gallery_paths%%,*}"
  set_env_var "PIWIGO_UPLOAD_PATH" "${final_upload_path}"
  if [[ -n "${dump_file}" ]]; then
    set_env_var "PROD_DB_DUMP" "${dump_file}"
  fi
  log "Updated ${ENV_FILE} (PIWIGO_VERSION=${pwg_version}, PHP_VERSION=${php_ver}, ALPINE_VERSION=${alpine_ver})"

  adjust_compose
  write_user_script
  "${COMPOSE_CMD[@]}" config -q

  if [[ "${mode}" == "adjust" ]]; then
    log "Docker scripts adjusted. Start with: ${COMPOSE_CMD[*]} up -d --build"
    return 0
  fi

  log "Building piwigo (${pwg_version}, PHP ${php_ver}, Alpine ${alpine_ver})..."
  "${COMPOSE_CMD[@]}" build piwigo

  log "Starting containers..."
  "${COMPOSE_CMD[@]}" up -d

  wait_for_db
  wait_for_piwigo_init "${pwg_version}"

  sanitize_and_import_dump "${dump_file}"

  cat <<EOF

========================================================================
Piwigo ${pwg_version} is initialized with your production database dump!
URL: http://${final_port#0.0.0.0:}/   (or http://localhost:${final_port##*:}/)

Notes:
- If your production setup uses custom plugins, themes, or media, copy them
  into ${DATA_DIR}/piwigo/{plugins,themes,upload,galleries}/ as needed.
- gallery_url is automatically rewritten to http://localhost:${final_port##*:}/
  after each DB import to prevent HTTPS redirect issues in local testing.
- To test the next upgrade step (e.g. 15.7.0 -> 16.5.0 -> 17.0.0beta1):
    ./piwigo-upgrade-test.sh step 15.7.0
  Then open http://localhost:${final_port##*:}/upgrade.php in your browser.
========================================================================
EOF
}

cmd_import_db() {
  local dump_file=""
  local prefix_override=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dump)
        dump_file="${2:-}"
        shift 2
        ;;
      --table-prefix)
        prefix_override="${2:-}"
        shift 2
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "Unknown option: $1"
        ;;
    esac
  done

  if [[ -z "${dump_file}" ]]; then
    dump_file="$(read_env_var "PROD_DB_DUMP" "")"
  fi
  [[ -n "${dump_file}" ]] || die "No dump specified. Pass --dump <file>."
  [[ -f "${dump_file}" ]] || die "Dump file not found: ${dump_file}"

  if [[ -n "${prefix_override}" ]]; then
    set_env_var "PIWIGO_TABLE_PREFIX" "${prefix_override}"
  fi

  wait_for_db
  sanitize_and_import_dump "${dump_file}"
}

cmd_step() {
  [[ $# -ge 1 ]] || die "step requires <target-version>, e.g.: ./piwigo-upgrade-test.sh step 15.7.0"
  local target_ver
  target_ver="$(normalize_version "$1")"
  shift

  local php_override=""
  local alpine_override=""
  local do_backup=1

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --php)
        php_override="${2:-}"
        shift 2
        ;;
      --alpine)
        alpine_override="${2:-}"
        shift 2
        ;;
      --no-backup)
        do_backup=0
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "Unknown option: $1"
        ;;
    esac
  done

  [[ -f "${ENV_FILE}" ]] || die "${ENV_FILE} not found. Run 'init' first."

  local current_ver
  current_ver="$(read_env_var "PIWIGO_VERSION" "unknown")"

  if [[ "${do_backup}" -eq 1 ]]; then
    local stamp
    stamp="$(date +%Y%m%d-%H%M%S)"
    snapshot_state "pre-${target_ver}-from-${current_ver}-${stamp}"
  fi

  resolve_defaults_for_piwigo "${target_ver}"
  local php_ver="${php_override:-${DEFAULT_PHP}}"
  local alpine_ver="${alpine_override:-${DEFAULT_ALPINE}}"

  set_env_var "PIWIGO_VERSION" "${target_ver}"
  set_env_var "PHP_VERSION" "${php_ver}"
  set_env_var "ALPINE_VERSION" "${alpine_ver}"

  log "Stepping Piwigo from ${current_ver} -> ${target_ver} (PHP ${php_ver}, Alpine ${alpine_ver})..."
  "${COMPOSE_CMD[@]}" build piwigo
  "${COMPOSE_CMD[@]}" up -d

  wait_for_db
  wait_for_piwigo_init "${target_ver}"

  local final_port
  final_port="$(read_env_var "piwigo_port" "127.0.0.1:8080")"

  cat <<EOF

========================================================================
Piwigo files updated to ${target_ver}!
NEXT REQUIRED STEP:
  Open http://localhost:${final_port##*:}/upgrade.php in your browser
  (or log in as admin) to execute Piwigo's database migration for ${target_ver}.

Check status anytime with:
  ./piwigo-upgrade-test.sh status
If an upgrade step fails and you want to roll back:
  ./piwigo-upgrade-test.sh restore <backup-name>
========================================================================
EOF
}

cmd_restore() {
  [[ $# -ge 1 ]] || die "restore requires <backup-name>. Run './piwigo-upgrade-test.sh status' to list backups."
  local snap_name="$1"
  local snap_dir="${BACKUPS_DIR}/${snap_name}"
  if [[ -d "${snap_name}" ]]; then
    snap_dir="${snap_name}"
  fi
  [[ -d "${snap_dir}" ]] || die "Backup directory not found: ${snap_dir}"

  if [[ -f "${snap_dir}/env.bak" ]]; then
    cp -a "${snap_dir}/env.bak" "${ENV_FILE}"
    log "Restored .env from ${snap_dir}/env.bak"
  fi

  local target_ver
  target_ver="$(read_env_var "PIWIGO_VERSION" "14.5.0")"
  local files_path
  files_path="$(read_env_var "PIWIGO_FILES_PATH" "${DATA_DIR}/piwigo")"

  if [[ -f "${snap_dir}/piwigo-files.tar.gz" ]]; then
    log "Restoring Piwigo files from ${snap_dir}/piwigo-files.tar.gz..."
    rm -rf "${files_path}"
    mkdir -p "${files_path}"
    tar -C "${files_path}" -xzf "${snap_dir}/piwigo-files.tar.gz"
  fi

  log "Rebuilding & starting containers for ${target_ver}..."
  "${COMPOSE_CMD[@]}" build piwigo
  "${COMPOSE_CMD[@]}" up -d
  wait_for_db

  if [[ -f "${snap_dir}/db.sql.gz" ]]; then
    sanitize_and_import_dump "${snap_dir}/db.sql.gz"
  fi

  wait_for_piwigo_init "${target_ver}"
  log "Restore complete (${snap_name}, Piwigo ${target_ver})."
}

cmd_restore_repo() {
  [[ -d "${ORIG_BACKUP_DIR}" ]] || die "No original repo backup found in ${ORIG_BACKUP_DIR}"
  if [[ -f "${ORIG_BACKUP_DIR}/Dockerfile" ]]; then
    cp -a "${ORIG_BACKUP_DIR}/Dockerfile" "${DOCKERFILE}"
    log "Restored ${DOCKERFILE}"
  fi
  if [[ -f "${ORIG_BACKUP_DIR}/compose.yaml" ]]; then
    cp -a "${ORIG_BACKUP_DIR}/compose.yaml" "${COMPOSE_FILE}"
    log "Restored ${COMPOSE_FILE}"
  fi
}

cmd_rebuild() {
  local no_cache=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --no-cache)
        no_cache=1
        shift
        ;;
      -h|--help)
        cat <<'EOF'
Usage: ./piwigo-upgrade-test.sh rebuild [--no-cache]

Rebuilds the piwigo image and recreates only the piwigo container.
EOF
        return 0
        ;;
      *)
        die "Unknown option for rebuild: $1"
        ;;
    esac
  done

  if [[ "${no_cache}" -eq 1 ]]; then
    log "Rebuilding piwigo image without cache..."
    "${COMPOSE_CMD[@]}" build --no-cache piwigo
  else
    log "Rebuilding piwigo image..."
    "${COMPOSE_CMD[@]}" build piwigo
  fi

  log "Recreating piwigo container..."
  "${COMPOSE_CMD[@]}" up -d --force-recreate --no-deps piwigo
  log "Rebuild complete."
}

cmd_kill() {
  log "Stopping and removing compose containers..."
  "${COMPOSE_CMD[@]}" down --remove-orphans
  log "Containers removed. Volumes and data were kept."
}

cmd_status() {
  local env_ver php_ver alpine_ver prefix port
  env_ver="$(read_env_var "PIWIGO_VERSION" "not set")"
  php_ver="$(read_env_var "PHP_VERSION" "not set")"
  alpine_ver="$(read_env_var "ALPINE_VERSION" "not set")"
  prefix="$(read_env_var "PIWIGO_TABLE_PREFIX" "piwigo_")"
  port="$(read_env_var "piwigo_port" "not set")"

  local disk_ver="not installed"
  local files_path
  files_path="$(read_env_var "PIWIGO_FILES_PATH" "${DATA_DIR}/piwigo")"
  if [[ -f "${files_path}/include/constants.php" ]]; then
    disk_ver="$(
      sed -nE "s/.*define\(['\"]PHPWG_VERSION['\"], *['\"]([^'\"]+)['\"]\).*/\1/p" "${files_path}/include/constants.php" | head -n1 || true
    )"
  fi

  printf 'Configured (.env): PIWIGO_VERSION=%s, PHP_VERSION=%s, ALPINE_VERSION=%s, port=%s\n' \
    "${env_ver}" "${php_ver}" "${alpine_ver}" "${port}"
  printf 'On-disk files:     PHPWG_VERSION=%s\n' "${disk_ver}"

  local db_pass
  db_pass="$(read_env_var "db_user_password" "")"
  if [[ -n "${db_pass}" ]] && "${COMPOSE_CMD[@]}" ps piwigo-db 2>/dev/null | grep -qi "up"; then
    local db_ver table_count
    table_count="$(
      "${COMPOSE_CMD[@]}" exec -T -e "MYSQL_PWD=${db_pass}" piwigo-db \
        mariadb -N -B -u piwigodb_user -D piwigodb -e \
        "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='piwigodb';" 2>/dev/null || printf '?'
    )"
    db_ver="$(
      "${COMPOSE_CMD[@]}" exec -T -e "MYSQL_PWD=${db_pass}" piwigo-db \
        mariadb -N -B -u piwigodb_user -D piwigodb -e \
        "SELECT value FROM \`${prefix}config\` WHERE param='piwigo_db_version' LIMIT 1;" 2>/dev/null || printf 'unknown'
    )"
    printf 'Database:          tables=%s, piwigo_db_version=%s (prefix=%s)\n' "${table_count}" "${db_ver}" "${prefix}"
  else
    printf 'Database:          piwigo-db not running\n'
  fi

  printf '\nContainers:\n'
  "${COMPOSE_CMD[@]}" ps 2>/dev/null || true

  printf '\nBackups (%s):\n' "${BACKUPS_DIR}"
  if [[ -d "${BACKUPS_DIR}" ]]; then
    ls -1 "${BACKUPS_DIR}" | grep -v '^repo-orig$' || printf '  (none)\n'
  else
    printf '  (none)\n'
  fi
}

main() {
  if [[ $# -lt 1 ]]; then
    usage
    exit 1
  fi

  local cmd="$1"
  shift

  detect_compose

  case "${cmd}" in
    adjust)
      cmd_adjust_or_init "adjust" "$@"
      ;;
    init)
      cmd_adjust_or_init "init" "$@"
      ;;
    import-db)
      cmd_import_db "$@"
      ;;
    step)
      cmd_step "$@"
      ;;
    restore)
      cmd_restore "$@"
      ;;
    restore-repo)
      cmd_restore_repo
      ;;
    rebuild)
      cmd_rebuild "$@"
      ;;
    kill)
      cmd_kill
      ;;
    status)
      cmd_status
      ;;
    -h|--help|help)
      usage
      ;;
    *)
      die "Unknown command: ${cmd}. Run with --help for usage."
      ;;
  esac
}

main "$@"
