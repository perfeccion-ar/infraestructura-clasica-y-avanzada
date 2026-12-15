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
  # Artifact filenames do not prove same-run membership. Until durable,
  # disk-specific completeness evidence exists, every family is unproven.
  printf 'WARN | Retention skipped: complete-set provenance is unavailable for %s/%s; %s files preserved (target %s); review manually\n' \
    "$DIRECTORIO_BACKUP" "$MASCARA" "${#ARCHIVOS[@]}" "$NUMERO_COPIAS" >&2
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

# NUMERO_COPIAS=12 # deberia ser suficiente para casi tres meses (hay meses con 5 semanas)
NUMERO_COPIAS=4 # deberia ser suficiente para casi un mes y medio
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
RETENTION_PREFLIGHT=0
run_second_disk_retention
if ((disk_retention_rc != 0)); then exit 1; fi
if umount /mnt/disco2; then
  disk_mounted=0
else
  echo 'Could not unmount second disk' >&2
  exit 1
fi
echo Fin disco secundario, iniciando limpieza de disco principal
run_local_retention


echo
echo Limpieza terminada a las
date
echo ======================================
if ((image_cleanup_rc != 0 || disk_retention_rc != 0)); then exit 1; fi
exit 0
