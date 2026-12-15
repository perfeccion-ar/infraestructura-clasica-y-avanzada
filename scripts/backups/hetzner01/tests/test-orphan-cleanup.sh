#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
scratch=$(mktemp -d)
trap '/bin/rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/bin" "$scratch/state" "$scratch/tmp" "$scratch/root/backup/dumps" \
  "$scratch/root/.config/hetzner01-backup" "$scratch/mnt/disco2/root/backup/dumps" "$scratch/run/lock"
for service in balancer h hetzner01 j m2 alb05; do
  mkdir -p "$scratch/root/backup/dumps/$service" "$scratch/mnt/disco2/root/backup/dumps/$service"
done
for i in 1 2 3 4; do : >"$scratch/mnt/disco2/root/backup/dumps/balancer/balancer-container-$i"; done
if [[ "${1:-}" == disk-valid || "${1:-}" == disk-unrelated-nouuid || "${1:-}" == disk-conflict ]]; then
  for entry in balancer:balancer-files h:h-container h:h-files h:wordpresshostelbase \
    hetzner01:hetzner01 j:j-container j:j-files j:joomlaeimbase \
    m2:m2-container m2:m2-files m2:moodle2_recuperada_contabo3; do
    service=${entry%%:*}; prefix=${entry#*:}
    : >"$scratch/mnt/disco2/root/backup/dumps/$service/$prefix-2026-01-01.tar.gz"
  done
  for entry in hetzner01:hetzner01 balancer:balancer-files balancer:balancer-container \
    h:h-files h:wordpresshostelbase h:h-container j:j-files j:joomlaeimbase j:j-container \
    m2:m2-files m2:moodle2_recuperada_contabo3 m2:m2-container \
    alb05:alb05-files alb05:camerica alb05:cursos alb05:alb05-container; do
    service=${entry%%:*}; prefix=${entry#*:}
    : >"$scratch/root/backup/dumps/$service/$prefix-2026-01-01.tar.gz"
  done
fi
if [[ "${1:-}" != disk-missing ]]; then
  if [[ "${1:-}" == disk-invalid-uuid ]]; then disk_uuid='bad uuid'; else disk_uuid='1111-2222'; fi
  if [[ "${1:-}" != disk-old-only ]]; then
    printf "BACKUP_DISK_UUID='%s'\nBACKUP_DISK_FSTYPE='ext4'\n" "$disk_uuid" >"$scratch/.env"
  fi
  if [[ "${1:-}" == disk-old-only || "${1:-}" == disk-conflict ]]; then
    printf "BACKUP_DISK_UUID='1111-2222'\nBACKUP_DISK_FSTYPE='ext4'\n" >"$scratch/root/.config/hetzner01-backup/.env"
    if [[ "${1:-}" == disk-conflict ]]; then printf 'return 77\n' >>"$scratch/root/.config/hetzner01-backup/.env"; fi
  fi
fi
if [[ "${1:-}" == disk-symlink ]]; then
  mv "$scratch/mnt/disco2/root/backup/dumps" "$scratch/displaced-dumps"
  mkdir "$scratch/outside"
  ln -s "$scratch/outside" "$scratch/mnt/disco2/root/backup/dumps"
fi
if [[ "${1:-}" == disk-parent-symlink ]]; then
  mv "$scratch/mnt" "$scratch/mnt-real"
  ln -s "$scratch/mnt-real" "$scratch/mnt"
fi

# Only a temporary copy is executed; filesystem and LXD mutations are mocked.
# shellcheck source=/dev/null
source "$script_dir/tests/mock-paths.sh"
rewrite_backup_paths "$script_dir/limpiar.sh" "$scratch/limpiar.sh" "$scratch"
cp "$script_dir/backup-settings.sh" "$scratch/backup-settings.sh"
owned=$(printf '%064d' 1)
other=$(printf '%064d' 2)
unaliased=$(printf '%064d' 3)
shared=$(printf '%064d' 4)
second=$(printf '%064d' 5)
vm=$(printf '%064d' 6)
public=$(printf '%064d' 7)
alias_one='m2-backup-temporal-2026-12-06-14-05-00-AB12CD34'
alias_two='h-backup-temporal-2026-12-06-14-05-00-EF56GH78'
for fingerprint in "$owned" "$other" "$unaliased" "$shared" "$second" "$vm" "$public"; do
  printf 'original-image-%s\n' "$fingerprint" >"$scratch/state/$fingerprint"
done
cat >"$scratch/images.json" <<EOF
[
  {"fingerprint":"$owned","type":"container","public":false,"aliases":[{"name":"$alias_one"}]},
  {"fingerprint":"$other","type":"container","public":false,"aliases":[{"name":"production-image"}]},
  {"fingerprint":"$unaliased","type":"container","public":false,"aliases":[]},
  {"fingerprint":"$shared","type":"container","public":false,"aliases":[{"name":"$alias_two"},{"name":"shared-image"}]},
  {"fingerprint":"$second","type":"container","public":false,"aliases":[{"name":"$alias_two"}]},
  {"fingerprint":"$vm","type":"virtual-machine","public":false,"aliases":[{"name":"$alias_one"}]},
  {"fingerprint":"$public","type":"container","public":true,"aliases":[{"name":"$alias_two"}]},
  {"fingerprint":"bad-fingerprint","type":"container","public":false,"aliases":[{"name":"$alias_one"}]}
]
EOF
cat >"$scratch/changed.json" <<EOF
[{"fingerprint":"$owned","type":"container","public":false,"aliases":[{"name":"$alias_one"},{"name":"new-shared-alias"}]}]
EOF
cat >"$scratch/reassigned.json" <<EOF
[{"fingerprint":"$other","type":"container","public":false,"aliases":[{"name":"$alias_one"}]}]
EOF
if [[ "${1:-}" == reassigned ]]; then
  jq --arg fingerprint "$second" 'map(select(.fingerprint != $fingerprint))' \
    "$scratch/images.json" >"$scratch/images-next.json"
  mv "$scratch/images-next.json" "$scratch/images.json"
fi
if [[ "${1:-}" == coverage ]]; then
  index=10
  for service in certificados alb05 j site-eim balancer; do
    fingerprint=$(printf '%064d' "$index")
    alias="$service-backup-temporal-2026-12-06-14-05-00-AB12CD34"
    printf 'original-image-%s\n' "$fingerprint" >"$scratch/state/$fingerprint"
    jq --arg fingerprint "$fingerprint" --arg alias "$alias" \
      '. += [{fingerprint:$fingerprint,type:"container",public:false,aliases:[{name:$alias}]}]' \
      "$scratch/images.json" >"$scratch/images-next.json"
    mv "$scratch/images-next.json" "$scratch/images.json"
    index=$((index + 1))
  done
fi
if [[ "${1:-}" == real-busy ]]; then
  exec 7>"$scratch/run/lock/bunker4-backup.lock"
  /usr/bin/flock -n 7
fi

cat >"$scratch/bin/mock" <<'EOF'
#!/usr/bin/env bash
name=${0##*/}
if [[ -v ALB05_DB_PASSWORD || -v SITE_EIM_DB_PASSWORD ]]; then : >"$MOCK_SECRET_EXPORT"; fi
printf '%s %s\n' "$name" "$*" >>"$MOCK_LOG"
case "$name" in
  flock) if [[ "$MOCK_CASE" == real-busy ]]; then exec /usr/bin/flock "$@"; fi; [[ "$MOCK_CASE" != busy ]] ;;
  stat) echo '0:600' ;;
  findmnt)
    if [[ "$*" == *'--json'* ]]; then
      case "$MOCK_CASE" in
        disk-preexisting) printf '{"filesystems":[{"target":"/","source":"/dev/root","uuid":"root-uuid","fstype":"ext4"},{"target":"%s","source":"/dev/example","uuid":"other","fstype":"ext4"}]}\n' "$MOCK_MOUNTPOINT" ;;
        disk-descendant-mounted) printf '{"filesystems":[{"target":"/","source":"/dev/root","uuid":"root-uuid","fstype":"ext4"},{"target":"%s/root/backup","source":"/dev/example","uuid":"other","fstype":"ext4"}]}\n' "$MOCK_MOUNTPOINT" ;;
        disk-device-already) echo '{"filesystems":[{"target":"/","source":"/dev/root","uuid":"root-uuid","fstype":"ext4"},{"target":"/other","source":"/dev/example","uuid":"1111-2222","fstype":"ext4"}]}' ;;
        disk-findmnt-error) exit 42 ;;
        disk-invalid-json) echo 'not-json' ;;
        disk-empty-mounts) echo '{"filesystems":[]}' ;;
        disk-no-root) echo '{"filesystems":[{"target":"/snap","source":"/dev/loop0","uuid":null,"fstype":"squashfs"}]}' ;;
        disk-unknown-device) echo '{"filesystems":[{"target":"/","source":"/dev/root","uuid":"root-uuid","fstype":"ext4"},{"target":"/other","source":"/dev/example","uuid":null,"fstype":"ext4"}]}' ;;
        disk-unrelated-nouuid) echo '{"filesystems":[{"target":"/","source":"/dev/root","uuid":"root-uuid","fstype":"ext4"},{"target":"/snap","source":"/dev/loop0","uuid":null,"fstype":"squashfs"}]}' ;;
        *) echo '{"filesystems":[{"target":"/","source":"/dev/root","uuid":"root-uuid","fstype":"ext4"}]}' ;;
      esac
    elif [[ "$*" == *'-o UUID'* ]]; then
      if [[ "$MOCK_CASE" == disk-wrong-uuid ]]; then echo wrong-uuid; else echo 1111-2222; fi
    elif [[ "$*" == *'-o FSTYPE'* ]]; then
      if [[ "$MOCK_CASE" == disk-wrong-fstype ]]; then echo wrongfs; else echo ext4; fi
    else
      [[ "$MOCK_CASE" == disk-preexisting || -f "$MOCK_STATE/mounted" ]]
    fi ;;
  mount)
    [[ "$MOCK_CASE" == disk-* && "$MOCK_CASE" != disk-mount-fail ]] || exit 1
    : >"$MOCK_STATE/mounted"
    if [[ "$MOCK_CASE" == disk-signal ]]; then kill -TERM "$PPID"; fi ;;
  umount) /bin/rm -f -- "$MOCK_STATE/mounted" ;;
  rm) : ;;
  lxc)
    if [[ "$1" == operation && "$2" == list ]]; then
      case "$MOCK_CASE" in
        active) echo '[{"status_code":103}]' ;;
        unknown-ops) echo '[{"status_code":999}]' ;;
        invalid-ops) echo 'not-json' ;;
        active-after)
          if [[ -f "$MOCK_STATE/ops-seen" ]]; then echo '[{"status_code":103}]';
          else : >"$MOCK_STATE/ops-seen"; echo '[{"status_code":200}]'; fi ;;
        *) echo '[{"status_code":200}]' ;;
      esac
    elif [[ "$1" == image && "$2" == list ]]; then
      [[ "$MOCK_CASE" != query-fail ]] || exit 42
      if [[ "$MOCK_CASE" == malformed ]]; then echo 'not-json';
      elif [[ "$MOCK_CASE" == changed && "${3:-}" == "$MOCK_OWNED" ]]; then /bin/cat "$MOCK_CHANGED";
      elif [[ "$MOCK_CASE" == reassigned && "${3:-}" == "$MOCK_OWNED" ]]; then /bin/cat "$MOCK_REASSIGNED";
      else /bin/cat "$MOCK_IMAGES"; fi
    elif [[ "$1" == image && "$2" == rm ]]; then
      [[ "$MOCK_CASE" != delete-fail || "$3" != "$MOCK_OWNED" ]] || exit 42
      /bin/rm -f -- "$MOCK_STATE/$3"
    else
      echo 'Unexpected mocked LXD command' >&2; exit 1
    fi ;;
esac
EOF
chmod +x "$scratch/bin/mock"
for command in flock stat findmnt mount umount rm lxc; do ln -s mock "$scratch/bin/$command"; done
set +e
env -i HOME="$scratch" TMPDIR="$scratch/tmp" PATH="$scratch/bin:/usr/bin:/bin" MOCK_CASE="${1:-}" \
  ALB05_DB_PASSWORD='synthetic-inherited-secret' SITE_EIM_DB_PASSWORD='synthetic-inherited-secret' MOCK_SECRET_EXPORT="$scratch/secret-export" \
  MOCK_LOG="$scratch/commands" MOCK_STATE="$scratch/state" MOCK_IMAGES="$scratch/images.json" \
  MOCK_CHANGED="$scratch/changed.json" MOCK_REASSIGNED="$scratch/reassigned.json" MOCK_OWNED="$owned" MOCK_MOUNTPOINT="$scratch/mnt/disco2" \
  /bin/bash "$scratch/limpiar.sh" >"$scratch/output" 2>&1
rc=$?
set -e
if [[ -e "$scratch/secret-export" ]]; then echo 'Cleanup child inherited a legacy database credential' >&2; exit 1; fi

if [[ "${1:-}" == disk-valid || "${1:-}" == disk-unrelated-nouuid || "${1:-}" == disk-conflict ]]; then
  if [[ "$rc" != 0 ]]; then
    echo 'Validated disk cleanup failed' >&2
    grep '^ERROR:' "$scratch/output" >&2 || :
    exit 1
  fi
else
  [[ "$rc" != 0 ]] || { echo 'Cleanup reported success despite simulated mount failure or lock contention' >&2; exit 1; }
fi
for fingerprint in "$other" "$unaliased" "$shared" "$vm" "$public"; do
  cmp -s <(printf 'original-image-%s\n' "$fingerprint") "$scratch/state/$fingerprint" || { echo 'Unrelated image changed' >&2; exit 1; }
done
if [[ "${1:-}" != disk-valid && "${1:-}" != disk-unrelated-nouuid && "${1:-}" != disk-conflict ]] && grep -q '^rm ' "$scratch/commands"; then echo 'Disk file deletion ran after a rejected mount' >&2; exit 1; fi

case "${1:-}" in
  owned)
    [[ ! -e "$scratch/state/$owned" && ! -e "$scratch/state/$second" ]] || { echo 'Confirmed temporary image was not cleaned' >&2; exit 1; }
    grep -Fq 'Unaliased images were not removed' "$scratch/output" || { echo 'Unidentifiable images were not reported' >&2; exit 1; }
    ;;
  coverage)
    [[ ! -e "$scratch/state/$owned" && ! -e "$scratch/state/$second" ]] || { echo 'Confirmed temporary image was not cleaned' >&2; exit 1; }
    for index in 10 11 12 13 14; do
      fingerprint=$(printf '%064d' "$index")
      [[ ! -e "$scratch/state/$fingerprint" ]] || { echo 'A supported container image was not cleaned' >&2; exit 1; }
    done
    ;;
  delete-fail)
    [[ -e "$scratch/state/$owned" && ! -e "$scratch/state/$second" ]] || { echo 'Image failure did not preserve data and continue' >&2; exit 1; }
    grep -Fq 'Failed to remove temporary backup image' "$scratch/output" || { echo 'Image removal failure was not reported' >&2; exit 1; }
    ;;
  changed)
    [[ -e "$scratch/state/$owned" && ! -e "$scratch/state/$second" ]] || { echo 'Changed aliases were not handled safely' >&2; exit 1; }
    ;;
  disk-valid|disk-unrelated-nouuid|disk-conflict)
    grep -Fq 'mount UUID=1111-2222 ' "$scratch/commands" || { echo 'Cleanup did not mount configured UUID' >&2; exit 1; }
    grep -q '^umount ' "$scratch/commands" || { echo 'Cleanup did not release its mount' >&2; exit 1; }
    ;;
  disk-missing|disk-old-only|disk-invalid-uuid|disk-wrong-uuid|disk-wrong-fstype|disk-preexisting|disk-descendant-mounted|disk-device-already|disk-findmnt-error|disk-invalid-json|disk-empty-mounts|disk-no-root|disk-unknown-device|disk-symlink|disk-parent-symlink|disk-mount-fail|disk-signal)
    if [[ "$1" == disk-wrong-uuid || "$1" == disk-wrong-fstype || "$1" == disk-symlink || "$1" == disk-signal ]]; then
      grep -q '^umount ' "$scratch/commands" || { echo 'Cleanup did not release its rejected mount' >&2; exit 1; }
    fi
    if [[ "$1" == disk-missing || "$1" == disk-old-only || "$1" == disk-invalid-uuid || "$1" == disk-preexisting || "$1" == disk-descendant-mounted || "$1" == disk-device-already || "$1" == disk-findmnt-error || "$1" == disk-invalid-json || "$1" == disk-empty-mounts || "$1" == disk-no-root || "$1" == disk-unknown-device || "$1" == disk-parent-symlink ]]; then
      if grep -q '^mount ' "$scratch/commands"; then echo 'Unexpected mount attempt' >&2; exit 1; fi
      if grep -q '^umount ' "$scratch/commands"; then echo 'Unowned mount was released' >&2; exit 1; fi
    fi
    ;;
  active|unknown-ops|invalid-ops|query-fail|malformed|active-after|busy|real-busy|reassigned)
    for fingerprint in "$owned" "$second"; do
      cmp -s <(printf 'original-image-%s\n' "$fingerprint") "$scratch/state/$fingerprint" || { echo 'Rejected cleanup changed an image' >&2; exit 1; }
    done
    if [[ "$1" == busy || "$1" == real-busy ]] && grep -q '^lxc\|^mount' "$scratch/commands"; then echo 'Busy lock did not stop cleanup' >&2; exit 1; fi
    if [[ "$1" == reassigned ]] && grep -q '^lxc image rm ' "$scratch/commands"; then echo 'Reassigned image alias was deleted' >&2; exit 1; fi
    ;;
  *) echo 'Unknown test case' >&2; exit 2 ;;
esac
echo 'LXD orphan cleanup check passed'
