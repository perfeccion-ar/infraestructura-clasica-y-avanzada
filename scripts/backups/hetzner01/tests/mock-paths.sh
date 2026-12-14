#!/usr/bin/env bash

# Rewrite host-only paths in scratch copies without changing container paths.
rewrite_backup_paths() {
  local source_file="$1" target_file="$2" scratch="$3" replacement
  replacement=$(printf '%s' "$scratch" | sed 's/[\\&|]/\\&/g')
  sed -e 's|/mnt/disco2/root|__TEST_DISK_ROOT__|g' \
    -e 's|/mnt/disco2|__TEST_MOUNT__|g' \
    -e 's|/root/backup|__TEST_ROOT__/backup|g' \
    -e 's|/root/scripts|__TEST_ROOT__/scripts|g' \
    -e 's|/root/.config|__TEST_ROOT__/.config|g' \
    -e 's|/run/lock|__TEST_LOCK__|g' \
    -e 's|/tmp|__TEST_TMP__|g' \
    -e 's|/snap/bin/lxc|__TEST_LXC__|g' \
    -e "s|__TEST_DISK_ROOT__|$replacement/mnt/disco2/root|g" \
    -e "s|__TEST_MOUNT__|$replacement/mnt/disco2|g" \
    -e "s|__TEST_ROOT__|$replacement/root|g" \
    -e "s|__TEST_LOCK__|$replacement/run/lock|g" \
    -e "s|__TEST_TMP__|$replacement/tmp|g" \
    -e "s|__TEST_LXC__|$replacement/bin/lxc|g" \
    "$source_file" >"$target_file"
}
