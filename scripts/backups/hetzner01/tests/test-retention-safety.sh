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
printf "BACKUP_DISK_UUID='1111-2222'\nBACKUP_DISK_FSTYPE='ext4'\n" >"$scratch/.env"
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
if [[ "${1:-}" == ordered-* ]]; then
  for disk in primary second; do
    root="$scratch/root/backup/dumps"
    [[ "$disk" != second ]] || root="$scratch/mnt/disco2/root/backup/dumps"
    service_dir="$root/hetzner01"
    mkdir "$service_dir/.backup-order-v1"
    for n in 1 2 3 4; do
      # Reverse wall-clock order: only the ordered evidence defines recency.
      day=$((5 - n)); printf -v seq '%010d' "$n"
      stamp="2026-01-0${day}_00-00-00"
      artifact="hetzner01-${stamp}-AAAAAAAA.tar.gz"
      record=".backup-set-${stamp}-BBBBBBBB.manifest"
      printf 'ordered-%s-%s\n' "$disk" "$n" >"$service_dir/$artifact"
      digest=$(/usr/bin/sha256sum "$service_dir/$artifact"); digest=${digest%% *}
      printf 'backup-set-v1\nservice\t%s\n' 'hetzner01' >"$service_dir/$record"
      printf 'run\t%s\nartifact\t%s\t%s\n' "$stamp" "$digest" "$artifact" >>"$service_dir/$record"
      digest=$(/usr/bin/sha256sum "$service_dir/$record"); digest=${digest%% *}
      printf 'backup-order-v1\nservice\t%s\ndestination\t%s\nsequence\t%s\nrecord\t%s\nsha256\t%s\n' 'hetzner01' "$disk" "$seq" "$record" "$digest" >"$service_dir/.backup-order-v1/$seq"
    done
    if [[ "$1" == ordered-five-reverse-clock ]]; then
      stamp='2025-01-01_00-00-00'; artifact="hetzner01-${stamp}-AAAAAAAA.tar.gz"; record=".backup-set-${stamp}-BBBBBBBB.manifest"
      printf 'ordered-fifth-%s\n' "$disk" >"$service_dir/$artifact"
      digest=$(/usr/bin/sha256sum "$service_dir/$artifact"); digest=${digest%% *}
      printf 'backup-set-v1\nservice\t%s\nrun\t%s\nartifact\t%s\t%s\n' hetzner01 "$stamp" "$digest" "$artifact" >"$service_dir/$record"
      digest=$(/usr/bin/sha256sum "$service_dir/$record"); digest=${digest%% *}
      printf 'backup-order-v1\nservice\t%s\ndestination\t%s\nsequence\t%s\nrecord\t%s\nsha256\t%s\n' hetzner01 "$disk" 0000000005 "$record" "$digest" >"$service_dir/.backup-order-v1/0000000005"
    fi
    if [[ "$1" == ordered-multi || "$1" == ordered-rm-fail || "$1" == ordered-certificados ]]; then
      service=balancer; [[ "$1" != ordered-certificados ]] || service=certificados
      dir="$root/$service"; mkdir -p "$dir/.backup-order-v1"
      for n in 1 2 3 4; do
        printf -v seq '%010d' "$n"; stamp="2026-02-0${n}_00-00-00"; record=".backup-set-${stamp}-BBBBBBBB.manifest"
        printf 'backup-set-v1\nservice\t%s\nrun\t%s\n' "$service" "$stamp" >"$dir/$record"
        for component in files container; do
          ext='.tar.gz'; [[ "$component" != files || "$service" != balancer ]] || ext='.tgz'
          artifact="${service}-${component}-${stamp}-AAAAAAAA${ext}"
          printf 'ordered-%s-%s-%s\n' "$disk" "$n" "$component" >"$dir/$artifact"
          digest=$(/usr/bin/sha256sum "$dir/$artifact"); digest=${digest%% *}
          printf 'artifact\t%s\t%s\n' "$digest" "$artifact" >>"$dir/$record"
        done
        digest=$(/usr/bin/sha256sum "$dir/$record"); digest=${digest%% *}
        printf 'backup-order-v1\nservice\t%s\ndestination\t%s\nsequence\t%s\nrecord\t%s\nsha256\t%s\n' "$service" "$disk" "$seq" "$record" "$digest" >"$dir/.backup-order-v1/$seq"
      done
    fi
  done
  service_dir="$scratch/root/backup/dumps/hetzner01"
  case "$1" in
    ordered-corrupt) printf 'broken\n' >>"$service_dir/.backup-order-v1/0000000004" ;;
    ordered-missing) /bin/rm "$service_dir/hetzner01-2026-01-01_00-00-00-AAAAAAAA.tar.gz" ;;
    ordered-tampered) printf 'changed\n' >>"$service_dir/hetzner01-2026-01-01_00-00-00-AAAAAAAA.tar.gz" ;;
    ordered-pending) printf 'uncertain\n' >"$service_dir/.backup-order-v1/.pending.test" ;;
    ordered-hardlink) /bin/ln "$service_dir/hetzner01-2026-01-04_00-00-00-AAAAAAAA.tar.gz" "$scratch/outside/hardlink" ;;
    ordered-shared) cp "$service_dir/.backup-set-2026-01-04_00-00-00-BBBBBBBB.manifest" "$service_dir/.backup-set-2026-01-04_00-00-00-CCCCCCCC.manifest" ;;
    ordered-pruned-malformed) mkdir "$service_dir/.backup-pruned-v1"; printf 'invalid\n' >"$service_dir/.backup-pruned-v1/0000000001" ;;
  esac
fi
/usr/bin/find "$scratch/root/backup/dumps" "$scratch/mnt/disco2/root/backup/dumps" -type f -print0 |
  /usr/bin/sort -z | /usr/bin/xargs -0 /usr/bin/sha256sum >"$scratch/before-hashes"

cat >"$scratch/bin/mock" <<'EOF'
#!/usr/bin/env bash
name=${0##*/}
case "$name" in
  stat) if [[ "${1:-}" == -c && "${2:-}" == '%h' ]]; then exec /usr/bin/stat "$@"; else echo '0:600'; fi ;;
  sync) : ;;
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
          if [[ "$MOCK_CASE" == ordered-rm-fail && "$argument" == "$MOCK_SCRATCH/mnt/disco2/root/backup/dumps/balancer/balancer-container-2026-02-01_00-00-00-AAAAAAAA.tar.gz" ]]; then exit 42; fi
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
for command in stat flock findmnt mount umount lxc find sort rm sync; do ln -s mock "$scratch/bin/$command"; done
set +e
env -i HOME="$scratch" TMPDIR="$scratch/tmp" PATH="$scratch/bin:/usr/bin:/bin" \
  MOCK_CASE="${1:-}" MOCK_TARGET="$target" MOCK_SCRATCH="$scratch" \
  /bin/bash "$scratch/limpiar.sh" >"$scratch/output" 2>&1
rc=$?
set -e
if [[ "${1:-}" == ordered-rerun ]]; then
  [[ "$rc" == 0 ]] || { echo 'Initial ordered cleanup failed' >&2; exit 1; }
  for disk in primary second; do
    root="$scratch/root/backup/dumps"; [[ "$disk" != second ]] || root="$scratch/mnt/disco2/root/backup/dumps"
    dir="$root/hetzner01"; stamp='2025-01-01_00-00-00'; artifact="hetzner01-${stamp}-AAAAAAAA.tar.gz"; record=".backup-set-${stamp}-BBBBBBBB.manifest"
    printf 'ordered-fifth-%s\n' "$disk" >"$dir/$artifact"
    digest=$(/usr/bin/sha256sum "$dir/$artifact"); digest=${digest%% *}
    printf 'backup-set-v1\nservice\t%s\nrun\t%s\nartifact\t%s\t%s\n' hetzner01 "$stamp" "$digest" "$artifact" >"$dir/$record"
    digest=$(/usr/bin/sha256sum "$dir/$record"); digest=${digest%% *}
    printf 'backup-order-v1\nservice\t%s\ndestination\t%s\nsequence\t%s\nrecord\t%s\nsha256\t%s\n' hetzner01 "$disk" 0000000005 "$record" "$digest" >"$dir/.backup-order-v1/0000000005"
  done
  set +e
  env -i HOME="$scratch" TMPDIR="$scratch/tmp" PATH="$scratch/bin:/usr/bin:/bin" \
    MOCK_CASE="$1" MOCK_TARGET="$target" MOCK_SCRATCH="$scratch" \
    /bin/bash "$scratch/limpiar.sh" >"$scratch/rerun-output" 2>&1
  rc=$?
  set -e
fi
/usr/bin/find "$scratch/root/backup/dumps" "$scratch/mnt/disco2/root/backup/dumps" -type f -print0 |
  /usr/bin/sort -z | /usr/bin/xargs -0 /usr/bin/sha256sum >"$scratch/after-hashes"
if [[ "${1:-}" != ordered-basic && "${1:-}" != ordered-rerun && "${1:-}" != ordered-multi && "${1:-}" != ordered-rm-fail && "${1:-}" != ordered-five-reverse-clock && "${1:-}" != ordered-certificados ]]; then
  cmp -s "$scratch/before-hashes" "$scratch/after-hashes" || { echo 'Backup inventory or contents changed' >&2; exit 1; }
fi

case "${1:-}" in
  ordered-basic)
    [[ "$rc" == 0 ]] || { echo 'Ordered retention failed' >&2; exit 1; }
    grep -Fv '/hetzner01-2026-01-04_00-00-00-AAAAAAAA.tar.gz' "$scratch/before-hashes" >"$scratch/expected-hashes"
    grep -Fv '/.backup-pruned-v1/' "$scratch/after-hashes" >"$scratch/actual-hashes"
    cmp -s "$scratch/expected-hashes" "$scratch/actual-hashes" || { echo 'Unexpected retained inventory or bytes changed' >&2; exit 1; }
    for root in "$scratch/root/backup/dumps" "$scratch/mnt/disco2/root/backup/dumps"; do
      dir="$root/hetzner01"
      [[ ! -e "$dir/hetzner01-2026-01-04_00-00-00-AAAAAAAA.tar.gz" ]] || { echo 'Oldest ordered set was not removed' >&2; exit 1; }
      for day in 01 02 03; do [[ -f "$dir/hetzner01-2026-01-${day}_00-00-00-AAAAAAAA.tar.gz" ]] || { echo 'A newer ordered set was removed' >&2; exit 1; }; done
      [[ -f "$dir/.backup-pruned-v1/0000000001" ]] || { echo 'Completed deletion evidence missing' >&2; exit 1; }
      for day in 01 02 03 04 05; do grep -Fxq "host-good-$day" "$scratch/root/backup/dumps/hetzner01/hetzner01-2026-01-$day.tar.gz" || exit 1; done
    done
    ;;
  ordered-rerun)
    [[ "$rc" == 0 ]] || { echo 'Ordered cleanup did not resume after pruning' >&2; exit 1; }
    for root in "$scratch/root/backup/dumps" "$scratch/mnt/disco2/root/backup/dumps"; do
      dir="$root/hetzner01"
      for day in 03 04; do [[ ! -e "$dir/hetzner01-2026-01-${day}_00-00-00-AAAAAAAA.tar.gz" ]] || { echo 'An old ordered set remains' >&2; exit 1; }; done
      for artifact in hetzner01-2026-01-01_00-00-00-AAAAAAAA.tar.gz hetzner01-2026-01-02_00-00-00-AAAAAAAA.tar.gz hetzner01-2025-01-01_00-00-00-AAAAAAAA.tar.gz; do
        [[ -f "$dir/$artifact" ]] || { echo 'A newest set was removed' >&2; exit 1; }
      done
      [[ -f "$dir/.backup-pruned-v1/0000000001" && -f "$dir/.backup-pruned-v1/0000000002" ]] || { echo 'Pruning history incomplete' >&2; exit 1; }
    done
    ;;
  ordered-multi)
    [[ "$rc" == 0 ]] || { echo 'Multi-component ordered cleanup failed' >&2; exit 1; }
    grep -Fv '/hetzner01-2026-01-04_00-00-00-AAAAAAAA.tar.gz' "$scratch/before-hashes" |
      grep -Fv '/balancer-files-2026-02-01_00-00-00-AAAAAAAA.tgz' |
      grep -Fv '/balancer-container-2026-02-01_00-00-00-AAAAAAAA.tar.gz' >"$scratch/expected-hashes"
    grep -Fv '/.backup-pruned-v1/' "$scratch/after-hashes" >"$scratch/actual-hashes"
    cmp -s "$scratch/expected-hashes" "$scratch/actual-hashes" || { echo 'Multi-component cleanup changed unexpected data' >&2; exit 1; }
    ;;
  ordered-five-reverse-clock|ordered-certificados)
    [[ "$rc" == 0 ]] || { echo 'Ordered retention probe failed' >&2; exit 1; }
    grep -Fv '/hetzner01-2026-01-04_00-00-00-AAAAAAAA.tar.gz' "$scratch/before-hashes" >"$scratch/expected-1"
    if [[ "$1" == ordered-five-reverse-clock ]]; then
      grep -Fv '/hetzner01-2026-01-03_00-00-00-AAAAAAAA.tar.gz' "$scratch/expected-1" >"$scratch/expected-hashes"
    else
      grep -Fv '/certificados-files-2026-02-01_00-00-00-AAAAAAAA.tar.gz' "$scratch/expected-1" |
        grep -Fv '/certificados-container-2026-02-01_00-00-00-AAAAAAAA.tar.gz' >"$scratch/expected-hashes"
    fi
    grep -Fv '/.backup-pruned-v1/' "$scratch/after-hashes" >"$scratch/actual-hashes"
    cmp -s "$scratch/expected-hashes" "$scratch/actual-hashes" || { echo 'Ordered probe changed unexpected data' >&2; exit 1; }
    ;;
  ordered-rm-fail)
    [[ "$rc" != 0 ]] || { echo 'Partial removal failure reported success' >&2; exit 1; }
    grep -Fq 'partial retention for balancer on second' "$scratch/output" || { echo 'Partial removal was not reported' >&2; exit 1; }
    grep -Fv '/balancer-files-2026-02-01_00-00-00-AAAAAAAA.tgz' "$scratch/before-hashes" >"$scratch/expected-hashes"
    # Only the second-disk file may have been removed; the primary file remains.
    /usr/bin/sha256sum "$scratch/root/backup/dumps/balancer/balancer-files-2026-02-01_00-00-00-AAAAAAAA.tgz" >>"$scratch/expected-hashes"
    sort -k2 "$scratch/expected-hashes" >"$scratch/expected-sorted"
    sort -k2 "$scratch/after-hashes" >"$scratch/actual-sorted"
    cmp -s "$scratch/expected-sorted" "$scratch/actual-sorted" || { echo 'Partial failure changed unrelated backup data' >&2; exit 1; }
    set +e
    env -i HOME="$scratch" TMPDIR="$scratch/tmp" PATH="$scratch/bin:/usr/bin:/bin" MOCK_CASE="$1" MOCK_TARGET="$target" MOCK_SCRATCH="$scratch" /bin/bash "$scratch/limpiar.sh" >"$scratch/rerun-output" 2>&1
    rerun_rc=$?
    set -e
    [[ "$rerun_rc" != 0 ]] || { echo 'Partial deletion was not detected on rerun' >&2; exit 1; }
    /usr/bin/find "$scratch/root/backup/dumps" "$scratch/mnt/disco2/root/backup/dumps" -type f -print0 | /usr/bin/sort -z | /usr/bin/xargs -0 /usr/bin/sha256sum >"$scratch/rerun-hashes"
    cmp -s "$scratch/after-hashes" "$scratch/rerun-hashes" || { echo 'Rerun changed backups after partial deletion' >&2; exit 1; }
    ;;
  ordered-corrupt|ordered-missing|ordered-tampered|ordered-pending|ordered-hardlink|ordered-shared|ordered-pruned-malformed)
    [[ "$rc" != 0 ]] || { echo 'Unsafe ordered retention reported success' >&2; exit 1; }
    ;;
  unproven)
    [[ "$rc" == 0 ]] || { echo 'Conservative retention reported failure' >&2; exit 1; }
    [[ "$(/usr/bin/stat -c '%i:%h' "$scratch/root/backup/dumps/m2/m2-files-hardlink.tgz")" == "$before_hardlink" ]] || { echo 'Hardlink identity changed' >&2; exit 1; }
    grep -Fxq 'unexpected-mask' "$scratch/root/backup/dumps/m2/README.keep" || { echo 'Unexpected-mask file changed' >&2; exit 1; }
    for day in 01 02 03 04; do grep -Fxq "known-good-$day" "$target/balancer-container-2026-01-$day.tar.gz" || { echo 'Unproven second-disk backup changed' >&2; exit 1; }; done
    for day in 01 02 03 04 05; do grep -Fxq "host-good-$day" "$scratch/root/backup/dumps/hetzner01/hetzner01-2026-01-$day.tar.gz" || { echo 'Unproven local backup changed' >&2; exit 1; }; done
    grep -Fq 'Unproven files preserved: complete-set provenance is unavailable' "$scratch/output" || { echo 'Manual review warning missing' >&2; exit 1; }
    grep -Fq "$target/balancer-container-*" "$scratch/output" || { echo 'Affected second-disk family missing from warning' >&2; exit 1; }
    grep -Fq "$scratch/root/backup/dumps/hetzner01/hetzner01*" "$scratch/output" || { echo 'Affected local family missing from warning' >&2; exit 1; }
    grep -Fq "$scratch/root/backup/dumps/hetzner01/hetzner01*; 5 files inventoried (target 3)" "$scratch/output" || { echo 'Local retention target does not reflect the approved three-copy policy' >&2; exit 1; }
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
    grep -Fq 'Unproven files preserved: complete-set provenance is unavailable' "$scratch/output" || { echo 'Manual review warning missing' >&2; exit 1; }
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
