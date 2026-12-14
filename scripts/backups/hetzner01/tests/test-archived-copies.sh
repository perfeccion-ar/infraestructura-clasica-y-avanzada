#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
archive="$script_dir/antiguos"

for name in backup.sh limpiar.sh; do
  file="$archive/$name"
  [[ -f "$file" && ! -L "$file" && ! -x "$file" ]] || {
    echo "Historical copy is missing, symlinked, or executable: $name" >&2
    exit 1
  }
  bash -n "$file"
done

[[ $(grep -o 'REDACTED' "$archive/backup.sh" | wc -l) -eq 5 ]] || {
  echo 'Unexpected redaction count in historical backup' >&2; exit 1;
}
[[ $(grep -Ec "mysqldump.*-p['\"]?REDACTED" "$archive/backup.sh") -eq 3 ]] || {
  echo 'Database password redactions are missing' >&2; exit 1;
}
[[ $(grep -Ec -- "--passphrase[ =]['\"]?REDACTED" "$archive/backup.sh") -eq 2 ]] || {
  echo 'GPG passphrase redactions are missing' >&2; exit 1;
}
if grep -Fq 'REDACTED' "$archive/limpiar.sh"; then
  echo 'Unexpected redaction in historical cleanup script' >&2
  exit 1
fi

echo 'Historical reference checks passed'
