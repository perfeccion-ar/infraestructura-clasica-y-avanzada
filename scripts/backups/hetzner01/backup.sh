#!/bin/bash
set -E -o pipefail
set +x
umask 077
unset ALB05_DB_PASSWORD SITE_EIM_DB_PASSWORD

printf -v BACKUP_DATE '%(%Y-%m-%d)T' -1
readonly BACKUP_DATE
readonly MAIL_TO="sergio@eim.esc.edu.ar"
EARLY_FAILURE='Backup initialization did not complete'

notify_early_failure() {
  local rc=$?
  trap - EXIT INT TERM
  ((rc != 0)) || rc=1
  if ! printf 'Backup failed during initialization: %s (exit code %s)\n' "$EARLY_FAILURE" "$rc" |
    mail -s "[ERROR] bunker4 backup ${BACKUP_DATE} - initialization failed" "$MAIL_TO"; then
    printf 'ERROR: initialization failure email could not be sent\n' >&2
  fi
  exit "$rc"
}
trap notify_early_failure EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

load_backup_environment() {
  load_backup_settings "$1"
}

filesystem_available_bytes() {
  local target="$1" output available
  local -a lines=()
  if ! output=$(LC_ALL=C df --output=avail -B1 "$target"); then return 1; fi
  mapfile -t lines <<<"$output"
  if ((${#lines[@]} != 2)) || [[ "${lines[0]//[[:space:]]/}" != Avail ]]; then return 1; fi
  available="${lines[1]//[[:space:]]/}"
  [[ "$available" =~ ^[0-9]{1,18}$ ]] || return 1
  printf '%s\n' "$available"
}

root_space_above_minimum() {
  local available
  available=$(filesystem_available_bytes /) || return 1
  ((10#$available > 21474836480))
}

EARLY_FAILURE='Backup settings helper is missing or invalid'
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) || exit 78
if ! source "$SCRIPT_DIR/backup-settings.sh"; then
  exit 78
fi
EARLY_FAILURE='Backup environment is missing or invalid'
if ! load_backup_environment "$SCRIPT_DIR/.env"; then
  exit 78
fi
EARLY_FAILURE='Root filesystem space is at or below 20 GiB, or cannot be measured'
if ! root_space_above_minimum; then
  exit 78
fi

printf -v RUN_STAMP '%(%Y-%m-%d_%H-%M-%S)T' -1
printf -v START_EPOCH '%(%s)T' -1
readonly RUN_STAMP START_EPOCH
readonly SECOND_DISK_UUID="${BACKUP_DISK_UUID:-}"
readonly SECOND_DISK_FSTYPE="${BACKUP_DISK_FSTYPE:-}"
readonly SECOND_DISK_DEVICE="UUID=${SECOND_DISK_UUID}"

FAILURES=0
LAST_RC=0
SECOND_DISK_MOUNTED=0
ROOT_CAPACITY_ALERT_SENT=0
SECOND_DISK_CAPACITY_ALERT_SENT=0
STORAGEBOX_CAPACITY_ALERT_SENT=0
declare -A PENDING_RESTARTS=()
declare -A PENDING_IMAGE_ALIASES=()
declare -A PENDING_EXPORT_DIRS=()
declare -a VALIDATED_ARTIFACTS=()
declare -A COMPLETE_LOCAL_SERVICES=() ARTIFACT_HASHES=() SYNCED_ARTIFACTS=()
CURRENT_RUN_LIST=''

LOG_DIR="/root/scripts"
INITIAL_SETUP_RC=0
EARLY_FAILURE='Could not initialize backup log files'
if mkdir -p "$LOG_DIR"; then
  :
else
  INITIAL_SETUP_RC=$?
  LOG_DIR="/tmp"
fi
readonly RUN_LOG="${LOG_DIR}/backup-${RUN_STAMP}.log"
readonly SUMMARY_FILE="${LOG_DIR}/backup-${RUN_STAMP}.summary"
readonly MAIL_BODY="${LOG_DIR}/backup-${RUN_STAMP}.mail"
: >"$RUN_LOG" || exit 70
: >"$SUMMARY_FILE" || exit 70
exec > >(tee -a "$RUN_LOG") 2>&1

record_failure() {
  local description="$1"
  local rc="$2"
  local line="${3:-unknown}"

  FAILURES=$((FAILURES + 1))
  if ! printf 'FAIL | rc=%s | line=%s | %s\n' \
    "$rc" "$line" "$description" >>"$SUMMARY_FILE"; then
    printf 'ERROR: could not append failure to %s\n' "$SUMMARY_FILE" >&2
  fi
  printf 'ERROR: %s (rc=%s, line=%s)\n' "$description" "$rc" "$line" >&2
}

ensure_root_capacity() {
  local operation="$1"
  if root_space_above_minimum; then return 0; fi
  record_failure "Root filesystem space is at or below 20 GiB, or cannot be measured; skip ${operation}" 1 "$LINENO"
  if ((ROOT_CAPACITY_ALERT_SENT == 0)); then
    ROOT_CAPACITY_ALERT_SENT=1
    if ! printf 'The backup stopped creating root-disk artifacts because free space is at or below 20 GiB, or could not be measured.\n' |
      mail -s "[ERROR] bunker4 backup ${BACKUP_DATE} - root filesystem space" "$MAIL_TO"; then
      record_failure 'Send root filesystem space alert' 1 "$LINENO"
    fi
  fi
  return 1
}

send_capacity_warning() {
  local message="$1"
  printf 'WARN | %s\n' "$message" >>"$SUMMARY_FILE" || record_failure 'Record capacity warning' 1 "$LINENO"
  if ! printf '%s\n' "$message" | mail -s "[WARN] bunker4 backup ${BACKUP_DATE} - destination space" "$MAIL_TO"; then
    record_failure 'Send destination capacity warning' 1 "$LINENO"
  fi
}

check_second_disk_capacity() {
  local available
  ((SECOND_DISK_CAPACITY_ALERT_SENT == 0)) || return 0
  if available=$(filesystem_available_bytes /mnt/disco2); then
    if ((10#$available > 21474836480)); then return 0; fi
    SECOND_DISK_CAPACITY_ALERT_SENT=1
    send_capacity_warning 'Second backup disk free space is at or below 20 GiB; backups may fail if it fills'
  else
    SECOND_DISK_CAPACITY_ALERT_SENT=1
    send_capacity_warning 'Could not measure second backup disk free space'
  fi
}

check_storagebox_capacity() {
  local output filesystem total used available percent mounted extra
  local -a lines=()
  ((STORAGEBOX_CAPACITY_ALERT_SENT == 0)) || return 0
  if output=$(timeout 20s ssh -o BatchMode=yes -o ConnectTimeout=10 -p 23 u378313@u378313.your-storagebox.de df -Pk /home); then
    mapfile -t lines <<<"$output"
    if ((${#lines[@]} == 2)); then
      read -r filesystem total used available percent mounted extra <<<"${lines[1]}"
      if [[ -n "$filesystem" && "$total" =~ ^[0-9]{1,15}$ && "$used" =~ ^[0-9]{1,15}$ &&
            "$available" =~ ^[0-9]{1,15}$ && "$percent" =~ ^[0-9]+%$ && "$mounted" == /* && -z "$extra" ]]; then
        if ((10#$available <= 10#$total && 10#$used <= 10#$total)); then
          if ((10#$available > 20971520)); then return 0; fi
          STORAGEBOX_CAPACITY_ALERT_SENT=1
          send_capacity_warning 'StorageBox free space is at or below 20 GiB; backups may fail if it fills'
          return 0
        fi
      fi
    fi
  fi
  STORAGEBOX_CAPACITY_ALERT_SENT=1
  send_capacity_warning 'Could not measure StorageBox free space'
}

register_validated_artifact() {
  local artifact="$1"
  case "$artifact" in
    /root/backup/dumps/*) ;;
    *) record_failure 'Reject validated artifact outside the backup root' 1 "$LINENO"; return 1 ;;
  esac
  if [[ ! -f "$artifact" || -L "$artifact" ]]; then
    record_failure 'Validated artifact is missing or is a symlink' 1 "$LINENO"
    return 1
  fi
  VALIDATED_ARTIFACTS+=("$artifact")
}

cleanup_current_run_list() {
  [[ -n "$CURRENT_RUN_LIST" ]] || return 0
  if rm -f -- "$CURRENT_RUN_LIST"; then
    CURRENT_RUN_LIST=''
  else
    record_failure 'Remove current-run artifact list' 1 "$LINENO"
    return 1
  fi
}

enable_error_trap() {
  trap 'on_error "$?" "$LINENO"' ERR
}

on_error() {
  local rc="$1"
  local line="$2"
  trap - ERR
  record_failure "Unhandled command failure" "$rc" "$line"
  enable_error_trap
  return 0
}

run_step() {
  local description="$1"
  shift

  printf '\n==> %s\n' "$description"
  if "$@"; then
    LAST_RC=0
    if ! printf 'OK | %s\n' "$description" >>"$SUMMARY_FILE"; then
      record_failure "Write successful step to summary" 1 "$LINENO" "$description"
    fi
  else
    LAST_RC=$?
    record_failure "$description" "$LAST_RC" "$LINENO"
  fi
  return 0
}

ensure_container_running() {
  local container="$1"
  local status rc
  [[ -n "${PENDING_RESTARTS[$container]:-}" ]] || return 0

  status="$(lxc list "$container" --format csv -c s)"
  rc=$?
  if ((rc != 0)); then
    record_failure "Read state while recovering container ${container}" "$rc" "$LINENO" "lxc list"
    status="UNKNOWN"
  fi

  if [[ "$status" != "RUNNING" ]]; then
    run_step "Restart container ${container}" lxc start "$container"
    ((LAST_RC == 0)) || return 1
  fi

  unset 'PENDING_RESTARTS[$container]'
}

cleanup_pending_containers() {
  local container
  for container in "${!PENDING_RESTARTS[@]}"; do
    ensure_container_running "$container"
  done
}

remove_pending_image() {
  local alias="$1"
  [[ -n "${PENDING_IMAGE_ALIASES[$alias]:-}" ]] || return 0
  run_step "Remove temporary image ${alias}" lxc image rm "$alias"
  ((LAST_RC == 0)) || return 1
  unset 'PENDING_IMAGE_ALIASES[$alias]'
}

remove_pending_export_dir() {
  local directory="$1" rc
  [[ -n "${PENDING_EXPORT_DIRS[$directory]:-}" ]] || return 0
  if rm -rf -- "$directory"; then
    unset 'PENDING_EXPORT_DIRS[$directory]'
  else
    rc=$?
    record_failure 'Remove temporary container export directory' "$rc" "$LINENO"
    return 1
  fi
}

cleanup_pending_exports() {
  local alias directory
  for alias in "${!PENDING_IMAGE_ALIASES[@]}"; do remove_pending_image "$alias"; done
  for directory in "${!PENDING_EXPORT_DIRS[@]}"; do remove_pending_export_dir "$directory"; done
}

cleanup_second_disk() {
  ((SECOND_DISK_MOUNTED == 1)) || return 0

  run_step "Unmount second backup disk during cleanup" umount /mnt/disco2
  ((LAST_RC == 0)) || return 0
  SECOND_DISK_MOUNTED=0
}

append_mail_body() {
  local rc

  : >"$MAIL_BODY"
  rc=$?
  if ((rc != 0)); then
    record_failure "Create email body" "$rc" "$LINENO" "$MAIL_BODY"
    return 0
  fi

  printf 'BACKUP SUMMARY\n==============\n' >>"$MAIL_BODY"
  rc=$?
  ((rc == 0)) || record_failure "Write email heading" "$rc" "$LINENO" "printf"

  cat "$SUMMARY_FILE" >>"$MAIL_BODY"
  rc=$?
  ((rc == 0)) || record_failure "Read backup summary for email" "$rc" "$LINENO" "cat $SUMMARY_FILE"

}

finalize() {
  local exit_code=$?
  local end_epoch duration finished_at subject mail_rc final_rc=0 metadata_rc

  trap - ERR EXIT
  trap '' INT TERM

  cleanup_pending_containers
  cleanup_pending_exports
  cleanup_current_run_list
  cleanup_second_disk

  if ((exit_code != 0)); then
    record_failure "Backup process exited unexpectedly" "$exit_code" "$LINENO" "exit"
  fi

  printf -v end_epoch '%(%s)T' -1
  printf -v finished_at '%(%Y-%m-%dT%H:%M:%S%z)T' -1
  duration=$((end_epoch - START_EPOCH))
  {
    printf '\nBackup host: %s\n' "${HOSTNAME:-unknown}"
    printf 'Started: %s\n' "$RUN_STAMP"
    printf 'Finished: %s\n' "$finished_at"
    printf 'Duration seconds: %s\n' "$duration"
    printf 'Failures: %s\n' "$FAILURES"
    printf 'Full log: %s\n' "$RUN_LOG"
  } >>"$SUMMARY_FILE"
  metadata_rc=$?
  ((metadata_rc == 0)) || record_failure "Append final backup metadata" "$metadata_rc" "$LINENO" "summary append"

  append_mail_body

  if ((FAILURES == 0)); then
    subject="[OK] bunker4 backup ${BACKUP_DATE}"
  else
    subject="[ERROR] bunker4 backup ${BACKUP_DATE} - ${FAILURES} problem(s)"
    final_rc=1
  fi

  mail -s "$subject" "$MAIL_TO" <"$MAIL_BODY"
  mail_rc=$?
  if ((mail_rc != 0)); then
    printf 'ERROR: summary email failed (rc=%s)\n' "$mail_rc" >&2
    final_rc=1
  fi

  printf '\nBackup finished with %s recorded failure(s).\n' "$FAILURES"
  exit "$final_rc"
}

trap finalize EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
enable_error_trap

if ((INITIAL_SETUP_RC != 0)); then
  record_failure "Use fallback log directory because /root/scripts was unavailable" "$INITIAL_SETUP_RC" "$LINENO" "mkdir -p /root/scripts"
fi

exec 9>/run/lock/bunker4-backup.lock
if ! flock -n 9; then
  record_failure "Another backup process already holds the lock" 75 "$LINENO" "flock"
  exit 75
fi

run_step "Ensure Postfix is running" systemctl start postfix

export_lxd_container_image() {
  local container="$1" temporary image_alias original_status expected path final rc ok=1 pending_signal=0
  CONTAINER_ARTIFACT=''
  if ! ensure_root_capacity "container export for ${container}"; then return 1; fi
  if temporary=$(mktemp -d "/root/backup/dumps/${container}/.${container}-container.partial.XXXXXXXX"); then
    PENDING_EXPORT_DIRS["$temporary"]=1
  else
    rc=$?
    record_failure "Create temporary container export for ${container}" "$rc" "$LINENO"
    return 1
  fi
  image_alias="${container}-backup-temporal-${RUN_STAMP//_/-}-${temporary##*.}"
  expected="${temporary}/export.tar.gz"
  if original_status=$(lxc list "$container" --format csv -c s); then
    if [[ "$original_status" != RUNNING && "$original_status" != STOPPED ]]; then
      record_failure "Unexpected state for container ${container}" 1 "$LINENO"
      ok=0
    fi
  else
    rc=$?
    record_failure "Read state for container ${container}" "$rc" "$LINENO"
    ok=0
  fi

  if ((ok)) && [[ "$original_status" == RUNNING ]]; then
    PENDING_RESTARTS["$container"]=1
    run_step "Stop container ${container}" lxc stop "$container"
    ((LAST_RC == 0)) || ok=0
  fi
  if ((ok)); then
    trap 'pending_signal=130' INT
    trap 'pending_signal=143' TERM
    run_step "Publish container ${container} as ${image_alias}" lxc publish "$container" --alias "$image_alias"
    if ((LAST_RC == 0)); then
      PENDING_IMAGE_ALIASES["$image_alias"]=1
    else
      printf 'WARN | Possible orphaned image after failed publication for %s (attempted alias %s); inspect before cleanup\n' \
        "$container" "$image_alias" >>"$SUMMARY_FILE" || record_failure "Record possible orphan for ${container}" 1 "$LINENO"
      printf 'WARNING: possible orphaned image after failed publication for %s\n' "$container" >&2
      ok=0
    fi
    trap 'exit 130' INT
    trap 'exit 143' TERM
    if ((pending_signal != 0)); then exit "$pending_signal"; fi
  fi
  if ((ok)) && ! ensure_root_capacity "container image export for ${container}"; then ok=0; fi
  if ((ok)); then
    run_step "Export image ${image_alias}" lxc image export "$image_alias" "${temporary}/export"
    ((LAST_RC == 0)) || ok=0
  fi
  remove_pending_image "$image_alias" || ok=0
  ensure_container_running "$container" || ok=0

  if ((ok)); then
    for path in "$temporary"/* "$temporary"/.[!.]* "$temporary"/..?*; do
      [[ -e "$path" || -L "$path" ]] || continue
      if [[ "$path" != "$expected" || ! -f "$path" || -L "$path" ]]; then ok=0; fi
    done
    if [[ ! -f "$expected" || -L "$expected" ]]; then ok=0; fi
    if ((ok == 0)); then record_failure "Unexpected container export format for ${container}" 1 "$LINENO"; fi
  fi
  if ((ok)); then
    if gzip -t -- "$expected" && tar -tzf "$expected" >/dev/null; then
      :
    else
      rc=$?
      record_failure "Validate container export for ${container}" "$rc" "$LINENO"
      ok=0
    fi
  fi
  final="/root/backup/dumps/${container}/${container}-container-${RUN_STAMP}-${temporary##*.}.tar.gz"
  if ((ok)); then
    if ln -- "$expected" "$final"; then
      :
    else
      rc=$?
      record_failure "Publish local container artifact for ${container}" "$rc" "$LINENO"
      ok=0
    fi
  fi
  if ! remove_pending_export_dir "$temporary"; then
    ((ok == 0)) || rm -f -- "$final" || record_failure "Remove unpublished container artifact for ${container}" 1 "$LINENO"
    ok=0
  fi
  ((ok)) || return 1
  CONTAINER_ARTIFACT="$final"
  register_validated_artifact "$CONTAINER_ARTIFACT" || return 1
  printf 'OK | Validated container artifact %s\n' "$container" >>"$SUMMARY_FILE" ||
    record_failure "Record container validation for ${container}" 1 "$LINENO"
}

upload_artifact() {
  local container="$1" label="$2" artifact="$3" remote_file remote_stage remote_temporary rc
  local -a move_options=(-n)
  if [[ "${4:-}" == replace-contabo1 && "$container" == contabo1 && "$artifact" == /root/backup/dumps/contabo1/backup-1-de-mes.tgz ]]; then
    move_options=()
  elif [[ -n "${4:-}" ]]; then
    record_failure "Invalid remote publication policy for ${label}" 1 "$LINENO"
    return 1
  fi
  check_storagebox_capacity
  remote_file="/home/${container}/${artifact##*/}"
  remote_stage="/home/${container}/.${artifact##*/}.stage"
  remote_temporary="${remote_stage}/${artifact##*/}.partial"
  if ssh -p 23 u378313-sub1@u378313-sub1.your-storagebox.de mkdir "$remote_stage"; then
    :
  else
    rc=$?
    record_failure "Create remote staging directory for ${label}" "$rc" "$LINENO"
    printf 'WARN | StorageBox staging directory was not acquired: %s; no upload attempted\n' "$remote_stage" >>"$SUMMARY_FILE" ||
      record_failure "Record remote staging failure for ${label}" 1 "$LINENO"
    return 1
  fi
  if scp -P 23 "$artifact" "u378313-sub1@u378313-sub1.your-storagebox.de:${remote_temporary}"; then
    :
  else
    rc=$?
    record_failure "Upload ${label}" "$rc" "$LINENO"
    printf 'WARN | Possible partial upload on StorageBox: %s; inspect remote state manually\n' "$remote_temporary" >>"$SUMMARY_FILE" ||
      record_failure "Record possible remote partial for ${label}" 1 "$LINENO"
    return 1
  fi
  if ssh -p 23 u378313-sub1@u378313-sub1.your-storagebox.de mv "${move_options[@]}" "$remote_temporary" "$remote_file"; then
    if ssh -p 23 u378313-sub1@u378313-sub1.your-storagebox.de rmdir "$remote_stage"; then
      check_storagebox_capacity
      return 0
    else
      rc=$?
      record_failure "Remove empty remote staging directory for ${label}" "$rc" "$LINENO"
      printf 'WARN | StorageBox staging directory was not removed: %s; inspect remote state manually\n' "$remote_stage" >>"$SUMMARY_FILE" ||
        record_failure "Record remote staging cleanup failure for ${label}" 1 "$LINENO"
      return 1
    fi
  else
    rc=$?
    record_failure "Publish remote ${label}" "$rc" "$LINENO"
    if [[ "${4:-}" == replace-contabo1 ]]; then
      printf 'WARN | Final StorageBox target may already have been replaced: %s\nWARN | StorageBox staging directory may remain: %s; inspect remote state manually\n' "$remote_file" "$remote_stage" >>"$SUMMARY_FILE" ||
        record_failure "Record uncertain remote replacement for ${label}" 1 "$LINENO"
    fi
    printf 'WARN | Possible partial upload on StorageBox: %s; inspect remote state manually\n' "$remote_temporary" >>"$SUMMARY_FILE" ||
      record_failure "Record possible remote partial for ${label}" 1 "$LINENO"
    return 1
  fi
}

capture_container_files() {
  local container="$1" extension="$2" temporary remote prefix suffix final rc cleanup_rc attempt=1 max_attempts=1
  shift 2
  FILE_ARTIFACT=''
  prefix="/tmp/bunker4-${container}-files-"
  if [[ "$container" == m2 ]]; then max_attempts=3; fi
  while :; do
    if ! ensure_root_capacity "file archive for ${container}"; then return 1; fi
    if temporary=$(mktemp "/root/backup/dumps/${container}/.${container}-files.partial.XXXXXXXX"); then
      :
    else
      rc=$?
      record_failure "Create temporary file artifact for ${container}" "$rc" "$LINENO"
      return 1
    fi
    if remote=$(/snap/bin/lxc exec "$container" -- mktemp "${prefix}XXXXXXXX"); then
      :
    else
      rc=$?
      record_failure "Create temporary container archive for ${container}" "$rc" "$LINENO"
      rm -f -- "$temporary" || record_failure "Remove temporary file artifact for ${container}" 1 "$LINENO"
      return 1
    fi
    suffix=${remote#"$prefix"}
    if [[ "$remote" != "$prefix"* || ! "$suffix" =~ ^[[:alnum:]]{8}$ ]]; then
      record_failure "Reject unexpected temporary archive path for ${container}" 1 "$LINENO"
      rm -f -- "$temporary" || record_failure "Remove temporary file artifact for ${container}" 1 "$LINENO"
      return 1
    fi
    if /snap/bin/lxc exec "$container" -- tar -czf "$remote" "$@"; then
      break
    else
      rc=$?
    fi
    if ((attempt < max_attempts)); then
      if lxc exec "$container" -- rm -f -- "$remote"; then
        :
      else
        cleanup_rc=$?
        record_failure "Create file archive for ${container}" "$rc" "$LINENO"
        record_failure "Remove temporary container archive for ${container}" "$cleanup_rc" "$LINENO"
        rm -f -- "$temporary" || record_failure "Remove temporary file artifact for ${container}" 1 "$LINENO"
        return 1
      fi
      if ! rm -f -- "$temporary"; then
        record_failure "Create file archive for ${container}" "$rc" "$LINENO"
        record_failure "Remove temporary file artifact for ${container}" 1 "$LINENO"
        return 1
      fi
      printf 'WARN | Retry file archive %s after attempt %s (rc=%s); wait 60 seconds\n' "$container" "$attempt" "$rc" >>"$SUMMARY_FILE" ||
        record_failure "Record file archive retry for ${container}" 1 "$LINENO"
      if sleep 60; then
        :
      else
        rc=$?
        record_failure "Wait before retrying file archive for ${container}" "$rc" "$LINENO"
        return 1
      fi
      attempt=$((attempt + 1))
      continue
    fi
    record_failure "Create file archive for ${container}" "$rc" "$LINENO"
    lxc exec "$container" -- rm -f -- "$remote" || record_failure "Remove temporary container archive for ${container}" 1 "$LINENO"
    rm -f -- "$temporary" || record_failure "Remove temporary file artifact for ${container}" 1 "$LINENO"
    return 1
  done
  if ! ensure_root_capacity "pull file archive for ${container}"; then
    lxc exec "$container" -- rm -f -- "$remote" || record_failure "Remove temporary container archive for ${container}" 1 "$LINENO"
    rm -f -- "$temporary" || record_failure "Remove temporary file artifact for ${container}" 1 "$LINENO"
    return 1
  fi
  if lxc file pull "${container}${remote}" - >"$temporary"; then
    :
  else
    rc=$?
    record_failure "Pull file archive for ${container}" "$rc" "$LINENO"
    lxc exec "$container" -- rm -f -- "$remote" || record_failure "Remove temporary container archive for ${container}" 1 "$LINENO"
    rm -f -- "$temporary" || record_failure "Remove temporary file artifact for ${container}" 1 "$LINENO"
    return 1
  fi
  if lxc exec "$container" -- rm -f -- "$remote"; then
    :
  else
    rc=$?
    record_failure "Remove temporary container archive for ${container}" "$rc" "$LINENO"
    rm -f -- "$temporary" || record_failure "Remove temporary file artifact for ${container}" 1 "$LINENO"
    return 1
  fi
  if gzip -t -- "$temporary" && tar -tzf "$temporary" >/dev/null; then
    :
  else
    rc=$?
    record_failure "Validate file archive for ${container}" "$rc" "$LINENO"
    rm -f -- "$temporary" || record_failure "Remove temporary file artifact for ${container}" 1 "$LINENO"
    return 1
  fi
  final="/root/backup/dumps/${container}/${container}-files-${RUN_STAMP}-${temporary##*.}${extension}"
  if ln -- "$temporary" "$final"; then
    :
  else
    rc=$?
    record_failure "Publish local file artifact for ${container}" "$rc" "$LINENO"
    rm -f -- "$temporary" || record_failure "Remove temporary file artifact for ${container}" 1 "$LINENO"
    return 1
  fi
  if ! rm -f -- "$temporary"; then
    record_failure "Remove temporary file artifact for ${container}" 1 "$LINENO"
    rm -f -- "$final" || record_failure "Remove unpublished file artifact for ${container}" 1 "$LINENO"
    return 1
  fi
  FILE_ARTIFACT="$final"
  register_validated_artifact "$FILE_ARTIFACT" || return 1
  printf 'OK | Validated file artifact %s\n' "$container" >>"$SUMMARY_FILE" ||
    record_failure "Record file validation for ${container}" 1 "$LINENO"
}

capture_host_files() {
  local temporary final rc filename source_path canonical archived_tree archive_root links
  local -a script_sources=()
  HOST_FILE_ARTIFACT=''
  if ! ensure_root_capacity 'host file archive'; then return 1; fi
  for archived_tree in /etc /var/spool/cron/crontabs /root/scripts; do
    if [[ -e "$archived_tree" || -L "$archived_tree" ]]; then
      if ! archive_root=$(realpath -e -- "$archived_tree") ||
         [[ "$archive_root" == / || "$SCRIPT_DIR" == "$archive_root" || "$SCRIPT_DIR" == "$archive_root/"* ]]; then
        record_failure 'Reject backup script directory inside an archived tree' 1 "$LINENO"
        return 1
      fi
    fi
  done
  for filename in backup.sh limpiar.sh backup-settings.sh env.example; do
    source_path="$SCRIPT_DIR/$filename"
    if [[ ! -f "$source_path" || -L "$source_path" || "$source_path" -ef "$SCRIPT_DIR/.env" ]] ||
       ! canonical=$(realpath -e -- "$source_path") || [[ "$canonical" != "$source_path" ]] ||
       ! links=$(stat -c '%h' -- "$source_path") || [[ "$links" != 1 ]]; then
      record_failure 'Reject missing or unsafe backup script source' 1 "$LINENO"
      return 1
    fi
    script_sources+=("$source_path")
  done
  if temporary=$(mktemp '/root/backup/dumps/hetzner01/.hetzner01.partial.XXXXXXXX'); then
    :
  else
    rc=$?
    record_failure 'Create temporary host artifact hetzner01' "$rc" "$LINENO"
    return 1
  fi
  if tar -czf "$temporary" /etc /var/spool/cron/crontabs/ /root/scripts/ "${script_sources[@]}"; then
    :
  else
    rc=$?
    record_failure 'Create host file archive hetzner01' "$rc" "$LINENO"
    rm -f -- "$temporary" || record_failure 'Remove temporary host artifact hetzner01' 1 "$LINENO"
    return 1
  fi
  if gzip -t -- "$temporary" && tar -tzf "$temporary" >/dev/null; then
    :
  else
    rc=$?
    record_failure 'Validate host file archive hetzner01' "$rc" "$LINENO"
    rm -f -- "$temporary" || record_failure 'Remove temporary host artifact hetzner01' 1 "$LINENO"
    return 1
  fi
  final="/root/backup/dumps/hetzner01/hetzner01-${RUN_STAMP}-${temporary##*.}.tar.gz"
  if ln -- "$temporary" "$final"; then
    :
  else
    rc=$?
    record_failure 'Publish local host artifact hetzner01' "$rc" "$LINENO"
    rm -f -- "$temporary" || record_failure 'Remove temporary host artifact hetzner01' 1 "$LINENO"
    return 1
  fi
  if ! rm -f -- "$temporary"; then
    record_failure 'Remove temporary host artifact hetzner01' 1 "$LINENO"
    rm -f -- "$final" || record_failure 'Remove unpublished host artifact hetzner01' 1 "$LINENO"
    return 1
  fi
  HOST_FILE_ARTIFACT="$final"
  register_validated_artifact "$HOST_FILE_ARTIFACT" || return 1
  printf 'OK | Validated host artifact hetzner01\n' >>"$SUMMARY_FILE" ||
    record_failure 'Record host validation for hetzner01' 1 "$LINENO"
}

echo '********** Backup started ***********'
date
printf 'Backup started: %s\n' "$RUN_STAMP" >>"$SUMMARY_FILE"

# Not necessary (read only in container)

# mkdir -p /tmp/dump_tmp_folder_j -p
# lxc config device add j dump_tmp_folder disk source=/tmp/dump_tmp_folder_j path=/tmp/dump_tmp_folder_j

# lxc config device add m2 dump_tmp_folder disk source=/tmp/dump_tmp_folder_m2 path=/tmp/dump_tmp_folder_m2
# mkdir -p /tmp/dump_tmp_folder_m2 -p

# lxc config device add balancer dump_tmp_folder disk source=/tmp/dump_tmp_folder_balancer path=/tmp/dump_tmp_folder_balancer
# mkdir -p /tmp/dump_tmp_folder_balancer -p

# Mkdir dump directories
mkdir -p /root/backup/dumps/j /root/backup/dumps/h /root/backup/dumps/m2 /root/backup/dumps/hetzner01 /root/backup/dumps/alb05 /root/backup/dumps/certificados /root/backup/dumps/balancer

### certificados ###########################################################################################

# Files

echo && echo - Files Certificados

CERTIFICADOS_FILES_ARTIFACT=''
if capture_container_files certificados .tar.gz /home/ubuntu/diplomadigital /home/ubuntu/guada /home/ubuntu/my-streamlit-app/; then
  CERTIFICADOS_FILES_ARTIFACT="$FILE_ARTIFACT"
fi

# Complete container, for quick restore

CERTIFICADOS_CONTAINER_ARTIFACT=''
if export_lxd_container_image certificados; then CERTIFICADOS_CONTAINER_ARTIFACT="$CONTAINER_ARTIFACT"; fi

echo && echo - certificados to the StorageBox

echo && echo - Tip: check with ftp u378313-sub1@u378313-sub1.your-storagebox.de

if ssh -p 23 u378313-sub1@u378313-sub1.your-storagebox.de mkdir -p certificados; then
  if [[ -n "$CERTIFICADOS_FILES_ARTIFACT" ]]; then upload_artifact certificados 'file artifact certificados' "$CERTIFICADOS_FILES_ARTIFACT" || :; fi
  if [[ -n "$CERTIFICADOS_CONTAINER_ARTIFACT" ]]; then upload_artifact certificados 'container artifact certificados' "$CERTIFICADOS_CONTAINER_ARTIFACT" || :; fi
else
  rc=$?
  record_failure 'Prepare remote backup directory certificados' "$rc" "$LINENO"
fi

### alb05 ###########################################################################################

# Bases

dump_service_database() {
  local container="$1" database="$2"
  case "$container" in
    alb05) /snap/bin/lxc exec "$container" --env MYSQL_PWD= -- mysqldump --protocol=SOCKET --user=b4_alb05_backup --skip-password --no-tablespaces "$database" ;;
    *) /snap/bin/lxc exec "$container" -- mysqldump "$database" ;;
  esac
}

capture_database() {
  local container="$1" database="$2" temporary final rc
  DATABASE_ARTIFACT=''
  if ! ensure_root_capacity "database artifact ${container}/${database}"; then return 1; fi
  if temporary=$(mktemp "/root/backup/dumps/${container}/.${database}.partial.XXXXXXXX"); then
    :
  else
    rc=$?
    record_failure "Create temporary database artifact for ${container}/${database}" "$rc" "$LINENO"
    return 1
  fi
  if dump_service_database "$container" "$database" | gzip >"$temporary"; then
    :
  else
    rc=$?
    record_failure "Dump or compress database ${container}/${database}" "$rc" "$LINENO"
    rm -f -- "$temporary" || record_failure "Remove temporary database artifact for ${container}/${database}" 1 "$LINENO"
    return 1
  fi
  if gzip -t -- "$temporary"; then
    :
  else
    rc=$?
    record_failure "Validate database artifact ${container}/${database}" "$rc" "$LINENO"
    rm -f -- "$temporary" || record_failure "Remove temporary database artifact for ${container}/${database}" 1 "$LINENO"
    return 1
  fi
  final="/root/backup/dumps/${container}/${database}-${RUN_STAMP}-${temporary##*.}.sql.gz"
  if ln -- "$temporary" "$final"; then
    :
  else
    rc=$?
    record_failure "Publish local database artifact ${container}/${database}" "$rc" "$LINENO"
    rm -f -- "$temporary" || record_failure "Remove temporary database artifact for ${container}/${database}" 1 "$LINENO"
    return 1
  fi
  if ! rm -f -- "$temporary"; then
    record_failure "Remove temporary database artifact for ${container}/${database}" 1 "$LINENO"
    rm -f -- "$final" || record_failure "Remove unpublished database artifact for ${container}/${database}" 1 "$LINENO"
    return 1
  fi
  DATABASE_ARTIFACT="$final"
  register_validated_artifact "$DATABASE_ARTIFACT" || return 1
  printf 'OK | Validated database artifact %s/%s\n' "$container" "$database" >>"$SUMMARY_FILE" ||
    record_failure "Record validation for ${container}/${database}" 1 "$LINENO"
}

upload_database() {
  upload_artifact "$1" "database artifact ${1}/${2}" "$3"
}

ALB05_CAMERICA_ARTIFACT=''
ALB05_CURSOS_ARTIFACT=''
if capture_database alb05 camerica; then ALB05_CAMERICA_ARTIFACT="$DATABASE_ARTIFACT"; fi
if capture_database alb05 cursos; then ALB05_CURSOS_ARTIFACT="$DATABASE_ARTIFACT"; fi

# Files

echo && echo - Files Alb05

ALB05_FILES_ARTIFACT=''
if capture_container_files alb05 .tar.gz /etc /var/www; then ALB05_FILES_ARTIFACT="$FILE_ARTIFACT"; fi

# Complete container, for quick restore

ALB05_CONTAINER_ARTIFACT=''
if export_lxd_container_image alb05; then ALB05_CONTAINER_ARTIFACT="$CONTAINER_ARTIFACT"; fi

echo && echo - alb05 to the StorageBox

echo && echo - Tip: check with ftp u378313-sub1@u378313-sub1.your-storagebox.de

if ssh -p 23 u378313-sub1@u378313-sub1.your-storagebox.de mkdir -p alb05; then
  if [[ -n "$ALB05_CAMERICA_ARTIFACT" ]]; then upload_database alb05 camerica "$ALB05_CAMERICA_ARTIFACT" || :; fi
  if [[ -n "$ALB05_CURSOS_ARTIFACT" ]]; then upload_database alb05 cursos "$ALB05_CURSOS_ARTIFACT" || :; fi
  if [[ -n "$ALB05_FILES_ARTIFACT" ]]; then upload_artifact alb05 'file artifact alb05' "$ALB05_FILES_ARTIFACT" || :; fi
  if [[ -n "$ALB05_CONTAINER_ARTIFACT" ]]; then upload_artifact alb05 'container artifact alb05' "$ALB05_CONTAINER_ARTIFACT" || :; fi
else
  rc=$?
  record_failure 'Prepare remote backup directory alb05' "$rc" "$LINENO"
fi

### J ################################################################################################

# Bases

echo && echo - Bases j

J_DATABASE_ARTIFACT=''
if capture_database j joomlaeimbase; then J_DATABASE_ARTIFACT="$DATABASE_ARTIFACT"; fi

# Files

echo && echo - Files j

J_FILES_ARTIFACT=''
if capture_container_files j .tar.gz /etc /var/www; then J_FILES_ARTIFACT="$FILE_ARTIFACT"; fi

# Complete container, for quick restore

J_CONTAINER_ARTIFACT=''
if export_lxd_container_image j; then J_CONTAINER_ARTIFACT="$CONTAINER_ARTIFACT"; fi

echo && echo - j to the StorageBox

echo && echo - Tip: check with ftp u378313-sub1@u378313-sub1.your-storagebox.de

if ssh -p 23 u378313-sub1@u378313-sub1.your-storagebox.de mkdir -p j; then
  if [[ -n "$J_DATABASE_ARTIFACT" ]]; then upload_database j joomlaeimbase "$J_DATABASE_ARTIFACT" || :; fi
  if [[ -n "$J_FILES_ARTIFACT" ]]; then upload_artifact j 'file artifact j' "$J_FILES_ARTIFACT" || :; fi
  if [[ -n "$J_CONTAINER_ARTIFACT" ]]; then upload_artifact j 'container artifact j' "$J_CONTAINER_ARTIFACT" || :; fi
else
  rc=$?
  record_failure 'Prepare remote backup directory j' "$rc" "$LINENO"
fi

### H ################################################################################################

# Bases

echo && echo - Bases h

H_DATABASE_ARTIFACT=''
if capture_database h wordpresshostelbase; then H_DATABASE_ARTIFACT="$DATABASE_ARTIFACT"; fi

# Files

echo && echo - Files h

H_FILES_ARTIFACT=''
if capture_container_files h .tar.gz /etc /var/www; then H_FILES_ARTIFACT="$FILE_ARTIFACT"; fi

# Complete container, for quick restore

H_CONTAINER_ARTIFACT=''
if export_lxd_container_image h; then H_CONTAINER_ARTIFACT="$CONTAINER_ARTIFACT"; fi

echo && echo - h to the StorageBox

echo && echo - Tip: check with ftp u378313-sub1@u378313-sub1.your-storagebox.de

if ssh -p 23 u378313-sub1@u378313-sub1.your-storagebox.de mkdir -p h; then
  if [[ -n "$H_DATABASE_ARTIFACT" ]]; then upload_database h wordpresshostelbase "$H_DATABASE_ARTIFACT" || :; fi
  if [[ -n "$H_FILES_ARTIFACT" ]]; then upload_artifact h 'file artifact h' "$H_FILES_ARTIFACT" || :; fi
  if [[ -n "$H_CONTAINER_ARTIFACT" ]]; then upload_artifact h 'container artifact h' "$H_CONTAINER_ARTIFACT" || :; fi
else
  rc=$?
  record_failure 'Prepare remote backup directory h' "$rc" "$LINENO"
fi

### m2 ###############################################################################################

# Bases

echo && echo - Bases m2

M2_DATABASE_ARTIFACT=''
if capture_database m2 moodle2_recuperada_contabo3; then M2_DATABASE_ARTIFACT="$DATABASE_ARTIFACT"; fi

# Files

echo && echo - Files m2

M2_FILES_ARTIFACT=''
if capture_container_files m2 .tgz /etc /var/www /var/spool/cron/crontabs/; then M2_FILES_ARTIFACT="$FILE_ARTIFACT"; fi

# Complete container, for quick restore

M2_CONTAINER_ARTIFACT=''
if export_lxd_container_image m2; then M2_CONTAINER_ARTIFACT="$CONTAINER_ARTIFACT"; fi

echo && echo - m2 to the StorageBox

if ssh -p 23 u378313-sub1@u378313-sub1.your-storagebox.de mkdir -p m2; then
  if [[ -n "$M2_DATABASE_ARTIFACT" ]]; then upload_database m2 moodle2_recuperada_contabo3 "$M2_DATABASE_ARTIFACT" || :; fi
  if [[ -n "$M2_FILES_ARTIFACT" ]]; then upload_artifact m2 'file artifact m2' "$M2_FILES_ARTIFACT" || :; fi
  if [[ -n "$M2_CONTAINER_ARTIFACT" ]]; then upload_artifact m2 'container artifact m2' "$M2_CONTAINER_ARTIFACT" || :; fi
else
  rc=$?
  record_failure 'Prepare remote backup directory m2' "$rc" "$LINENO"
fi

### balancer ##########################################################################################

# Files: web server raiz, etc, ssl certificates...

echo && echo - Files balancer

# Important, by instance, to save the cronjobs of the balancer, there are the ingenious ways to renew the damm LetsEncrypt thing
BALANCER_FILES_ARTIFACT=''
if capture_container_files balancer .tgz /etc /var/www /var/spool/cron/crontabs/root; then BALANCER_FILES_ARTIFACT="$FILE_ARTIFACT"; fi

# Complete container, for quick restore

BALANCER_CONTAINER_ARTIFACT=''
if export_lxd_container_image balancer; then BALANCER_CONTAINER_ARTIFACT="$CONTAINER_ARTIFACT"; fi

echo && echo - balancer to the StorageBox

if ssh -p 23 u378313-sub1@u378313-sub1.your-storagebox.de mkdir -p balancer; then
  if [[ -n "$BALANCER_FILES_ARTIFACT" ]]; then upload_artifact balancer 'file artifact balancer' "$BALANCER_FILES_ARTIFACT" || :; fi
  if [[ -n "$BALANCER_CONTAINER_ARTIFACT" ]]; then upload_artifact balancer 'container artifact balancer' "$BALANCER_CONTAINER_ARTIFACT" || :; fi
else
  rc=$?
  record_failure 'Prepare remote backup directory balancer' "$rc" "$LINENO"
fi

### hetzner01 ########################################################################################

# Files

echo && echo - Files hetzner

if capture_host_files; then :; fi

echo && echo - Files hetzner01 to the StorageBox

if ssh -p 23 u378313-sub1@u378313-sub1.your-storagebox.de mkdir -p hetzner01; then
  if [[ -n "$HOST_FILE_ARTIFACT" ]]; then upload_artifact hetzner01 'host artifact hetzner01' "$HOST_FILE_ARTIFACT" || :; fi
else
  rc=$?
  record_failure 'Prepare remote backup directory hetzner01' "$rc" "$LINENO"
fi

### cp second disk ##################################################################################

# Ordered evidence is append-only per service and destination. V1 manifests
# remain unchanged and are never ordered retroactively. A leftover hardlink,
# gap, unexpected entry, or changed manifest freezes this service's chain.
ordered_manifest_matches() {
  local record="$1" expected_hash="$2" canonical hash links
  [[ -f "$record" && ! -L "$record" ]] || return 1
  canonical=$(realpath -e -- "$record") || return 1
  [[ "$canonical" == "$record" ]] || return 1
  links=$(stat -c '%h' -- "$record") || return 1
  [[ "$links" == 1 ]] || return 1
  hash=$(sha256sum -- "$record") || return 1
  [[ "${hash%% *}" == "$expected_hash" ]]
}

write_ordered_set() {
  local disk="$1" service="$2" target="$3" record="$4"
  local order_dir="$target/.backup-order-v1" entry name expected canonical links
  local previous_record previous_hash actual temporary seq
  local -a lines=()
  local -A seen=()
  local number=1

  [[ -d "$target" && ! -L "$target" ]] || return 1
  canonical=$(realpath -e -- "$target") || return 1
  [[ "$canonical" == "$target" ]] || return 1
  if [[ ! -e "$order_dir" && ! -L "$order_dir" ]]; then
    mkdir -- "$order_dir" || return 1
    sync -f -- "$target" || return 1
  fi
  [[ -d "$order_dir" && ! -L "$order_dir" ]] || return 1
  canonical=$(realpath -e -- "$order_dir") || return 1
  [[ "$canonical" == "$order_dir" ]] || return 1

  for entry in "$order_dir"/* "$order_dir"/.[!.]* "$order_dir"/..?*; do
    [[ -e "$entry" || -L "$entry" ]] || continue
    printf -v expected '%010d' "$number"
    name=${entry##*/}
    [[ "$name" == "$expected" && -f "$entry" && ! -L "$entry" ]] || return 1
    links=$(stat -c '%h' -- "$entry") || return 1
    [[ "$links" == 1 ]] || return 1
    mapfile -t lines <"$entry" || return 1
    [[ ${#lines[@]} == 6 && "${lines[0]}" == backup-order-v1 &&
       "${lines[1]}" == $'service\t'"$service" && "${lines[2]}" == $'destination\t'"$disk" &&
       "${lines[3]}" == $'sequence\t'"$expected" && "${lines[4]}" == $'record\t'* &&
       "${lines[5]}" == $'sha256\t'* ]] || return 1
    previous_record=${lines[4]#*$'\t'}
    previous_hash=${lines[5]#*$'\t'}
    [[ "$previous_record" =~ ^\.backup-set-[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}-[[:alnum:]]{8}\.manifest$ &&
       "$previous_hash" =~ ^[0-9a-f]{64}$ && -z "${seen[$previous_record]:-}" ]] || return 1
    seen["$previous_record"]=1
    [[ -f "$target/$previous_record" && ! -L "$target/$previous_record" ]] || return 1
    canonical=$(realpath -e -- "$target/$previous_record") || return 1
    [[ "$canonical" == "$target/$previous_record" ]] || return 1
    actual=$(sha256sum -- "$target/$previous_record") || return 1
    [[ "${actual%% *}" == "$previous_hash" ]] || return 1
    cmp -s -- "$entry" <(printf 'backup-order-v1\nservice\t%s\ndestination\t%s\nsequence\t%s\nrecord\t%s\nsha256\t%s\n' \
      "$service" "$disk" "$expected" "$previous_record" "$previous_hash") || return 1
    ((number += 1))
    ((number <= 9999999999)) || return 1
  done

  name=${record##*/}
  [[ "$record" == "$target/$name" && "$name" =~ ^\.backup-set-[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}-[[:alnum:]]{8}\.manifest$ &&
     -f "$record" && ! -L "$record" && -z "${seen[$name]:-}" ]] || return 1
  canonical=$(realpath -e -- "$record") || return 1
  [[ "$canonical" == "$record" ]] || return 1
  actual=$(sha256sum -- "$record") || return 1
  actual=${actual%% *}
  [[ "$actual" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf -v seq '%010d' "$number"
  temporary=$(mktemp "$order_dir/.pending.XXXXXXXX") || return 1
  if ! printf 'backup-order-v1\nservice\t%s\ndestination\t%s\nsequence\t%s\nrecord\t%s\nsha256\t%s\n' \
      "$service" "$disk" "$seq" "$name" "$actual" >"$temporary" || ! sync -f -- "$temporary"; then
    rm -f -- "$temporary" || :
    return 1
  fi
  # Keep the pending entry on an uncertain record, so later runs fail closed.
  ordered_manifest_matches "$record" "$actual" || return 1
  if ! ln -- "$temporary" "$order_dir/$seq"; then
    rm -f -- "$temporary" || :
    return 1
  fi
  # On an interrupted publication, the extra link deliberately freezes the
  # chain until inspected; do not remove it after a failed durability check.
  sync -f -- "$order_dir" || return 1
  ordered_manifest_matches "$record" "$actual" || return 1
  rm -f -- "$temporary" || return 1
  sync -f -- "$target" || return 1
}

write_complete_set() {
  local disk="$1" service="$2" artifact target canonical hash temporary final rc i
  local -a artifacts=() hashes=() names=()
  shift 2
  artifacts=("$@")
  if [[ "$disk" == second && -z "${COMPLETE_LOCAL_SERVICES[$service]:-}" ]]; then return 0; fi
  for artifact in "${artifacts[@]}"; do
    if [[ -z "$artifact" ]]; then
      printf 'WARN | Complete set unavailable for %s on %s: a component failed\n' "$service" "$disk" >>"$SUMMARY_FILE" ||
        record_failure "Record incomplete set for ${service} on ${disk}" 1 "$LINENO"
      return 0
    fi
    case "$artifact" in
      /root/backup/dumps/"$service"/*) ;;
      *) record_failure "Reject unexpected set component for ${service}" 1 "$LINENO"; return 1 ;;
    esac
    target="$artifact"
    if [[ "$disk" == second ]]; then
      if [[ -z "${SYNCED_ARTIFACTS[$artifact]:-}" || -z "${ARTIFACT_HASHES[$artifact]:-}" ]]; then
        printf 'WARN | Complete set unavailable for %s on second: a component was not synchronized\n' "$service" >>"$SUMMARY_FILE" ||
          record_failure "Record incomplete set for ${service} on second" 1 "$LINENO"
        return 0
      fi
      target="/mnt/disco2/root/backup/dumps/${artifact#/root/backup/dumps/}"
    fi
    if [[ ! -f "$target" || -L "$target" ]] || ! canonical=$(realpath -e -- "$target") || [[ "$canonical" != "$target" ]]; then
      record_failure "Reject missing or unsafe set component for ${service} on ${disk}" 1 "$LINENO"
      return 1
    fi
    if hash=$(sha256sum -- "$target"); then
      hash=${hash%% *}
    else
      rc=$?
      record_failure "Hash set component for ${service} on ${disk}" "$rc" "$LINENO"
      return 1
    fi
    if [[ ! "$hash" =~ ^[0-9a-f]{64}$ ]] || { [[ "$disk" == second ]] && [[ "$hash" != "${ARTIFACT_HASHES[$artifact]}" ]]; }; then
      record_failure "Verify set component for ${service} on ${disk}" 1 "$LINENO"
      return 1
    fi
    hashes+=("$hash")
    names+=("${target##*/}")
  done
  # A later consumer must also revalidate: files can change after publication.
  for ((i=0; i<${#artifacts[@]}; i++)); do
    target="${artifacts[$i]}"
    if [[ "$disk" == second ]]; then target="/mnt/disco2/root/backup/dumps/${target#/root/backup/dumps/}"; fi
    if [[ ! -f "$target" || -L "$target" ]] || ! canonical=$(realpath -e -- "$target") || [[ "$canonical" != "$target" ]] ||
       ! hash=$(sha256sum -- "$target") || [[ "${hash%% *}" != "${hashes[$i]}" ]]; then
      record_failure "Set component changed while recording ${service} on ${disk}" 1 "$LINENO"
      return 1
    fi
  done
  target="/root/backup/dumps/$service"
  [[ "$disk" != second ]] || target="/mnt/disco2/root/backup/dumps/$service"
  if temporary=$(mktemp "$target/.backup-set.partial.XXXXXXXX"); then :; else
    rc=$?; record_failure "Create complete-set record for ${service} on ${disk}" "$rc" "$LINENO"; return 1
  fi
  if {
    printf 'backup-set-v1\nservice\t%s\nrun\t%s\n' "$service" "$RUN_STAMP"
    for ((i=0; i<${#names[@]}; i++)); do printf 'artifact\t%s\t%s\n' "${hashes[$i]}" "${names[$i]}"; done
  } >"$temporary"; then :; else
    rc=$?; record_failure "Write complete-set record for ${service} on ${disk}" "$rc" "$LINENO"
    rm -f -- "$temporary" || record_failure 'Remove temporary complete-set record' 1 "$LINENO"
    return 1
  fi
  final="$target/.backup-set-${RUN_STAMP}-${temporary##*.}.manifest"
  if ln -- "$temporary" "$final"; then :; else
    rc=$?; record_failure "Publish complete-set record for ${service} on ${disk}" "$rc" "$LINENO"
    rm -f -- "$temporary" || record_failure 'Remove temporary complete-set record' 1 "$LINENO"
    return 1
  fi
  if ! rm -f -- "$temporary"; then record_failure 'Remove temporary complete-set record' 1 "$LINENO"; return 1; fi
  if [[ "$disk" == primary ]]; then
    for ((i=0; i<${#artifacts[@]}; i++)); do ARTIFACT_HASHES["${artifacts[$i]}"]="${hashes[$i]}"; done
    COMPLETE_LOCAL_SERVICES["$service"]=1
  fi
  if ! write_ordered_set "$disk" "$service" "$target" "$final"; then
    record_failure "Publish ordered set evidence for ${service} on ${disk}" 1 "$LINENO"
  fi
}

record_complete_sets() {
  local disk="$1"
  write_complete_set "$disk" certificados "$CERTIFICADOS_FILES_ARTIFACT" "$CERTIFICADOS_CONTAINER_ARTIFACT" || :
  write_complete_set "$disk" alb05 "$ALB05_CAMERICA_ARTIFACT" "$ALB05_CURSOS_ARTIFACT" "$ALB05_FILES_ARTIFACT" "$ALB05_CONTAINER_ARTIFACT" || :
  write_complete_set "$disk" j "$J_DATABASE_ARTIFACT" "$J_FILES_ARTIFACT" "$J_CONTAINER_ARTIFACT" || :
  write_complete_set "$disk" h "$H_DATABASE_ARTIFACT" "$H_FILES_ARTIFACT" "$H_CONTAINER_ARTIFACT" || :
  write_complete_set "$disk" m2 "$M2_DATABASE_ARTIFACT" "$M2_FILES_ARTIFACT" "$M2_CONTAINER_ARTIFACT" || :
  write_complete_set "$disk" balancer "$BALANCER_FILES_ARTIFACT" "$BALANCER_CONTAINER_ARTIFACT" || :
  write_complete_set "$disk" hetzner01 "$HOST_FILE_ARTIFACT" || :
}

record_complete_sets primary

sync_validated_artifacts() {
  local artifact canonical relative rc sync_failed=0 count=0
  if CURRENT_RUN_LIST=$(mktemp "${TMPDIR:-/tmp}/bunker4-current-run.XXXXXXXX"); then
    :
  else
    rc=$?
    CURRENT_RUN_LIST=''
    record_failure 'Create current-run artifact list' "$rc" "$LINENO"
    return 1
  fi
  for artifact in "${VALIDATED_ARTIFACTS[@]}"; do
    case "$artifact" in
      /root/backup/dumps/*) ;;
      *) record_failure 'Skip artifact outside the backup root' 1 "$LINENO"; continue ;;
    esac
    relative="${artifact#/root/backup/}"
    if [[ ! -f "$artifact" || -L "$artifact" ]]; then
      record_failure "Skip missing or symlinked validated artifact ${relative}" 1 "$LINENO"
      continue
    fi
    if canonical=$(realpath -e -- "$artifact"); then
      :
    else
      record_failure "Resolve validated artifact before second-disk sync: ${relative}" 1 "$LINENO"
      continue
    fi
    if [[ "$canonical" != "$artifact" ]]; then
      record_failure "Skip validated artifact through a symlinked path: ${relative}" 1 "$LINENO"
      continue
    fi
    if ! printf '%s\0' "$relative" >"$CURRENT_RUN_LIST"; then
      record_failure "Prepare second-disk transfer for ${relative}" 1 "$LINENO"
      sync_failed=1
      continue
    fi
    run_step "Sync validated artifact ${relative} to second disk" rsync -rltz --no-owner --no-group --no-perms \
      --from0 "--files-from=$CURRENT_RUN_LIST" /root/backup/ /mnt/disco2/root/backup/
    if ((LAST_RC == 0)); then SYNCED_ARTIFACTS["$artifact"]=1; else sync_failed=1; fi
    check_second_disk_capacity
    count=$((count + 1))
  done
  if ((count == 0)); then
    record_failure 'No validated artifacts are available for second-disk sync' 1 "$LINENO"
    cleanup_current_run_list || :
    return 1
  fi
  cleanup_current_run_list || return 1
  ((sync_failed == 0))
}

echo && echo - Copying to second disk
if ! validate_backup_disk_settings; then
  record_failure 'Skip second-disk copies: invalid disk UUID or filesystem type' 1 "$LINENO"
  LAST_RC=1
elif [[ ! -d /mnt/disco2 || -L /mnt/disco2 ]]; then
  record_failure 'Skip second-disk copies: invalid mountpoint' 1 "$LINENO"
  LAST_RC=1
elif ! backup_disk_available /mnt/disco2; then
  record_failure 'Skip second-disk copies: disk or mountpoint is unavailable' 1 "$LINENO"
  LAST_RC=1
else
  # Defer signal exit until mount returns so ownership is recorded only after
  # success, while still guaranteeing cleanup before honoring the signal.
  PENDING_MOUNT_SIGNAL=0
  trap 'PENDING_MOUNT_SIGNAL=130' INT
  trap 'PENDING_MOUNT_SIGNAL=143' TERM
  run_step "Mount second backup disk" mount "$SECOND_DISK_DEVICE" /mnt/disco2
  if ((LAST_RC == 0)); then
    SECOND_DISK_MOUNTED=1
  fi
  trap 'exit 130' INT
  trap 'exit 143' TERM
  if ((PENDING_MOUNT_SIGNAL != 0)); then
    exit "$PENDING_MOUNT_SIGNAL"
  fi
  if ((SECOND_DISK_MOUNTED == 1)) && ! verify_backup_mount /mnt/disco2; then
    record_failure 'Verify second backup disk UUID, filesystem, and directory structure' 1 "$LINENO"
    LAST_RC=1
  fi
fi

if ((LAST_RC == 0 && SECOND_DISK_MOUNTED == 1)); then

  check_second_disk_capacity
  sync_validated_artifacts || :
  record_complete_sets second
  run_step "Sync backup scripts to second disk" rsync -rltz --no-owner --no-group --no-perms /root/scripts /mnt/disco2/root/
  check_second_disk_capacity
  run_step "Sync crontabs to second disk" rsync -rltz --no-owner --no-group --no-perms /var/spool/cron/crontabs /mnt/disco2/
  check_second_disk_capacity

  run_step "Create second-disk home directory" mkdir -p /mnt/disco2/home/s
  run_step "Sync perfeccion.ar to second disk" rsync -rltz --no-owner --no-group --no-perms /home/s/perfeccion.ar /mnt/disco2/home/s
  check_second_disk_capacity
  run_step "Sync diplomadigital to second disk" rsync -rltz --no-owner --no-group --no-perms /home/s/diplomadigital /mnt/disco2/home/s
  check_second_disk_capacity

  run_step "Unmount second backup disk" umount /mnt/disco2
  ((LAST_RC == 0)) && SECOND_DISK_MOUNTED=0
else
  if ((SECOND_DISK_MOUNTED == 1)); then
    record_failure "Skip second-disk copies because mount failed" 1 "$LINENO" "mount /mnt/disco2"
    cleanup_second_disk
  fi
fi

#### contabo1 a Storagebox ##############################################################

echo && echo - Contabo1 to the StorageBox

if ssh -p 23 u378313-sub1@u378313-sub1.your-storagebox.de mkdir -p contabo1; then
  upload_artifact contabo1 'archive contabo1' /root/backup/dumps/contabo1/backup-1-de-mes.tgz replace-contabo1 || :
else
  rc=$?
  record_failure 'Prepare remote backup directory contabo1' "$rc" "$LINENO"
fi

# Ocupa mucho, ya no llega de moodle.eim.esc.edu.ar
# scp -P 23 /root/backup/dumps/contabo1/backup-15-de-mes.tgz u378313-sub1@u378313-sub1.your-storagebox.de:/home/contabo1

###################################################################################

echo && echo - Info. Space in Storage:

ssh -p 23 u378313@u378313.your-storagebox.de ls -l
ssh -p 23 u378313@u378313.your-storagebox.de df -hT

echo - Clean with mc or filezilla, user u378313-sub1 - use ftp option. No sftp or scp.
### TODO #############################################################################################

# TODO: Use GPG to encrypt a second copy to make ransomware extension-based targeting harder.
# To unencrypt: cd /algunlado && gpg --batch --passphrase "REDACTED" --decrypt /root/backup/dumps/j-${BACKUP_DATE}-encriptado | tar -xzvf -
# echo && echo -  Second copy encrypted, to difficult ransom regex file extension finder
# tar czvpf - /root/backup/dumps/-j${BACKUP_DATE}.tgz | gpg --symmetric --cipher-algo aes256 --pinentry-mode=loopback --passphrase "REDACTED" -o /root/backup/dumps/j-${BACKUP_DATE}-encriptado

echo
echo '********** Backup steps completed; preparing summary ***********'
date
