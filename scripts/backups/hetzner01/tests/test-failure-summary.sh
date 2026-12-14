#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

# Extract only the functions under test; never execute the production workflow.
for name in record_failure run_step; do
    awk -v name="$name" '
        $0 == name "() {" { copying = 1 }
        copying { print }
        copying && $0 == "}" { exit }
    ' "$script_dir/backup.sh" >>"$scratch/functions.sh"
done
# shellcheck source=/dev/null
source "$scratch/functions.sh"

SUMMARY_FILE="$scratch/summary"
FAILURES=0
LAST_RC=0
secret='sentinel-sensitive-argument'
fail_command() { return 42; }

run_step 'Database dump' fail_command "$secret" >"$scratch/output" 2>&1
[[ "$FAILURES" == 1 && "$LAST_RC" == 42 ]]
grep -Fq 'FAIL | rc=42' "$SUMMARY_FILE"
grep -Fq 'Database dump' "$SUMMARY_FILE"
if grep -Fq "$secret" "$SUMMARY_FILE" "$scratch/output"; then
    echo 'Sensitive command argument leaked into failure output' >&2
    exit 1
fi
grep -Eq '^FAIL \| rc=42 \| line=[0-9]+ \| Database dump$' "$SUMMARY_FILE"
grep -Eq '^ERROR: Database dump \(rc=42, line=[0-9]+\)$' "$scratch/output"

record_failure 'Direct failure' 23 777 "$secret" > /dev/null 2>>"$scratch/output"
[[ "$FAILURES" == 2 && "$LAST_RC" == 42 ]]
grep -Fxq 'FAIL | rc=23 | line=777 | Direct failure' "$SUMMARY_FILE"
if grep -Fq "$secret" "$SUMMARY_FILE" "$scratch/output"; then
    echo 'Sensitive command argument leaked through record_failure' >&2
    exit 1
fi
echo 'Failure summary does not contain command arguments'
