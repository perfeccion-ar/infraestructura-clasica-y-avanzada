#!/usr/bin/env bash
set -euo pipefail

scratch=$(mktemp -d)
trap '/bin/rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/source/dumps/m2" "$scratch/destination/dumps/m2"
name=$'current backup\nwith newline.sql.gz'
printf 'validated artifact\n' >"$scratch/source/dumps/m2/$name"
printf 'unrelated old source\n' >"$scratch/source/dumps/m2/old.sql.gz"
printf 'existing destination\n' >"$scratch/destination/dumps/m2/existing.sql.gz"
printf '%s\0' "dumps/m2/$name" >"$scratch/list"

rsync -rltz --no-owner --no-group --no-perms --from0 "--files-from=$scratch/list" \
  "$scratch/source/" "$scratch/destination/"

cmp -s "$scratch/source/dumps/m2/$name" "$scratch/destination/dumps/m2/$name" || {
  echo 'Selected artifact was not copied correctly' >&2; exit 1;
}
[[ ! -e "$scratch/destination/dumps/m2/old.sql.gz" ]] || {
  echo 'Unlisted source artifact was copied' >&2; exit 1;
}
cmp -s <(printf 'existing destination\n') "$scratch/destination/dumps/m2/existing.sql.gz" || {
  echo 'Existing destination artifact was changed' >&2; exit 1;
}
echo 'Local rsync manifest check passed'
