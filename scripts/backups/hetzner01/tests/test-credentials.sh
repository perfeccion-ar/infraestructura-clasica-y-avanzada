#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/bin"

# Extract functions without executing the production workflow.
for name in load_backup_environment dump_service_database; do
    awk -v name="$name" '
        $0 == name "() {" { copying = 1 }
        copying { print }
        copying && $0 == "}" { exit }
    ' "$script_dir/backup.sh" | sed 's|/snap/bin/lxc|lxc|g' >>"$scratch/functions.sh"
done
cp "$script_dir/backup-settings.sh" "$scratch/backup-settings.sh"
# shellcheck source=/dev/null
source "$scratch/backup-settings.sh"
# shellcheck source=/dev/null
source "$scratch/functions.sh"
type load_backup_environment >/dev/null
type dump_service_database >/dev/null

cat >"$scratch/bin/stat" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$FAKE_STAT"
EOF
cat >"$scratch/bin/lxc" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >>"$MOCK_ARGS"
[[ "${MOCK_FAIL:-0}" == 0 ]] || exit 42
[[ -z "${ALB05_DB_PASSWORD+x}" && -z "${SITE_EIM_DB_PASSWORD+x}" ]] || exit 1
if [[ "$2" == alb05 ]]; then
  [[ "$1" == exec && "$3" == --env && "$4" == MYSQL_PWD= && "$5" == -- && "$6" == mysqldump &&
     "$7" == --protocol=SOCKET && "$8" == --user=b4_alb05_backup && "$9" == --skip-password &&
     "${10}" == --no-tablespaces && "${11}" == "$EXPECTED_DATABASE" && "$#" == 11 ]] || exit 1
else
  [[ "$1" == exec && "$2" == j && "$3" == -- && "$4" == mysqldump &&
     "$5" == "$EXPECTED_DATABASE" && "$#" == 5 ]] || exit 1
fi
printf 'mock database dump\n'
EOF
chmod +x "$scratch/bin/"*
export PATH="$scratch/bin:$PATH" MOCK_ARGS="$scratch/arguments" FAKE_STAT='0:600'
cat >"$scratch/.env" <<'EOF'
BACKUP_DISK_UUID='1111-2222'
BACKUP_DISK_FSTYPE='ext4'
EOF
chmod 600 "$scratch/.env"

load_backup_environment "$scratch/.env"
validate_backup_disk_settings
export EXPECTED_DATABASE=camerica
dump_service_database alb05 camerica >"$scratch/output" 2>"$scratch/errors"
grep -Fxq 'mock database dump' "$scratch/output"
if grep -Fq 'synthetic secret' "$scratch/arguments" "$scratch/output" "$scratch/errors"; then
    echo 'A synthetic credential leaked into command arguments or output' >&2
    exit 1
fi
EXPECTED_DATABASE=cursos
export EXPECTED_DATABASE
dump_service_database alb05 cursos >"$scratch/output" 2>"$scratch/errors"
EXPECTED_DATABASE=joomlaeimbase
export EXPECTED_DATABASE
dump_service_database j joomlaeimbase >"$scratch/output" 2>"$scratch/errors"
export MOCK_FAIL=1
if dump_service_database alb05 camerica >"$scratch/output" 2>"$scratch/errors"; then
    echo 'Failed container command was accepted' >&2
    exit 1
fi
unset MOCK_FAIL

printf "BACKUP_DISK_UUID='1111-2222'\nBACKUP_DISK_FSTYPE='ext4'\n" >"$scratch/no-password.env"
if ! load_backup_environment "$scratch/no-password.env"; then
    echo 'A database password is still required' >&2
    exit 1
fi
printf "export ALB05_DB_PASSWORD='synthetic legacy'\nexport SITE_EIM_DB_PASSWORD='synthetic legacy'\n" >"$scratch/legacy.env"
load_backup_environment "$scratch/legacy.env"
if /bin/bash -c '[[ -v ALB05_DB_PASSWORD || -v SITE_EIM_DB_PASSWORD ]]'; then
    echo 'Legacy database credentials were exported to child processes' >&2
    exit 1
fi
EXPECTED_DATABASE=camerica
export EXPECTED_DATABASE
dump_service_database alb05 camerica >"$scratch/output" 2>"$scratch/errors"
if grep -Fq 'synthetic legacy' "$scratch/arguments" "$scratch/output" "$scratch/errors"; then
    echo 'Legacy credential leaked during socket backup' >&2
    exit 1
fi
printf "export ALB05_DB_PASSWORD='failed-load-secret'\nexport SITE_EIM_DB_PASSWORD='failed-load-secret'\nreturn 77\n" >"$scratch/failed-secret.env"
before=$(/usr/bin/sha256sum "$scratch/failed-secret.env")
if load_backup_environment "$scratch/failed-secret.env" >"$scratch/output" 2>"$scratch/errors"; then
    echo 'Failed secret-bearing .env was accepted' >&2
    exit 1
fi
if /bin/bash -c '[[ -v ALB05_DB_PASSWORD || -v SITE_EIM_DB_PASSWORD ]]'; then
    echo 'Legacy credential was exported after failed .env loading' >&2
    exit 1
fi
if grep -Fq 'failed-load-secret' "$scratch/output" "$scratch/errors"; then
    echo 'Legacy credential from failed .env appeared in output' >&2
    exit 1
fi
[[ "$before" == "$(/usr/bin/sha256sum "$scratch/failed-secret.env")" ]] || {
    echo 'Rejected .env changed' >&2; exit 1
}

FAKE_STAT='0:644'
export FAKE_STAT
if load_backup_environment "$scratch/.env" >"$scratch/output" 2>"$scratch/errors"; then
    echo 'Insecure .env permissions were accepted' >&2
    exit 1
fi
FAKE_STAT='1000:600'
export FAKE_STAT
if load_backup_environment "$scratch/.env" >"$scratch/output" 2>"$scratch/errors"; then
    echo 'Non-root .env ownership was accepted' >&2
    exit 1
fi
FAKE_STAT='0:600'
export FAKE_STAT
if load_backup_environment "$scratch/missing" >"$scratch/output" 2>"$scratch/errors"; then
    echo 'Missing .env was accepted' >&2
    exit 1
fi
ln -s "$scratch/.env" "$scratch/link"
if load_backup_environment "$scratch/link" >"$scratch/output" 2>"$scratch/errors"; then
    echo 'Symlinked .env was accepted' >&2
    exit 1
fi
printf 'return 77\n' >"$scratch/incomplete.env"
if load_backup_environment "$scratch/incomplete.env" >"$scratch/output" 2>"$scratch/errors"; then
    echo 'Failed .env was accepted' >&2
    exit 1
fi
if grep -Eq '^(ALB05|SITE_EIM)_DB_PASSWORD=' "$script_dir/env.example"; then
    echo 'A database password remains in the configuration example' >&2
    exit 1
fi
# Match the literal variable reference in the scripts.
# shellcheck disable=SC2016
if ! grep -Fq 'load_backup_environment "$SCRIPT_DIR/.env"' "$script_dir/backup.sh" ||
   ! grep -Fq 'load_backup_settings "$SCRIPT_DIR/.env"' "$script_dir/limpiar.sh"; then
    echo 'Scripts do not use the .env beside them' >&2
    exit 1
fi
grep -Fxq '.env' "$script_dir/.gitignore"
if grep -Eq "mysqldump .* -p['\"]?REDACTED" "$script_dir/backup.sh"; then
    echo 'Inline password placeholders remain in database commands' >&2
    exit 1
fi
echo 'Credential configuration and transport checks passed'
