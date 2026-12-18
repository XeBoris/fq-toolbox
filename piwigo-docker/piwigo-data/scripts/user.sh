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
