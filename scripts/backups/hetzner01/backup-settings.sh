#!/usr/bin/env bash

# Load the shared root-only settings without exposing configuration output.
load_backup_settings() {
  local env_file="$1" metadata mode

  unset ALB05_DB_PASSWORD SITE_EIM_DB_PASSWORD
  if [[ -L "$env_file" || ! -f "$env_file" ]]; then
    printf 'ERROR: backup .env file is missing or is a symlink\n' >&2
    return 1
  fi
  metadata=$(stat -c '%u:%a' -- "$env_file") || return 1
  if [[ ! "$metadata" =~ ^0:([0-7]{3,4})$ ]]; then
    printf 'ERROR: backup .env file must be owned by root\n' >&2
    return 1
  fi
  mode="${BASH_REMATCH[1]}"
  if (((8#$mode & 077) != 0 || (8#$mode & 07000) != 0)); then
    printf 'ERROR: backup .env file must be accessible only to root\n' >&2
    return 1
  fi

  unset BACKUP_DISK_UUID BACKUP_DISK_FSTYPE
  if ! source "$env_file" >/dev/null 2>&1; then
    unset ALB05_DB_PASSWORD SITE_EIM_DB_PASSWORD
    printf 'ERROR: could not load backup .env file\n' >&2
    return 1
  fi
  export -n ALB05_DB_PASSWORD SITE_EIM_DB_PASSWORD BACKUP_DISK_UUID BACKUP_DISK_FSTYPE
}

validate_backup_disk_settings() {
  if [[ ! "${BACKUP_DISK_UUID:-}" =~ ^[[:alnum:]][[:alnum:].:_-]*$ ||
        ! "${BACKUP_DISK_FSTYPE:-}" =~ ^[[:alnum:]][[:alnum:].+_-]*$ ]]; then
    printf 'ERROR: a valid backup disk UUID and filesystem type are required\n' >&2
    return 1
  fi
}

backup_disk_available() {
  local mountpoint="$1" mounts canonical
  [[ -d "$mountpoint" && ! -L "$mountpoint" ]] || return 1
  canonical=$(realpath -e -- "$mountpoint") || return 1
  [[ "$canonical" == "$mountpoint" ]] || return 1
  if ! mounts=$(findmnt --json --list --output TARGET,SOURCE,UUID,FSTYPE); then
    printf 'ERROR: could not inspect mounted filesystems\n' >&2
    return 1
  fi
  if ! jq -e --arg mountpoint "$mountpoint" --arg uuid "$BACKUP_DISK_UUID" --arg fstype "$BACKUP_DISK_FSTYPE" '
    if type != "object" or (.filesystems | type) != "array" then false else
      any(.filesystems[]; type == "object" and .target == "/") and all(.filesystems[];
        if type != "object" or (.target | type) != "string" or (.source | type) != "string" or (.fstype | type) != "string" then false
        elif .uuid != null and (.uuid | type) != "string" then false
        elif (.source | startswith("/dev/")) and .uuid == null and .fstype == $fstype then false
        else (.target != $mountpoint) and ((.target | startswith($mountpoint + "/")) | not) and (.uuid != $uuid) end)
    end
  ' <<<"$mounts" >/dev/null; then
    printf 'ERROR: disk or mountpoint is in use, or mount information is incomplete\n' >&2
    return 1
  fi
}

verify_backup_mount() {
  local mountpoint="$1" actual_uuid actual_fstype directory canonical
  [[ -d "$mountpoint" && ! -L "$mountpoint" ]] || return 1
  actual_uuid=$(findmnt -rn -M "$mountpoint" -o UUID) || return 1
  actual_fstype=$(findmnt -rn -M "$mountpoint" -o FSTYPE) || return 1
  [[ "$actual_uuid" == "$BACKUP_DISK_UUID" && "$actual_fstype" == "$BACKUP_DISK_FSTYPE" ]] || return 1
  for directory in "$mountpoint" "$mountpoint/root" "$mountpoint/root/backup" "$mountpoint/root/backup/dumps"; do
    [[ -d "$directory" && ! -L "$directory" ]] || return 1
    canonical=$(realpath -e -- "$directory") || return 1
    [[ "$canonical" == "$directory" ]] || return 1
  done
}
