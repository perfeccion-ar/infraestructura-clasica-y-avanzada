#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/bin"

# Extract functions without executing the production workflow.
for name in load_backup_environment dump_password_database; do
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
type dump_password_database >/dev/null

cat >"$scratch/bin/stat" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$FAKE_STAT"
EOF
cat >"$scratch/bin/lxc" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >>"$MOCK_ARGS"
[[ "${MOCK_FAIL:-0}" == 0 ]] || exit 42
[[ "$1" == exec && "$3" == -- ]] || exit 1
shift 3
exec "$@"
EOF
cat >"$scratch/bin/mysqldump" <<'EOF'
#!/usr/bin/env bash
[[ "$MYSQL_PWD" == "$EXPECTED_PASSWORD" ]] || exit 1
[[ "$1" == -u && "$2" == root && "$3" == "$EXPECTED_DATABASE" ]] || exit 1
printf 'mock database dump\n'
EOF
chmod +x "$scratch/bin/"*
export PATH="$scratch/bin:$PATH" MOCK_ARGS="$scratch/arguments" FAKE_STAT='0:600'
cat >"$scratch/.env" <<'EOF'
ALB05_DB_PASSWORD=$'synthetic secret\nwith newline'
SITE_EIM_DB_PASSWORD='synthetic site secret'
EOF
chmod 600 "$scratch/.env"

load_backup_environment "$scratch/.env"
[[ "$ALB05_DB_PASSWORD" == $'synthetic secret\nwith newline' ]]
[[ "$SITE_EIM_DB_PASSWORD" == 'synthetic site secret' ]]
export EXPECTED_PASSWORD="$ALB05_DB_PASSWORD" EXPECTED_DATABASE=camerica
dump_password_database alb05 "$ALB05_DB_PASSWORD" camerica >"$scratch/output" 2>"$scratch/errors"
grep -Fxq 'mock database dump' "$scratch/output"
if grep -Fq 'synthetic secret' "$scratch/arguments" "$scratch/output" "$scratch/errors"; then
    echo 'The alb05 password leaked into command arguments or output' >&2
    exit 1
fi
EXPECTED_DATABASE=cursos
export EXPECTED_DATABASE
dump_password_database alb05 "$ALB05_DB_PASSWORD" cursos >"$scratch/output" 2>"$scratch/errors"
EXPECTED_PASSWORD="$SITE_EIM_DB_PASSWORD" EXPECTED_DATABASE=wordpress-eim
export EXPECTED_PASSWORD EXPECTED_DATABASE
dump_password_database site-eim "$SITE_EIM_DB_PASSWORD" wordpress-eim >"$scratch/output" 2>"$scratch/errors"
if grep -Fq 'synthetic site secret' "$scratch/arguments" "$scratch/output" "$scratch/errors"; then
    echo 'The site-eim password leaked into command arguments or output' >&2
    exit 1
fi
export MOCK_FAIL=1
if dump_password_database site-eim "$SITE_EIM_DB_PASSWORD" wordpress-eim >"$scratch/output" 2>"$scratch/errors"; then
    echo 'Failed container command was accepted' >&2
    exit 1
fi
unset MOCK_FAIL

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
printf "ALB05_DB_PASSWORD='synthetic secret'\n" >"$scratch/incomplete.env"
if load_backup_environment "$scratch/incomplete.env" >"$scratch/output" 2>"$scratch/errors"; then
    echo 'Incomplete .env was accepted' >&2
    exit 1
fi
grep -Fq 'ALB05_DB_PASSWORD=' "$script_dir/env.example"
grep -Fq 'SITE_EIM_DB_PASSWORD=' "$script_dir/env.example"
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
