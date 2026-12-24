#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
scratch=$(mktemp -d)
trap '/bin/rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/bin" "$scratch/tmp" "$scratch/home" "$scratch/root/scripts" \
  "$scratch/root/.config/hetzner01-backup" "$scratch/root/backup/dumps" \
  "$scratch/run/lock" "$scratch/mnt/disco2/root/backup/dumps"

# Execute only a temporary copy with local paths redirected and external effects mocked.
# shellcheck source=/dev/null
source "$script_dir/tests/mock-paths.sh"
rewrite_backup_paths "$script_dir/backup.sh" "$scratch/backup.sh" "$scratch"
cp "$script_dir/backup-settings.sh" "$scratch/backup-settings.sh"
cp "$script_dir/limpiar.sh" "$scratch/limpiar.sh"
cp "$script_dir/env.example" "$scratch/env.example"
for name in certificados alb05 j h m2 balancer hetzner01; do
  mkdir -p "$scratch/root/backup/dumps/$name"
done
printf 'synthetic archive content\n' >"$scratch/archive-content"
/bin/tar -czf "$scratch/archive.tar.gz" -C "$scratch" archive-content

cat >"$scratch/bin/mock" <<'EOF'
#!/usr/bin/env bash
name=${0##*/}
if [[ -v ALB05_DB_PASSWORD || -v SITE_EIM_DB_PASSWORD ]]; then : >"$MOCK_SECRET_EXPORT"; fi
printf '%s\n' "$name" >>"$MOCK_COMMAND_NAMES"
if [[ "$name" == findmnt || "$name" == mount || "$name" == umount || "$name" == rsync ]]; then
  printf '%s %s\n' "$name" "$*" >>"$MOCK_DISK_LOG"
fi
case "$name" in
  mail)
    if [[ -v ALB05_DB_PASSWORD || -v SITE_EIM_DB_PASSWORD ]]; then : >"$MOCK_SECRET_EXPORT"; fi
    printf '%s\n' "$2" >>"$MOCK_MAIL_CALLS"
    printf '%s\n' "$3" >>"$MOCK_MAIL_RECIPIENTS"
    /bin/cat >"$MOCK_MAIL_BODY"
    [[ "${MOCK_MAIL_FAIL:-0}" != 1 ]] ;;
  stat) if [[ "${1:-}" == -c && "${2:-}" == '%h' ]]; then exec /usr/bin/stat "$@"; else echo '0:600'; fi ;;
  df)
    if [[ "$*" == "--output=avail -B1 $MOCK_MOUNTPOINT" ]]; then printf 'Avail\n99999999999\n'; exit 0; fi
    [[ "$*" == '--output=avail -B1 /' ]] || exit 90
    case "$MOCK_CASE" in
      root-space-low) printf 'Avail\n19999999999\n' ;;
      root-space-boundary) printf 'Avail\n21474836480\n' ;;
      root-space-invalid) printf 'Avail\nnot-a-number\n' ;;
      root-space-error) exit 42 ;;
      root-space-above) printf 'Avail\n21474836481\n' ;;
      root-space-zero) printf 'Avail\n0\n' ;;
      root-space-negative) printf 'Avail\n-1\n' ;;
      root-space-huge) printf 'Avail\n9999999999999999999\n' ;;
      root-space-multiline) printf 'Avail\n21474836481\n21474836482\n' ;;
      root-space-empty) printf 'Avail\n' ;;
      *) printf 'Avail\n99999999999\n' ;;
    esac ;;
  findmnt)
    if [[ "$*" == *'--json'* ]]; then
      case "$MOCK_CASE" in
        disk-findmnt-error) exit 42 ;;
        disk-invalid-json) echo 'not-json' ;;
        disk-empty-mounts) echo '{"filesystems":[]}' ;;
        disk-no-root) echo '{"filesystems":[{"target":"/snap","source":"/dev/loop0","uuid":null,"fstype":"squashfs"}]}' ;;
        disk-preexisting) printf '{"filesystems":[{"target":"/","source":"/dev/root","uuid":"root-uuid","fstype":"ext4"},{"target":"%s","source":"/dev/example","uuid":"other","fstype":"ext4"}]}\n' "$MOCK_MOUNTPOINT" ;;
        disk-descendant-mounted) printf '{"filesystems":[{"target":"/","source":"/dev/root","uuid":"root-uuid","fstype":"ext4"},{"target":"%s/root/backup","source":"/dev/example","uuid":"other","fstype":"ext4"}]}\n' "$MOCK_MOUNTPOINT" ;;
        disk-device-already) echo '{"filesystems":[{"target":"/","source":"/dev/root","uuid":"root-uuid","fstype":"ext4"},{"target":"/other","source":"/dev/example","uuid":"1111-2222","fstype":"ext4"}]}' ;;
        disk-unknown-device) echo '{"filesystems":[{"target":"/","source":"/dev/root","uuid":"root-uuid","fstype":"ext4"},{"target":"/other","source":"/dev/example","uuid":null,"fstype":"ext4"}]}' ;;
        disk-unrelated-nouuid) echo '{"filesystems":[{"target":"/","source":"/dev/root","uuid":"root-uuid","fstype":"ext4"},{"target":"/snap","source":"/dev/loop0","uuid":null,"fstype":"squashfs"}]}' ;;
        *) echo '{"filesystems":[{"target":"/","source":"/dev/root","uuid":"root-uuid","fstype":"ext4"}]}' ;;
      esac
    elif [[ "$*" == *'-o UUID'* ]]; then
      if [[ "$MOCK_CASE" == disk-wrong-uuid ]]; then echo wrong-uuid; else echo 1111-2222; fi
    elif [[ "$*" == *'-o FSTYPE'* ]]; then
      if [[ "$MOCK_CASE" == disk-wrong-fstype ]]; then echo wrongfs; else echo ext4; fi
    elif [[ "$*" == *' -S '* ]]; then
      [[ "$MOCK_CASE" == disk-device-already ]]
    else
      [[ "$MOCK_CASE" == disk-preexisting || -f "$MOCK_MOUNTED" ]]
    fi ;;
  mount)
    [[ "$MOCK_CASE" != disk-mount-fail ]] || exit 42
    : >"$MOCK_MOUNTED"
    if [[ "$MOCK_CASE" == disk-signal ]]; then kill -TERM "$PPID"; fi ;;
  umount) /bin/rm -f -- "$MOCK_MOUNTED" ;;
  rsync)
    for argument in "$@"; do
      case "$argument" in
        --files-from=*)
          list=${argument#--files-from=}
          source_root=${@: -2:1}
          target_root=${@: -1}
          [[ "$target_root" == "$MOCK_MOUNTPOINT/root/backup/" ]] || exit 90
          while IFS= read -r -d '' relative; do
            /bin/mkdir -p -- "${target_root%/}/${relative%/*}"
            /bin/cp -- "${source_root%/}/$relative" "${target_root%/}/$relative"
          done <"$list" ;;
      esac
    done ;;
  jq) if [[ "${1:-}" == -e ]]; then exec /usr/bin/jq "$@"; else /bin/cat >/dev/null; fi ;;
  lxc)
    if [[ "$1" == exec && "${4:-}" == mktemp ]]; then printf '%s/bunker4-%s-files-AB12CD34\n' "$MOCK_TMP" "$2";
    elif [[ "$1" == file && "${2:-}" == pull ]]; then /bin/cat "$MOCK_ARCHIVE";
    elif [[ "$1" == image && "${2:-}" == export ]]; then /bin/cp "$MOCK_ARCHIVE" "$4.tar.gz";
    elif [[ "$1" == list && "${2:-}" == --format=json ]]; then echo '[]';
    elif [[ "$1" == list ]]; then echo STOPPED;
    else echo synthetic; fi ;;
  tar) if [[ "${1:-}" == -tzf ]]; then exec /bin/tar "$@"; else /bin/cp "$MOCK_ARCHIVE" "$2"; fi ;;
  mkdir) exec /bin/mkdir "$@" ;;
  sync) : ;;
  flock) [[ "${MOCK_LOCK_FAIL:-0}" != 1 ]] ;;
  ssh)
    if [[ "$*" == *' df -Pk /home' ]]; then
      printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\nstorage 200000000 100000000 99999999 50%% /home\n'
    else printf 'synthetic-sensitive-log-marker\n'; fi ;;
  timeout) [[ "${1:-}" == 20s ]] || exit 90; shift; exec "$@" ;;
  *) : ;;
esac
EOF
chmod +x "$scratch/bin/mock"
for command in mail stat df findmnt jq lxc tar mkdir mount umount scp ssh rsync flock systemctl timeout sync; do
  ln -s mock "$scratch/bin/$command"
done

if [[ "${1:-}" != missing && "${1:-}" != old-only ]]; then
  cat >"$scratch/.env" <<'EOF'
ALB05_DB_PASSWORD='synthetic'
printf 'synthetic-secret-must-not-be-logged\n'
EOF
  if [[ "${1:-}" != disk-missing ]]; then
    if [[ "${1:-}" == disk-invalid-uuid ]]; then disk_uuid='bad uuid'; else disk_uuid='1111-2222'; fi
    printf "BACKUP_DISK_UUID='%s'\nBACKUP_DISK_FSTYPE='ext4'\n" "$disk_uuid" >>"$scratch/.env"
  fi
  if [[ "${1:-}" == signal ]]; then
    printf 'kill -TERM $$\n' >>"$scratch/.env"
  fi
  if [[ "${1:-}" == config-fail ]]; then
    printf 'return 77\n' >>"$scratch/.env"
  fi
  if [[ "${1:-}" == failed-legacy-secret ]]; then
    printf "export ALB05_DB_PASSWORD='synthetic-failed-secret'\nexport SITE_EIM_DB_PASSWORD='synthetic-failed-secret'\nreturn 77\n" >>"$scratch/.env"
  fi
  if [[ "${1:-}" == missing-alb ]]; then
    printf "ALB05_DB_PASSWORD=''\n" >>"$scratch/.env"
  fi
fi
if [[ "${1:-}" == old-only || "${1:-}" == conflict ]]; then
  printf "ALB05_DB_PASSWORD='synthetic old'\nBACKUP_DISK_UUID='1111-2222'\nBACKUP_DISK_FSTYPE='ext4'\n" >"$scratch/root/.config/hetzner01-backup/.env"
  if [[ "${1:-}" == conflict ]]; then printf 'return 77\n' >>"$scratch/root/.config/hetzner01-backup/.env"; fi
fi
if [[ "${1:-}" == disk-symlink ]]; then
  /bin/rmdir "$scratch/mnt/disco2/root/backup/dumps"
  mkdir "$scratch/outside"
  ln -s "$scratch/outside" "$scratch/mnt/disco2/root/backup/dumps"
fi
if [[ "${1:-}" == disk-parent-symlink ]]; then
  mv "$scratch/mnt" "$scratch/mnt-real"
  ln -s "$scratch/mnt-real" "$scratch/mnt"
fi
if [[ "${1:-}" == log-init ]]; then
  printf 'unchanged\n' >"$scratch/log-blocker"
  sed -e "s|LOG_DIR=\"$scratch/root/scripts\"|LOG_DIR=\"$scratch/log-blocker\"|" \
    -e "s|LOG_DIR=\"$scratch/tmp\"|LOG_DIR=\"$scratch/log-blocker\"|" \
    "$scratch/backup.sh" >"$scratch/rewritten.sh"
  mv "$scratch/rewritten.sh" "$scratch/backup.sh"
fi
if [[ "${1:-}" == helper-missing ]]; then /bin/rm -f -- "$scratch/backup-settings.sh"; fi
: >"$scratch/disk-log"
set +e
env -i HOME="$scratch/home" TMPDIR="$scratch/tmp" PATH="$scratch/bin:/usr/bin:/bin" \
  ALB05_DB_PASSWORD='synthetic-inherited-secret' SITE_EIM_DB_PASSWORD='synthetic-inherited-secret' \
  MOCK_MAIL_CALLS="$scratch/mail-calls" MOCK_MAIL_BODY="$scratch/mail-body" \
  MOCK_MAIL_RECIPIENTS="$scratch/mail-recipients" \
  MOCK_ARCHIVE="$scratch/archive.tar.gz" MOCK_TMP="$scratch/tmp" \
  MOCK_CASE="${1:-}" MOCK_DISK_LOG="$scratch/disk-log" MOCK_COMMAND_NAMES="$scratch/command-names" MOCK_SECRET_EXPORT="$scratch/secret-export" MOCK_MOUNTED="$scratch/mounted" MOCK_MOUNTPOINT="$scratch/mnt/disco2" \
  MOCK_MAIL_FAIL="$([[ "${1:-}" == mail-fail ]] && echo 1 || echo 0)" \
  MOCK_LOCK_FAIL="$([[ "${1:-}" == lock ]] && echo 1 || echo 0)" \
  /bin/bash "$scratch/backup.sh" >"$scratch/output" 2>&1
rc=$?
set -e

[[ -f "$scratch/mail-calls" ]] || { echo 'No notification was attempted' >&2; exit 1; }
[[ $(wc -l <"$scratch/mail-calls") == 1 ]] || { echo 'Expected exactly one notification' >&2; exit 1; }
grep -Fxq 'sergio@eim.esc.edu.ar' "$scratch/mail-recipients" || { echo 'Incorrect notification recipient' >&2; exit 1; }
case "${1:-}" in
  missing|helper-missing|old-only|signal|config-fail|failed-legacy-secret)
    expected=78
    [[ "$1" != signal ]] || expected=143
    [[ "$rc" == "$expected" ]] || { echo 'Unexpected initialization exit code' >&2; exit 1; }
    grep -Fq '[ERROR]' "$scratch/mail-calls" || { echo 'Missing error subject' >&2; exit 1; }
    grep -Fqi 'initialization' "$scratch/mail-body" || { echo 'Missing initialization failure in email' >&2; exit 1; }
    ;;
  root-space-low|root-space-boundary|root-space-invalid|root-space-error|root-space-zero|root-space-negative|root-space-huge|root-space-multiline|root-space-empty)
    [[ "$rc" != 0 ]] || { echo 'Unsafe root capacity reported success' >&2; exit 1; }
    grep -Fq '[ERROR]' "$scratch/mail-calls" || { echo 'Root capacity error email missing' >&2; exit 1; }
    grep -Fqi 'root filesystem space' "$scratch/mail-body" || { echo 'Root capacity error missing from email' >&2; exit 1; }
    if grep -Eq '^(lxc|ssh|mount|rsync)$' "$scratch/command-names"; then echo 'Backup continued despite unsafe root capacity' >&2; exit 1; fi
    if find "$scratch/root/scripts" -maxdepth 1 -name 'backup-*.log' -print | grep -q .; then echo 'Root capacity failure created a backup log' >&2; exit 1; fi
    ;;
  log-init)
    [[ "$rc" == 70 ]] || { echo 'Unexpected log initialization exit code' >&2; exit 1; }
    grep -Fq '[ERROR]' "$scratch/mail-calls" || { echo 'Missing error subject' >&2; exit 1; }
    grep -Fq 'Could not initialize backup log files' "$scratch/mail-body" || { echo 'Missing log failure in email' >&2; exit 1; }
    grep -Fxq 'unchanged' "$scratch/log-blocker" || { echo 'Log failure changed existing data' >&2; exit 1; }
    ;;
  lock)
    [[ "$rc" != 0 ]] || { echo 'Lock failure reported success' >&2; exit 1; }
    grep -Fq '[ERROR]' "$scratch/mail-calls" || { echo 'Missing error subject' >&2; exit 1; }
    grep -Fq 'Another backup process already holds the lock' "$scratch/mail-body" || { echo 'Missing lock failure in email' >&2; exit 1; }
    ;;
  mail-fail)
    [[ "$rc" != 0 ]] || { echo 'Mail failure reported success' >&2; exit 1; }
    grep -Fq 'summary email failed' "$scratch/output" || { echo 'Mail failure was not reported' >&2; exit 1; }
    ;;
  disk-missing|disk-invalid-uuid|disk-wrong-uuid|disk-wrong-fstype|disk-preexisting|disk-descendant-mounted|disk-device-already|disk-findmnt-error|disk-invalid-json|disk-empty-mounts|disk-no-root|disk-unknown-device|disk-symlink|disk-parent-symlink|disk-mount-fail|disk-signal)
    [[ "$rc" != 0 ]] || { echo 'Disk failure reported success' >&2; exit 1; }
    grep -Fq '[ERROR]' "$scratch/mail-calls" || { echo 'Missing disk error notification' >&2; exit 1; }
    if grep -q '^rsync ' "$scratch/disk-log"; then echo 'Disk copy ran after identity failure' >&2; exit 1; fi
    if [[ "$1" == disk-wrong-uuid || "$1" == disk-wrong-fstype || "$1" == disk-symlink || "$1" == disk-signal ]]; then
      grep -q '^umount ' "$scratch/disk-log" || { echo 'Disk mounted by backup was not released' >&2; exit 1; }
    fi
    if [[ "$1" == disk-preexisting || "$1" == disk-descendant-mounted || "$1" == disk-device-already || "$1" == disk-missing || "$1" == disk-invalid-uuid || "$1" == disk-findmnt-error || "$1" == disk-invalid-json || "$1" == disk-empty-mounts || "$1" == disk-no-root || "$1" == disk-unknown-device || "$1" == disk-parent-symlink ]]; then
      if grep -q '^mount ' "$scratch/disk-log"; then echo 'Unexpected mount attempt' >&2; exit 1; fi
      if grep -q '^umount ' "$scratch/disk-log"; then echo 'Unowned mount was released' >&2; exit 1; fi
    fi
    ;;
  success|missing-alb|conflict|disk-unrelated-nouuid|root-space-above)
    [[ "$rc" == 0 ]] || { echo 'Successful mock run failed' >&2; exit 1; }
    grep -Fq '[OK]' "$scratch/mail-calls" || { echo 'Missing success subject' >&2; exit 1; }
    grep -Fq 'synthetic-sensitive-log-marker' "$scratch/output" || { echo 'Log marker was not exercised' >&2; exit 1; }
    if grep -Fq 'synthetic-sensitive-log-marker' "$scratch/mail-body"; then
      echo 'Full command output leaked into email' >&2; exit 1
    fi
    run_log=$(find "$scratch/root/scripts" -maxdepth 1 -type f -name 'backup-*.log' -print -quit)
    [[ -n "$run_log" ]] || { echo 'Local run log was not retained' >&2; exit 1; }
    grep -Fq 'Full log:' "$scratch/mail-body" || { echo 'Email omitted local log reference' >&2; exit 1; }
    grep -Fq 'synthetic-sensitive-log-marker' "$run_log" || { echo 'Local run log omitted command output' >&2; exit 1; }
    grep -Fq 'mount UUID=1111-2222 ' "$scratch/disk-log" || { echo 'Disk was not mounted by configured UUID' >&2; exit 1; }
    grep -q '^rsync ' "$scratch/disk-log" || { echo 'Validated disk was not synchronized' >&2; exit 1; }
    grep -q '^umount ' "$scratch/disk-log" || { echo 'Validated disk was not released' >&2; exit 1; }
    if [[ "$1" == missing-alb ]] && ! grep -Fxq 'lxc' "$scratch/command-names"; then
      echo 'Passwordless backup did not start' >&2; exit 1
    fi
    ;;
  *) echo 'Unknown test case' >&2; exit 2 ;;
esac
if grep -Fq 'synthetic-secret-must-not-be-logged' "$scratch/output" "$scratch/mail-body"; then
  echo 'Configuration output leaked to logs or email' >&2; exit 1
fi
if [[ -e "$scratch/secret-export" ]]; then
  echo 'Notification inherited a legacy database credential' >&2; exit 1
fi
echo 'Cron notification check passed'
