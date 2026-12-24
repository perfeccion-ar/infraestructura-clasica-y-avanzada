#!/bin/bash
set -o pipefail
umask 077
unset ALB05_DB_PASSWORD SITE_EIM_DB_PASSWORD

exec 8>/run/lock/bunker4-backup.lock || exit 1
if ! flock -n 8; then
  echo 'Backup or cleanup is already running; cleanup was not started' >&2
  exit 75
fi

lxd_operations_idle() {
  local operations
  if ! operations=$(lxc operation list --all-projects --format=json); then
    echo 'Could not inspect LXD operations; temporary images were not removed' >&2
    return 1
  fi
  if ! jq -e 'type == "array" and all(.[]; ((.status_code | type) == "number") and .status_code >= 200 and .status_code <= 599)' <<<"$operations" >/dev/null; then
    echo 'LXD operations are active or invalid; temporary images were not removed' >&2
    return 1
  fi
}

cleanup_lxd_images() {
  local images candidates fingerprint alias current status=0 unaliased
  local pattern='^(certificados|alb05|j|site-eim|h|m2|balancer)-backup-temporal-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{2}-[0-9]{2}-[0-9]{2}-[[:alnum:]]{8}$'

  lxd_operations_idle || return 1
  if ! images=$(lxc image list --format=json); then
    echo 'Could not list LXD images; temporary images were not removed' >&2
    return 1
  fi
  if ! jq -e '
    type == "array" and all(.[];
      if type != "object" then false
      elif (.fingerprint | type) != "string" then false
      elif (.type | type) != "string" then false
      elif (.public | type) != "boolean" then false
      elif .aliases == null then true
      elif (.aliases | type) != "array" then false
      else all(.aliases[]; type == "object" and (.name | type) == "string") end)
  ' <<<"$images" >/dev/null; then
    echo 'Invalid LXD image inventory; temporary images were not removed' >&2
    return 1
  fi
  unaliased=$(jq '[.[] | select((.aliases // [] | length) == 0)] | length' <<<"$images") || return 1
  if ((unaliased > 0)); then
    printf 'Unaliased images were not removed; inspect them manually (%s).\n' "$unaliased"
  fi
  if ! candidates=$(jq -r --arg pattern "$pattern" '
    .[] | select(.type == "container" and .public == false)
    | select((.aliases // [] | length) == 1)
    | select(.aliases[0].name | test($pattern))
    | select(.fingerprint | test("^[0-9a-f]{64}$"))
    | [.fingerprint, .aliases[0].name] | @tsv
  ' <<<"$images"); then
    echo 'Could not identify temporary backup images' >&2
    return 1
  fi
  while IFS=$'\t' read -r fingerprint alias; do
    [[ -n "$fingerprint" && -n "$alias" ]] || continue
    if ! lxd_operations_idle; then status=1; break; fi
    if ! current=$(lxc image list "$fingerprint" --format=json); then
      printf 'Could not recheck temporary backup image %s\n' "$fingerprint" >&2
      status=1
      continue
    fi
    if ! jq -e --arg fingerprint "$fingerprint" --arg alias "$alias" '
      if type != "array" then false else
        [.[] | select(.fingerprint == $fingerprint)] as $matches
        | ($matches | length) == 1 and $matches[0].type == "container" and $matches[0].public == false
          and (($matches[0].aliases // [] | length) == 1)
          and $matches[0].aliases[0].name == $alias
      end
    ' <<<"$current" >/dev/null; then
      printf 'Temporary backup image changed; not removed: %s\n' "$fingerprint" >&2
      status=1
      continue
    fi
    if lxc image rm "$fingerprint"; then
      printf 'Removed temporary backup image %s (%s)\n' "$fingerprint" "$alias"
    else
      printf 'Failed to remove temporary backup image %s\n' "$fingerprint" >&2
      status=1
    fi
  done <<<"$candidates"
  return "$status"
}

image_cleanup_rc=0
disk_retention_rc=0
RETENTION_TMP=''
RETENTION_PREFLIGHT=0
cleanup_lxd_images || image_cleanup_rc=$?

echo ============================
echo Comenzando limpieza a las
date
echo

retention_error() {
  disk_retention_rc=1
  if [[ -n "$RETENTION_TMP" ]]; then
    if rm -f -- "$RETENTION_TMP"; then RETENTION_TMP=''; else printf 'ERROR: could not remove retention inventory\n' >&2; fi
  fi
  printf 'ERROR: %s\n' "$1" >&2
  return 1
}

function borrar() {
  local NUMERO_COPIAS="$1" DIRECTORIO_BACKUP="$2" MASCARA="$3" canonical
  local -a ARCHIVOS=()

  ((disk_retention_rc == 0)) || return 1
  if [[ -n "$RETENTION_TMP" ]]; then
    retention_error 'Previous retention inventory was not removed'
    return 1
  fi
  case "$DIRECTORIO_BACKUP" in
    /root/backup/dumps/*|/mnt/disco2/root/backup/dumps/*) ;;
    *) retention_error "Retention directory is outside configured roots: ${DIRECTORIO_BACKUP}"; return 1 ;;
  esac
  if [[ ! "$NUMERO_COPIAS" =~ ^[1-9][0-9]*$ || -z "$MASCARA" || "$MASCARA" == */* ||
        ! -d "$DIRECTORIO_BACKUP" || -L "$DIRECTORIO_BACKUP" ]]; then
    retention_error "Invalid retention settings or directory: ${DIRECTORIO_BACKUP}"
    return 1
  fi
  canonical=$(realpath -e -- "$DIRECTORIO_BACKUP") || { retention_error 'Could not resolve retention directory'; return 1; }
  if [[ "$canonical" != "$DIRECTORIO_BACKUP" ]]; then
    retention_error "Retention directory contains a symlink: ${DIRECTORIO_BACKUP}"
    return 1
  fi
  RETENTION_TMP=$(mktemp "${TMPDIR:-/tmp}/bunker4-retention.XXXXXXXX") || { retention_error 'Could not create retention inventory'; return 1; }
  if ! find "$DIRECTORIO_BACKUP" -mindepth 1 -maxdepth 1 -name "$MASCARA" ! -type f -print0 -quit >"$RETENTION_TMP"; then
    retention_error "Could not inspect retention entries: ${DIRECTORIO_BACKUP}"
    return 1
  fi
  if [[ -s "$RETENTION_TMP" ]]; then
    retention_error "Non-regular entry matches retention mask: ${DIRECTORIO_BACKUP}/${MASCARA}"
    return 1
  fi
  if ! find "$DIRECTORIO_BACKUP" -mindepth 1 -maxdepth 1 -type f -name "$MASCARA" -print0 | sort -z >"$RETENTION_TMP"; then
    retention_error "Could not enumerate retention entries: ${DIRECTORIO_BACKUP}"
    return 1
  fi
  mapfile -d '' -t ARCHIVOS <"$RETENTION_TMP"
  if ! rm -f -- "$RETENTION_TMP"; then
    retention_error 'Could not remove retention inventory'
    return 1
  fi
  RETENTION_TMP=''
  if ((${#ARCHIVOS[@]} == 0)); then
    retention_error "No files match retention mask: ${DIRECTORIO_BACKUP}/${MASCARA}"
    return 1
  fi
  if ((RETENTION_PREFLIGHT)); then return 0; fi
  # Filename families do not prove same-run membership; ordered sets are
  # handled separately after both disks have passed preflight.
  printf 'WARN | Unproven files preserved: complete-set provenance is unavailable for %s/%s; %s files inventoried (target %s); ordered sets are assessed separately\n' \
    "$DIRECTORIO_BACKUP" "$MASCARA" "${#ARCHIVOS[@]}" "$NUMERO_COPIAS" >&2
}

# Plans are built for both disks before any backup file is removed. Only
# producer-ordered records participate; all historical files remain untouched.
declare -a ORDER_PLAN_ROOT=() ORDER_PLAN_DISK=() ORDER_PLAN_SERVICE=() ORDER_PLAN_SEQ=()
declare -A ORDER_ELIGIBLE=() ORDER_FILES=() ORDER_RECORD=() ORDER_HASH=()

scan_ordered_service() {
  local root="$1" disk="$2" service="$3" plan="$4"
  local dir="$root/$service" order="$root/$service/.backup-order-v1" pruned="$root/$service/.backup-pruned-v1"
  local canonical entry seq number=1 hash actual record run row tag digest artifact extra
  local spec prefix ext tail matched count=0 i item total
  local -a lines=() specs=() ordered=() keep=()
  local -A records=() refs=() by_record=() pruned_records=() components=()
  ORDER_ELIGIBLE=(); ORDER_FILES=(); ORDER_RECORD=(); ORDER_HASH=()

  [[ -e "$order" || -L "$order" ]] || return 0
  [[ -d "$dir" && ! -L "$dir" && -d "$order" && ! -L "$order" ]] || return 1
  canonical=$(realpath -e -- "$dir") || return 1
  [[ "$canonical" == "$dir" ]] || return 1
  canonical=$(realpath -e -- "$order") || return 1
  [[ "$canonical" == "$order" ]] || return 1
  for entry in "$order"/* "$order"/.[!.]* "$order"/..?*; do
    [[ -e "$entry" || -L "$entry" ]] || continue
    printf -v seq '%010d' "$number"
    [[ "${entry##*/}" == "$seq" && -f "$entry" && ! -L "$entry" ]] || return 1
    [[ $(stat -c '%h' -- "$entry") == 1 ]] || return 1
    mapfile -t lines <"$entry" || return 1
    [[ ${#lines[@]} == 6 && "${lines[0]}" == backup-order-v1 && "${lines[1]}" == $'service\t'"$service" &&
       "${lines[2]}" == $'destination\t'"$disk" && "${lines[3]}" == $'sequence\t'"$seq" &&
       "${lines[4]}" == $'record\t'* && "${lines[5]}" == $'sha256\t'* ]] || return 1
    record=${lines[4]#*$'\t'}; hash=${lines[5]#*$'\t'}
    [[ "$record" =~ ^\.backup-set-[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}-[[:alnum:]]{8}\.manifest$ &&
       "$hash" =~ ^[0-9a-f]{64}$ && -z "${records[$record]:-}" ]] || return 1
    cmp -s -- "$entry" <(printf 'backup-order-v1\nservice\t%s\ndestination\t%s\nsequence\t%s\nrecord\t%s\nsha256\t%s\n' "$service" "$disk" "$seq" "$record" "$hash") || return 1
    [[ -f "$dir/$record" && ! -L "$dir/$record" ]] || return 1
    canonical=$(realpath -e -- "$dir/$record") || return 1
    [[ "$canonical" == "$dir/$record" && $(stat -c '%h' -- "$dir/$record") == 1 ]] || return 1
    actual=$(sha256sum -- "$dir/$record") || return 1
    [[ "${actual%% *}" == "$hash" ]] || return 1
    ordered+=("$seq"); records["$record"]="$seq"; ORDER_RECORD["$seq"]="$record"; ORDER_HASH["$seq"]="$hash"
    ((number += 1))
  done

  if [[ -e "$pruned" || -L "$pruned" ]]; then
    [[ -d "$pruned" && ! -L "$pruned" ]] || return 1
    canonical=$(realpath -e -- "$pruned") || return 1
    [[ "$canonical" == "$pruned" ]] || return 1
    for entry in "$pruned"/* "$pruned"/.[!.]* "$pruned"/..?*; do
      [[ -e "$entry" || -L "$entry" ]] || continue
      seq=${entry##*/}
      [[ "$seq" =~ ^[0-9]{10}$ ]] || return 1
      record=${ORDER_RECORD[$seq]:-}; hash=${ORDER_HASH[$seq]:-}
      [[ -n "$record" && -f "$entry" && ! -L "$entry" && $(stat -c '%h' -- "$entry") == 1 ]] || return 1
      cmp -s -- "$entry" <(printf 'backup-pruned-v1\nservice\t%s\ndestination\t%s\nsequence\t%s\nrecord\t%s\nsha256\t%s\n' "$service" "$disk" "$seq" "$record" "$hash") || return 1
      pruned_records["$seq"]=1
    done
  fi

  case "$service" in
    certificados) specs=('certificados-files:.tar.gz' 'certificados-container:.tar.gz') ;;
    alb05) specs=('camerica:.sql.gz' 'cursos:.sql.gz' 'alb05-files:.tar.gz' 'alb05-container:.tar.gz') ;;
    j) specs=('joomlaeimbase:.sql.gz' 'j-files:.tar.gz' 'j-container:.tar.gz') ;;
    h) specs=('wordpresshostelbase:.sql.gz' 'h-files:.tar.gz' 'h-container:.tar.gz') ;;
    m2) specs=('moodle2_recuperada_contabo3:.sql.gz' 'm2-files:.tgz' 'm2-container:.tar.gz') ;;
    balancer) specs=('balancer-files:.tgz' 'balancer-container:.tar.gz') ;;
    hetzner01) specs=('hetzner01:.tar.gz') ;;
    *) return 1 ;;
  esac
  # Include historical records in the ownership inventory. A malformed record
  # or a component shared with any record makes this service ineligible.
  for entry in "$dir"/.backup-set-*.manifest; do
    [[ -e "$entry" || -L "$entry" ]] || continue
    [[ -f "$entry" && ! -L "$entry" ]] || return 1
    record=${entry##*/}; mapfile -t lines <"$entry" || return 1
    total=$((${#specs[@]} + 3))
    [[ ${#lines[@]} == "$total" && "${lines[0]}" == backup-set-v1 && "${lines[1]}" == $'service\t'"$service" && "${lines[2]}" == $'run\t'* ]] || return 1
    cmp -s -- "$entry" <(printf '%s\n' "${lines[@]}") || return 1
    run=${lines[2]#*$'\t'}
    [[ "$run" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}$ && "$record" =~ ^\.backup-set-${run}-[[:alnum:]]{8}\.manifest$ ]] || return 1
    components=(); by_record["$record"]=''
    for ((i=3; i<total; i++)); do
      row=${lines[$i]}; IFS=$'\t' read -r tag digest artifact extra <<<"$row"
      [[ "$tag" == artifact && "$digest" =~ ^[0-9a-f]{64}$ && "$row" == $'artifact\t'"$digest"$'\t'"$artifact" && -z "$extra" ]] || return 1
      matched=''
      for spec in "${specs[@]}"; do
        prefix=${spec%%:*}; ext=${spec#*:}
        [[ "$artifact" == "$prefix-$run-"*"$ext" ]] || continue
        tail=${artifact#"$prefix-$run-"}; tail=${tail%"$ext"}
        [[ "$tail" =~ ^[[:alnum:]]{8}$ ]] || continue
        matched=$spec; break
      done
      [[ -n "$matched" && -z "${components[$matched]:-}" ]] || return 1
      components["$matched"]=1
      refs["$artifact"]=$(( ${refs[$artifact]:-0} + 1 ))
      by_record["$record"]+="$artifact:$digest "
    done
  done

  for seq in "${ordered[@]}"; do
    record=${ORDER_RECORD[$seq]}
    [[ -n "${by_record[$record]:-}" ]] || return 1
    for item in ${by_record[$record]}; do
      artifact=${item%%:*}; digest=${item#*:}
      [[ "${refs[$artifact]:-0}" == 1 ]] || return 1
      [[ -z "${pruned_records[$seq]:-}" ]] || continue
      [[ -f "$dir/$artifact" && ! -L "$dir/$artifact" ]] || return 1
      canonical=$(realpath -e -- "$dir/$artifact") || return 1
      [[ "$canonical" == "$dir/$artifact" && $(stat -c '%h' -- "$dir/$artifact") == 1 ]] || return 1
      actual=$(sha256sum -- "$dir/$artifact") || return 1
      [[ "${actual%% *}" == "$digest" ]] || return 1
    done
    [[ -z "${pruned_records[$seq]:-}" ]] || continue
    keep+=("$seq"); ORDER_FILES["$seq"]="${by_record[$record]}"
  done
  count=${#keep[@]}
  for ((i=0; i<count-3; i++)); do
    seq=${keep[$i]}; ORDER_ELIGIBLE["$seq"]=1
    if [[ "$plan" == yes ]]; then
      ORDER_PLAN_ROOT+=("$root"); ORDER_PLAN_DISK+=("$disk"); ORDER_PLAN_SERVICE+=("$service"); ORDER_PLAN_SEQ+=("$seq")
    fi
  done
}

preflight_ordered_retention() {
  local root disk service
  ORDER_PLAN_ROOT=(); ORDER_PLAN_DISK=(); ORDER_PLAN_SERVICE=(); ORDER_PLAN_SEQ=()
  for disk in second primary; do
    root='/root/backup/dumps'; [[ "$disk" != second ]] || root='/mnt/disco2/root/backup/dumps'
    for service in certificados alb05 j h m2 balancer hetzner01; do
      if ! scan_ordered_service "$root" "$disk" "$service" yes; then
        printf 'ERROR: ordered retention evidence is unsafe for %s on %s; backup files were not removed\n' "$service" "$disk" >&2
        return 1
      fi
    done
  done
}

apply_ordered_retention() {
  local requested_disk="$1" root disk service seq item artifact record hash dir pruned temporary
  local i
  for ((i=0; i<${#ORDER_PLAN_SEQ[@]}; i++)); do
    disk=${ORDER_PLAN_DISK[$i]}; [[ "$disk" == "$requested_disk" ]] || continue
    root=${ORDER_PLAN_ROOT[$i]}; service=${ORDER_PLAN_SERVICE[$i]}; seq=${ORDER_PLAN_SEQ[$i]}
    if ! scan_ordered_service "$root" "$disk" "$service" no || [[ -z "${ORDER_ELIGIBLE[$seq]:-}" ]]; then
      printf 'ERROR: ordered retention changed for %s on %s; further deletion stopped\n' "$service" "$disk" >&2
      return 1
    fi
    dir="$root/$service"; record=${ORDER_RECORD[$seq]}; hash=${ORDER_HASH[$seq]}
    for item in ${ORDER_FILES[$seq]}; do
      artifact=${item%%:*}
      if ! rm -- "$dir/$artifact"; then
        printf 'ERROR: partial retention for %s on %s; further deletion stopped\n' "$service" "$disk" >&2
        return 1
      fi
    done
    pruned="$dir/.backup-pruned-v1"
    if [[ ! -e "$pruned" && ! -L "$pruned" ]]; then mkdir -- "$pruned" || return 1; fi
    [[ -d "$pruned" && ! -L "$pruned" ]] || return 1
    temporary=$(mktemp "$pruned/.pending.XXXXXXXX") || return 1
    if ! printf 'backup-pruned-v1\nservice\t%s\ndestination\t%s\nsequence\t%s\nrecord\t%s\nsha256\t%s\n' "$service" "$disk" "$seq" "$record" "$hash" >"$temporary" ||
       ! sync -f -- "$temporary" || ! ln -- "$temporary" "$pruned/$seq" || ! sync -f -- "$pruned" ||
       ! rm -f -- "$temporary" || ! sync -f -- "$dir"; then
      printf 'ERROR: retention record incomplete for %s on %s; further deletion stopped\n' "$service" "$disk" >&2
      return 1
    fi
    printf 'Removed ordered backup set %s for %s on %s\n' "$seq" "$service" "$disk"
  done
}

echo Archivos de backup del segundo disco
NUMERO_COPIAS=3 # deberia ser suficiente para un mes y medio, la mitad del otro storage de backup

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) || exit 1
if ! source "$SCRIPT_DIR/backup-settings.sh" ||
   ! load_backup_settings "$SCRIPT_DIR/.env" ||
   ! validate_backup_disk_settings; then
  echo 'Second-disk configuration is missing or invalid; disk retention was not run' >&2
  exit 1
fi
if [[ ! -d /mnt/disco2 || -L /mnt/disco2 ]] || ! backup_disk_available /mnt/disco2; then
  echo 'Second-disk mountpoint or device is unavailable; disk retention was not run' >&2
  exit 1
fi
disk_mounted=0
cleanup_owned_disk() {
  if [[ -n "$RETENTION_TMP" ]]; then
    rm -f -- "$RETENTION_TMP" || echo 'Could not remove retention inventory during cleanup' >&2
  fi
  if ((disk_mounted)); then
    if umount /mnt/disco2; then disk_mounted=0; else echo 'Could not unmount second disk' >&2; fi
  fi
}
trap cleanup_owned_disk EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
pending_mount_signal=0
trap 'pending_mount_signal=130' INT
trap 'pending_mount_signal=143' TERM
if mount "UUID=$BACKUP_DISK_UUID" /mnt/disco2; then
  disk_mounted=1
else
  echo 'Second-disk mount failed; disk retention was not run' >&2
  exit 1
fi
trap 'exit 130' INT
trap 'exit 143' TERM
if ((pending_mount_signal != 0)); then exit "$pending_mount_signal"; fi
if ! verify_backup_mount /mnt/disco2; then
  echo 'Second-disk UUID, filesystem, or directory structure is invalid; disk retention was not run' >&2
  exit 1
fi

run_second_disk_retention() {
NUMERO_COPIAS=3
DIRECTORIO_BACKUP="/mnt/disco2/root/backup/dumps/balancer"

MASCARA="balancer-container-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="balancer-files-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

DIRECTORIO_BACKUP="/mnt/disco2/root/backup/dumps/h"

MASCARA="h-container-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="h-files-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="wordpresshostelbase-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

DIRECTORIO_BACKUP="/mnt/disco2/root/backup/dumps/hetzner01"

MASCARA="hetzner01-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

DIRECTORIO_BACKUP="/mnt/disco2/root/backup/dumps/j"

MASCARA="j-container-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="j-files-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="joomlaeimbase-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

DIRECTORIO_BACKUP="/mnt/disco2/root/backup/dumps/m2"

# Override para este servicio que es el que mas disco consume
NUMERO_COPIAS=3
MASCARA="m2-container-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="m2-files-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="moodle2_recuperada_contabo3-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"
}

run_local_retention() {

NUMERO_COPIAS=3 # Target only: unproven backups remain untouched.
echo "Copias a mantener: $NUMERO_COPIAS"

echo Carpetas importantes de Hetzner01: scripts, /etc y crontabs
DIRECTORIO_BACKUP="/root/backup/dumps/hetzner01"

MASCARA="hetzner01*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

echo Balancer:
DIRECTORIO_BACKUP="/root/backup/dumps/balancer"

MASCARA="balancer-files*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="balancer-container*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

echo Hostel:
DIRECTORIO_BACKUP="/root/backup/dumps/h"

MASCARA="h-files*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="wordpresshostelbase*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="h-container*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

echo Joomla:
DIRECTORIO_BACKUP="/root/backup/dumps/j"

MASCARA="j-files*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="joomlaeimbase*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="j-container*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

echo Moodle 2:
DIRECTORIO_BACKUP="/root/backup/dumps/m2"

MASCARA="m2-files*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="moodle2_recuperada_contabo3*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="m2-container*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"


echo Alb05:
DIRECTORIO_BACKUP="/root/backup/dumps/alb05"

MASCARA="alb05-files*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="camerica-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="cursos-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"


MASCARA="alb05-container*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"
}

RETENTION_PREFLIGHT=1
run_second_disk_retention
run_local_retention
if ((disk_retention_rc != 0)); then
  echo 'Retention preflight failed; no backup files were removed' >&2
  exit 1
fi
if ! preflight_ordered_retention; then exit 1; fi
RETENTION_PREFLIGHT=0
run_second_disk_retention
if ((disk_retention_rc != 0)); then exit 1; fi
if ! apply_ordered_retention second; then exit 1; fi
if umount /mnt/disco2; then
  disk_mounted=0
else
  echo 'Could not unmount second disk' >&2
  exit 1
fi
echo Fin disco secundario, iniciando limpieza de disco principal
run_local_retention
if ((disk_retention_rc != 0)); then exit 1; fi
if ! apply_ordered_retention primary; then exit 1; fi


echo
echo Limpieza terminada a las
date
echo ======================================
if ((image_cleanup_rc != 0 || disk_retention_rc != 0)); then exit 1; fi
exit 0
