#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
scratch=$(mktemp -d)
trap '/bin/rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/remote/home/alb05"

# Extract the functions under test without executing the production workflow.
for name in record_failure upload_artifact; do
  awk -v name="$name" '
    $0 == name "() {" { copying = 1 }
    copying { print }
    copying && $0 == "}" { exit }
  ' "$script_dir/backup.sh" >>"$scratch/functions.sh"
done
# shellcheck source=/dev/null
source "$scratch/functions.sh"

artifact="$scratch/camerica-2026-12-10_12-00-00-Ab12Cd34.sql.gz"
printf 'validated-artifact\n' >"$artifact"
basename=${artifact##*/}
stage="/home/alb05/.${basename}.stage"
partial="${stage}/${basename}.partial"
final="/home/alb05/${basename}"
# Referenced by the extracted record_failure function.
# shellcheck disable=SC2034
SUMMARY_FILE="$scratch/summary"
FAILURES=0
mode=${1:-}

# Capacity reporting is covered by the full mocked workflow tests.
check_storagebox_capacity() { :; }

if [[ "$mode" == stage-existing ]]; then
  mkdir "$scratch/remote$stage"
  printf 'existing-content\n' >"$scratch/remote$stage/existing"
fi
if [[ "$mode" == final-existing ]]; then
  printf 'existing-final\n' >"$scratch/remote$final"
fi
if [[ "$mode" == legacy-partial ]]; then
  printf 'existing-partial\n' >"$scratch/remote/home/alb05/.${basename}.partial"
fi

scp() {
  local source_file="$3" destination="${4#*:}"
  printf 'scp %s\n' "$destination" >>"$scratch/calls"
  [[ "$destination" == "$partial" ]] || return 90
  if [[ "$mode" == scp-fail ]]; then
    printf 'partial-content\n' >"$scratch/remote$destination"
    return 42
  fi
  /bin/cp -- "$source_file" "$scratch/remote$destination"
}

ssh() {
  local operation="$4" source_path destination_path
  printf 'ssh %s\n' "$operation" >>"$scratch/calls"
  case "$operation" in
    mkdir)
      [[ "$5" == "$stage" ]] || return 90
      if [[ "$mode" == mkdir-unknown ]]; then
        /bin/mkdir -- "$scratch/remote$stage"
        return 42
      fi
      /bin/mkdir -- "$scratch/remote$stage" || return $?
      if [[ "$mode" == concurrent ]]; then
        printf 'ready\n' >"$scratch/ready"
        read -r _ <"$scratch/release"
      fi ;;
    mv)
      [[ "$5" == -n && "$6" == "$partial" && "$7" == "$final" ]] || return 90
      source_path="$scratch/remote$6"
      destination_path="$scratch/remote$7"
      [[ "$mode" != mv-fail ]] || return 42
      [[ ! -e "$destination_path" ]] || return 1
      if [[ "$mode" == mv-zero-no-move ]]; then return 0; fi
      /bin/mv -- "$source_path" "$destination_path"
      [[ "$mode" != mv-ambiguous-after-move ]] || return 42
      if [[ "$mode" == nonempty ]]; then printf 'do-not-delete\n' >"$scratch/remote$stage/other"; fi ;;
    rmdir)
      [[ "$5" == "$stage" ]] || return 90
      [[ "$mode" != rmdir-fail ]] || return 42
      /bin/rmdir -- "$scratch/remote$stage" ;;
    *) return 90 ;;
  esac
}

if [[ "$mode" == concurrent ]]; then
  mkfifo "$scratch/ready" "$scratch/release"
  (upload_artifact alb05 'first' "$artifact") &
  first=$!
  read -r _ <"$scratch/ready"
  rc=0
  upload_artifact alb05 'second' "$artifact" || rc=$?
  printf 'release\n' >"$scratch/release"
  wait "$first" || { echo 'First concurrent publication failed' >&2; exit 1; }
  [[ "$rc" != 0 && "$FAILURES" -gt 0 ]] || { echo 'Concurrent collision reported success' >&2; exit 1; }
  [[ $(grep -c '^scp ' "$scratch/calls") == 1 ]] || { echo 'Concurrent uploads were not exclusive' >&2; exit 1; }
  cmp -s "$artifact" "$scratch/remote$final" || { echo 'Concurrent publication changed artifact' >&2; exit 1; }
  [[ ! -e "$scratch/remote$stage" ]] || { echo 'Concurrent staging directory remains' >&2; exit 1; }
  echo 'Concurrent staging check passed'
  exit 0
fi

if [[ "$mode" == invalid-replace-policy ]]; then
  rc=0
  upload_artifact alb05 'unauthorized artifact' "$artifact" replace-contabo1 || rc=$?
  [[ "$rc" != 0 && "$FAILURES" -gt 0 ]] || { echo 'Unauthorized replacement policy was accepted' >&2; exit 1; }
  [[ ! -e "$scratch/calls" ]] || { echo 'Unauthorized replacement contacted StorageBox' >&2; exit 1; }
  grep -Fq 'Invalid remote publication policy' "$SUMMARY_FILE" || { echo 'Invalid policy was not reported' >&2; exit 1; }
  echo 'Replacement policy guard check passed'
  exit 0
fi

rc=0
upload_artifact alb05 'database artifact alb05/camerica' "$artifact" || rc=$?
cmp -s <(printf 'validated-artifact\n') "$artifact" || { echo 'Local artifact changed' >&2; exit 1; }
if grep -q '^ssh rm$' "$scratch/calls"; then echo 'Remote file deletion was attempted' >&2; exit 1; fi
sequence=$(awk '{if ($1 == "ssh") print $1 " " $2; else print $1}' "$scratch/calls")

case "$mode" in
  success|legacy-partial)
    [[ "$rc" == 0 && "$FAILURES" == 0 ]] || { echo 'Valid publication failed' >&2; exit 1; }
    cmp -s "$artifact" "$scratch/remote$final" || { echo 'Published artifact changed' >&2; exit 1; }
    [[ ! -e "$scratch/remote$stage" ]] || { echo 'Empty owned staging directory remains' >&2; exit 1; }
    [[ "$sequence" == $'ssh mkdir\nscp\nssh mv\nssh rmdir' ]] || { echo 'Unexpected successful publication order' >&2; exit 1; }
    if [[ "$mode" == legacy-partial ]]; then
      cmp -s <(printf 'existing-partial\n') "$scratch/remote/home/alb05/.${basename}.partial" || { echo 'Existing partial changed' >&2; exit 1; }
    fi ;;
  stage-existing|mkdir-unknown)
    [[ "$rc" != 0 && "$FAILURES" -gt 0 ]] || { echo 'Staging conflict reported success' >&2; exit 1; }
    [[ -d "$scratch/remote$stage" ]] || { echo 'Uncertain staging directory was removed' >&2; exit 1; }
    if grep -q '^scp ' "$scratch/calls" || grep -q '^ssh rmdir$' "$scratch/calls"; then echo 'Unacquired staging directory was modified' >&2; exit 1; fi
    [[ "$sequence" == 'ssh mkdir' ]] || { echo 'Unexpected operation after staging conflict' >&2; exit 1; }
    grep -Fq 'StorageBox staging directory was not acquired' "$SUMMARY_FILE" || { echo 'Staging conflict was not reported' >&2; exit 1; }
    if [[ "$mode" == stage-existing ]]; then
      cmp -s <(printf 'existing-content\n') "$scratch/remote$stage/existing" || { echo 'Existing staging data changed' >&2; exit 1; }
    fi ;;
  scp-fail|mv-fail|final-existing|mv-zero-no-move)
    [[ "$rc" != 0 && "$FAILURES" -gt 0 ]] || { echo 'Failed publication reported success' >&2; exit 1; }
    [[ -d "$scratch/remote$stage" && -f "$scratch/remote$partial" ]] || { echo 'Failed upload data was removed' >&2; exit 1; }
    if [[ "$mode" != mv-zero-no-move ]] && grep -q '^ssh rmdir$' "$scratch/calls"; then echo 'Failed publication attempted directory removal' >&2; exit 1; fi
    if [[ "$mode" == mv-zero-no-move ]]; then
      grep -Fq "StorageBox staging directory was not removed: $stage" "$SUMMARY_FILE" || { echo 'Nonempty staging directory was not reported' >&2; exit 1; }
    else
      grep -Fq "Possible partial upload on StorageBox: $partial" "$SUMMARY_FILE" || { echo 'Possible partial was not reported' >&2; exit 1; }
    fi
    if [[ "$mode" == scp-fail ]] && grep -q '^ssh mv$' "$scratch/calls"; then echo 'Failed upload attempted publication' >&2; exit 1; fi
    if [[ "$mode" == final-existing ]]; then
      cmp -s <(printf 'existing-final\n') "$scratch/remote$final" || { echo 'Existing final artifact changed' >&2; exit 1; }
    fi ;;
  mv-ambiguous-after-move)
    [[ "$rc" != 0 && "$FAILURES" -gt 0 ]] || { echo 'Ambiguous promotion reported success' >&2; exit 1; }
    cmp -s "$artifact" "$scratch/remote$final" || { echo 'Promoted artifact changed' >&2; exit 1; }
    [[ -d "$scratch/remote$stage" ]] || { echo 'Ambiguous staging directory was removed' >&2; exit 1; }
    ! grep -q '^ssh rmdir$' "$scratch/calls" || { echo 'Ambiguous promotion attempted cleanup' >&2; exit 1; }
    grep -Fq "Possible partial upload on StorageBox: $partial" "$SUMMARY_FILE" || { echo 'Ambiguous promotion was not reported' >&2; exit 1; } ;;
  rmdir-fail|nonempty)
    [[ "$rc" != 0 && "$FAILURES" -gt 0 ]] || { echo 'Staging cleanup failure reported success' >&2; exit 1; }
    cmp -s "$artifact" "$scratch/remote$final" || { echo 'Published artifact changed' >&2; exit 1; }
    [[ -d "$scratch/remote$stage" ]] || { echo 'Staging directory was removed unexpectedly' >&2; exit 1; }
    grep -Fq "StorageBox staging directory was not removed: $stage" "$SUMMARY_FILE" || { echo 'Staging cleanup failure was not reported' >&2; exit 1; }
    if [[ "$mode" == nonempty ]]; then
      cmp -s <(printf 'do-not-delete\n') "$scratch/remote$stage/other" || { echo 'Directory content changed' >&2; exit 1; }
    fi ;;
  *) echo 'Unknown test case' >&2; exit 2 ;;
esac
echo 'StorageBox staging check passed'
