#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)

if grep -Fq '/root/.config/hetzner01-backup/.env' \
  "$script_dir/backup.sh" "$script_dir/limpiar.sh" "$script_dir/env.example"; then
  echo 'Obsolete fixed configuration path remains' >&2
  exit 1
fi

(
  cd /
  bash "$script_dir/tests/test-early-notification.sh" success
  bash "$script_dir/tests/test-early-notification.sh" old-only
  bash "$script_dir/tests/test-early-notification.sh" conflict
  bash "$script_dir/tests/test-orphan-cleanup.sh" disk-valid
  bash "$script_dir/tests/test-orphan-cleanup.sh" disk-old-only
  bash "$script_dir/tests/test-orphan-cleanup.sh" disk-conflict
  bash "$script_dir/tests/test-retention-safety.sh" normal
)

echo 'Colocated configuration path checks passed'
