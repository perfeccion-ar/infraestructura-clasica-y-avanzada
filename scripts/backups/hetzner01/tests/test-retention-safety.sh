#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
scratch=$(mktemp -d)
trap '/bin/rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/bin" "$scratch/tmp" "$scratch/root/.config/hetzner01-backup" \
  "$scratch/root/backup/dumps" "$scratch/mnt/disco2/root/backup/dumps" "$scratch/run/lock" "$scratch/outside"
for service in balancer h hetzner01 j m2 alb05; do
  mkdir -p "$scratch/root/backup/dumps/$service" "$scratch/mnt/disco2/root/backup/dumps/$service"
done
printf "BACKUP_DISK_UUID='1111-2222'\nBACKUP_DISK_FSTYPE='ext4'\n" >"$scratch/root/.config/hetzner01-backup/.env"
# shellcheck source=/dev/null
source "$script_dir/tests/mock-paths.sh"
rewrite_backup_paths "$script_dir/limpiar.sh" "$scratch/limpiar.sh" "$scratch"
cp "$script_dir/backup-settings.sh" "$scratch/backup-settings.sh"
target="$scratch/mnt/disco2/root/backup/dumps/balancer"
for day in 01 02 03 04; do printf 'known-good-%s\n' "$day" >"$target/balancer-container-2026-01-$day.tar.gz"; done
for day in 01 02 03 04 05; do printf 'host-good-%s\n' "$day" >"$scratch/root/backup/dumps/hetzner01/hetzner01-2026-01-$day.tar.gz"; done
for entry in balancer:balancer-files h:h-container h:h-files h:wordpresshostelbase \
  hetzner01:hetzner01 j:j-container j:j-files j:joomlaeimbase \
  m2:m2-container m2:m2-files m2:moodle2_recuperada_contabo3; do
  service=${entry%%:*}; prefix=${entry#*:}
  : >"$scratch/mnt/disco2/root/backup/dumps/$service/$prefix-2026-01-01.tar.gz"
done
for entry in balancer:balancer-files balancer:balancer-container \
  h:h-files h:wordpresshostelbase h:h-container j:j-files j:joomlaeimbase j:j-container \
  m2:m2-files m2:moodle2_recuperada_contabo3 m2:m2-container \
  alb05:alb05-files alb05:camerica alb05:cursos alb05:alb05-container; do
  service=${entry%%:*}; prefix=${entry#*:}
  : >"$scratch/root/backup/dumps/$service/$prefix-2026-01-01.tar.gz"
done
if [[ "${1:-}" == space ]]; then
  mv "$target/balancer-container-2026-01-01.tar.gz" "$target/"$'balancer-container-2026-01-01 space\nname.tar.gz'
fi
if [[ "${1:-}" == symlink-file ]]; then
  printf 'outside-data\n' >"$scratch/outside/sentinel"
  ln -s "$scratch/outside/sentinel" "$target/balancer-container-0000-link"
fi
if [[ "${1:-}" == late-symlink ]]; then
  printf 'outside-data\n' >"$scratch/outside/sentinel"
  ln -s "$scratch/outside/sentinel" "$scratch/root/backup/dumps/alb05/alb05-container-0000-link"
fi
if [[ "${1:-}" == symlink-directory ]]; then
  mv "$target" "$scratch/original-balancer"
  ln -s "$scratch/outside" "$target"
  for day in 01 02 03 04; do printf 'outside-data\n' >"$scratch/outside/balancer-container-2026-01-$day.tar.gz"; done
fi
if [[ "${1:-}" == outside ]]; then
  for day in 01 02 03 04; do printf 'outside-data\n' >"$scratch/outside/balancer-container-2026-01-$day.tar.gz"; done
  sed -i "0,/^DIRECTORIO_BACKUP=/s|^DIRECTORIO_BACKUP=.*|DIRECTORIO_BACKUP=\"$scratch/outside\"|" "$scratch/limpiar.sh"
fi
if [[ "${1:-}" == empty ]]; then /bin/rm -f -- "$target"/*; fi
if [[ "${1:-}" == unproven ]]; then
  for root in "$scratch/root/backup/dumps" "$scratch/mnt/disco2/root/backup/dumps"; do
    for prefix in m2-files m2-container moodle2_recuperada_contabo3; do
      for suffix in AAAAAAAA BBBBBBBB CCCCCCCC DDDDDDDD; do
        printf '%s-%s\n' "$prefix" "$suffix" >"$root/m2/$prefix-2026-01-02_03-04-05-$suffix.tgz"
      done
    done
  done
  printf 'unexpected-mask\n' >"$scratch/root/backup/dumps/m2/README.keep"
  /bin/ln "$scratch/root/backup/dumps/m2/m2-files-2026-01-02_03-04-05-AAAAAAAA.tgz" \
    "$scratch/root/backup/dumps/m2/m2-files-hardlink.tgz"
  before_hardlink=$(/usr/bin/stat -c '%i:%h' "$scratch/root/backup/dumps/m2/m2-files-hardlink.tgz")
fi
/usr/bin/find "$scratch/root/backup/dumps" "$scratch/mnt/disco2/root/backup/dumps" -type f -print0 |
  /usr/bin/sort -z | /usr/bin/xargs -0 /usr/bin/sha256sum >"$scratch/before-hashes"

cat >"$scratch/bin/mock" <<'EOF'
#!/usr/bin/env bash
name=${0##*/}
case "$name" in
  stat) echo '0:600' ;;
  flock) : ;;
  findmnt)
    if [[ "$*" == *'--json'* ]]; then echo '{"filesystems":[{"target":"/","source":"/dev/root","uuid":"root-uuid","fstype":"ext4"}]}';
    elif [[ "$*" == *'-o UUID'* ]]; then echo 1111-2222;
    elif [[ "$*" == *'-o FSTYPE'* ]]; then echo ext4;
    else exit 1; fi ;;
  mount) : ;;
  umount) : ;;
  lxc)
    if [[ "$1" == operation && "$2" == list ]]; then echo '[{"status_code":200}]';
    elif [[ "$1" == image && "$2" == list ]]; then echo '[]';
    else echo 'Unexpected LXD command' >&2; exit 1; fi ;;
  find)
    if [[ "$MOCK_CASE" == find-error && "$1" == "$MOCK_TARGET" ]]; then exit 42; fi
    exec /usr/bin/find "$@" ;;
  sort)
    [[ "$MOCK_CASE" != sort-error ]] || exit 42
    exec /usr/bin/sort "$@" ;;
  rm)
    for argument in "$@"; do
      case "$argument" in
        --|-*) ;;
        "$MOCK_SCRATCH"/*)
          if [[ "$MOCK_CASE" == rm-error && "$argument" == "$MOCK_SCRATCH/tmp/bunker4-retention."* && ! -f "$MOCK_SCRATCH/rm-failed" ]]; then
            : >"$MOCK_SCRATCH/rm-failed"; exit 42
          fi
          /bin/rm -f -- "$argument" ;;
        *) echo 'Refused non-scratch deletion' >&2; exit 99 ;;
      esac
    done ;;
esac
EOF
chmod +x "$scratch/bin/mock"
for command in stat flock findmnt mount umount lxc find sort rm; do ln -s mock "$scratch/bin/$command"; done
set +e
env -i HOME="$scratch" TMPDIR="$scratch/tmp" PATH="$scratch/bin:/usr/bin:/bin" \
  MOCK_CASE="${1:-}" MOCK_TARGET="$target" MOCK_SCRATCH="$scratch" \
  /bin/bash "$scratch/limpiar.sh" >"$scratch/output" 2>&1
rc=$?
set -e
/usr/bin/find "$scratch/root/backup/dumps" "$scratch/mnt/disco2/root/backup/dumps" -type f -print0 |
  /usr/bin/sort -z | /usr/bin/xargs -0 /usr/bin/sha256sum >"$scratch/after-hashes"
cmp -s "$scratch/before-hashes" "$scratch/after-hashes" || { echo 'Backup inventory or contents changed' >&2; exit 1; }

case "${1:-}" in
  unproven)
    [[ "$rc" == 0 ]] || { echo 'Conservative retention reported failure' >&2; exit 1; }
    [[ "$(/usr/bin/stat -c '%i:%h' "$scratch/root/backup/dumps/m2/m2-files-hardlink.tgz")" == "$before_hardlink" ]] || { echo 'Hardlink identity changed' >&2; exit 1; }
    grep -Fxq 'unexpected-mask' "$scratch/root/backup/dumps/m2/README.keep" || { echo 'Unexpected-mask file changed' >&2; exit 1; }
    for day in 01 02 03 04; do grep -Fxq "known-good-$day" "$target/balancer-container-2026-01-$day.tar.gz" || { echo 'Unproven second-disk backup changed' >&2; exit 1; }; done
    for day in 01 02 03 04 05; do grep -Fxq "host-good-$day" "$scratch/root/backup/dumps/hetzner01/hetzner01-2026-01-$day.tar.gz" || { echo 'Unproven local backup changed' >&2; exit 1; }; done
    grep -Fq 'Retention skipped: complete-set provenance is unavailable' "$scratch/output" || { echo 'Manual review warning missing' >&2; exit 1; }
    grep -Fq "$target/balancer-container-*" "$scratch/output" || { echo 'Affected second-disk family missing from warning' >&2; exit 1; }
    grep -Fq "$scratch/root/backup/dumps/hetzner01/hetzner01*" "$scratch/output" || { echo 'Affected local family missing from warning' >&2; exit 1; }
    ;;
  normal|space)
    [[ "$rc" == 0 ]] || { echo 'Valid retention reported failure' >&2; exit 1; }
    if [[ "$1" == space ]]; then
      oldest="$target/"$'balancer-container-2026-01-01 space\nname.tar.gz'
    else
      oldest="$target/balancer-container-2026-01-01.tar.gz"
    fi
    grep -Fxq 'known-good-01' "$oldest" || { echo 'Oldest unproven file changed' >&2; exit 1; }
    for day in 02 03 04; do grep -Fxq "known-good-$day" "$target/balancer-container-2026-01-$day.tar.gz" || { echo 'Retained file changed' >&2; exit 1; }; done
    for day in 01 02 03 04 05; do grep -Fxq "host-good-$day" "$scratch/root/backup/dumps/hetzner01/hetzner01-2026-01-$day.tar.gz" || { echo 'Retained host file changed' >&2; exit 1; }; done
    grep -Fq 'Retention skipped: complete-set provenance is unavailable' "$scratch/output" || { echo 'Manual review warning missing' >&2; exit 1; }
    ;;
  symlink-file|symlink-directory|outside|find-error|sort-error|rm-error|late-symlink)
    [[ "$rc" != 0 ]] || { echo 'Unsafe retention condition reported success' >&2; exit 1; }
    if [[ "$1" == symlink-file ]]; then
      grep -Fxq 'outside-data' "$scratch/outside/sentinel" || { echo 'Symlink target changed' >&2; exit 1; }
      [[ -L "$target/balancer-container-0000-link" ]] || { echo 'Matching symlink was removed' >&2; exit 1; }
    fi
    if [[ "$1" == late-symlink ]]; then
      grep -Fxq 'outside-data' "$scratch/outside/sentinel" || { echo 'Late symlink target changed' >&2; exit 1; }
      [[ -L "$scratch/root/backup/dumps/alb05/alb05-container-0000-link" ]] || { echo 'Late matching symlink was removed' >&2; exit 1; }
    fi
    if [[ "$1" == symlink-directory || "$1" == outside ]]; then
      for day in 01 02 03 04; do grep -Fxq 'outside-data' "$scratch/outside/balancer-container-2026-01-$day.tar.gz" || { echo 'Outside data changed' >&2; exit 1; }; done
    else
      for day in 01 02 03 04; do grep -Fxq "known-good-$day" "$target/balancer-container-2026-01-$day.tar.gz" || { echo 'Rejected retention changed data' >&2; exit 1; }; done
    fi
    for day in 01 02 03 04 05; do grep -Fxq "host-good-$day" "$scratch/root/backup/dumps/hetzner01/hetzner01-2026-01-$day.tar.gz" || { echo 'Rejected retention changed another family' >&2; exit 1; }; done
    ;;
  empty)
    [[ "$rc" != 0 ]] || { echo 'Empty retention mask reported success' >&2; exit 1; }
    grep -Fq 'No files match retention mask' "$scratch/output" || { echo 'Empty retention mask was not reported' >&2; exit 1; }
    for day in 01 02 03 04 05; do grep -Fxq "host-good-$day" "$scratch/root/backup/dumps/hetzner01/hetzner01-2026-01-$day.tar.gz" || { echo 'Rejected retention changed another family' >&2; exit 1; }; done
    ;;
  *) echo 'Unknown test case' >&2; exit 2 ;;
esac
if find "$scratch/tmp" -maxdepth 1 -name 'bunker4-retention.*' -print | grep -q .; then
  echo 'Temporary retention inventory remains' >&2; exit 1
fi
echo 'Retention safety check passed'
