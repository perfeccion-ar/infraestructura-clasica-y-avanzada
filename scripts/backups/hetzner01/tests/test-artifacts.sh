#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
if grep -Eq 'apt-get[[:space:]]+(clean|autoclean|autoremove)' "$script_dir/backup.sh"; then
  echo 'Package maintenance remains in the backup workflow' >&2
  exit 1
fi
scratch=$(mktemp -d)
trap '/bin/rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/bin" "$scratch/tmp" "$scratch/home" "$scratch/state" "$scratch/root/scripts" \
  "$scratch/root/.config/hetzner01-backup" "$scratch/root/backup/dumps" \
  "$scratch/run/lock" "$scratch/mnt/disco2/root/backup/dumps"

# Execute only a temporary backup copy with paths and external commands mocked.
# shellcheck source=/dev/null
source "$script_dir/tests/mock-paths.sh"
rewrite_backup_paths "$script_dir/backup.sh" "$scratch/backup.sh" "$scratch"
cp "$script_dir/backup-settings.sh" "$scratch/backup-settings.sh"
cp "$script_dir/limpiar.sh" "$scratch/limpiar.sh"
cp "$script_dir/env.example" "$scratch/env.example"
for name in certificados alb05 j h m2 balancer hetzner01 contabo1 site-eim; do
  mkdir -p "$scratch/root/backup/dumps/$name" "$scratch/mnt/disco2/root/backup/dumps/$name"
done
printf 'synthetic archive content\n' >"$scratch/archive-content"
/bin/tar -czf "$scratch/archive.tar.gz" -C "$scratch" archive-content
printf 'outside-sentinel\n' >"$scratch/outside-sentinel"
printf 'existing-remote-artifact\n' >"$scratch/remote-existing"
printf 'existing-remote-partial\n' >"$scratch/remote-partial-existing"
printf 'existing-contabo-copy\n' >"$scratch/remote-contabo"
printf 'new-contabo-copy\n' >"$scratch/root/backup/dumps/contabo1/backup-1-de-mes.tgz"
if [[ "${1:-}" == contabo-missing ]]; then /bin/rm "$scratch/root/backup/dumps/contabo1/backup-1-de-mes.tgz"; fi
for service in certificados alb05 j h m2 balancer; do
  extension=.tar.gz
  [[ "$service" != m2 && "$service" != balancer ]] || extension=.tgz
  printf 'known-good\n' >"$scratch/root/backup/dumps/$service/$service-files-$(date +%F)$extension"
  printf 'known-good\n' >"$scratch/root/backup/dumps/$service/$service-container-$(date +%F).tar.gz"
done
cat >"$scratch/.env" <<'EOF'
ALB05_DB_PASSWORD='synthetic'
BACKUP_DISK_UUID='1111-2222'
BACKUP_DISK_FSTYPE='ext4'
EOF
if [[ "${1:-}" == host-scripts || "${1:-}" == host-scripts-hardlink-swap ]]; then printf 'synthetic-swap-secret\n' >"$scratch/.env.swp"; fi
if [[ "${1:-}" == host-scripts ]]; then
  mkdir -p "$scratch/fixture-etc" "$scratch/fixture-crontabs" "$scratch/fixture-legacy-scripts"
  printf 'synthetic-config\n' >"$scratch/fixture-etc/config"
  printf 'synthetic-crontab\n' >"$scratch/fixture-crontabs/root"
  printf 'synthetic-legacy-script\n' >"$scratch/fixture-legacy-scripts/old-script"
fi
if [[ "${1:-}" == host-scripts-missing || "${1:-}" == host-scripts-symlink || "${1:-}" == host-scripts-hardlink || "${1:-}" == host-scripts-hardlink-swap ]]; then
  /bin/rm -f -- "$scratch/env.example"
  if [[ "${1:-}" == host-scripts-symlink ]]; then /bin/ln -s "$scratch/.env" "$scratch/env.example"; fi
  if [[ "${1:-}" == host-scripts-hardlink ]]; then /bin/ln "$scratch/.env" "$scratch/env.example"; fi
  if [[ "${1:-}" == host-scripts-hardlink-swap ]]; then /bin/ln "$scratch/.env.swp" "$scratch/env.example"; fi
fi
if [[ "${1:-}" == socket-alb05 ]]; then
  printf "BACKUP_DISK_UUID='1111-2222'\nBACKUP_DISK_FSTYPE='ext4'\n" >"$scratch/.env"
fi
printf 'known-good\n' >"$scratch/root/backup/dumps/alb05/camerica-$(date +%F).sql.gz"
printf 'known-good\n' >"$scratch/root/backup/dumps/alb05/cursos-$(date +%F).sql.gz"
printf 'known-good\n' >"$scratch/root/backup/dumps/hetzner01/hetzner01-$(date +%F).tar.gz"
for pair in 'j:joomlaeimbase' 'h:wordpresshostelbase' 'm2:moodle2_recuperada_contabo3'; do
  service=${pair%%:*}
  db=${pair#*:}
  printf 'known-good\n' >"$scratch/root/backup/dumps/$service/$db-$(date +%F).sql.gz"
done
printf 'historical-primary\n' >"$scratch/root/backup/dumps/site-eim/historical-backup"
printf 'historical-secondary\n' >"$scratch/mnt/disco2/root/backup/dumps/site-eim/historical-backup"
case "${1:-}" in
  order-corrupt|order-gap|order-symlink)
    order_dir="$scratch/root/backup/dumps/h/.backup-order-v1"
    mkdir "$order_dir"
    case "$1" in
      order-corrupt) printf 'invalid\n' >"$order_dir/0000000001" ;;
      order-gap) printf 'invalid\n' >"$order_dir/0000000002" ;;
      order-symlink) ln -s "$scratch/outside-sentinel" "$order_dir/0000000001" ;;
    esac
    ;;
esac

cat >"$scratch/bin/mock" <<'EOF'
#!/usr/bin/env bash
name=${0##*/}
printf '%s %s\n' "$name" "$*" >>"$MOCK_COMMANDS"
case "$name" in
  mail)
    printf 'attempt\n' >>"$MOCK_MAIL_CALLS"; printf '%s\n' "$2" >"$MOCK_SUBJECT"; printf '%s\n' "$2" >>"$MOCK_SUBJECTS"; /bin/cat >"$MOCK_BODY"
    if [[ "$MOCK_CASE" == root-space-alert-fail && "$2" == *'root filesystem space'* ]]; then exit 42; fi
    if [[ ( "$MOCK_CASE" == disk-space-mail-fail || "$MOCK_CASE" == storage-space-mail-fail ) && "$2" == *'destination space'* ]]; then exit 42; fi ;;
  stat) if [[ "${1:-}" == -c && "${2:-}" == '%h' ]]; then exec /usr/bin/stat "$@"; else echo '0:600'; fi ;;
  df)
    if [[ "$*" == "--output=avail -B1 $MOCK_MOUNTPOINT" ]]; then
      case "$MOCK_CASE" in
        disk-space-low|disk-space-mail-fail) printf 'Avail\n21474836480\n'; exit 0 ;;
        disk-space-error) exit 42 ;;
        disk-space-invalid) printf 'Avail\ninvalid\n'; exit 0 ;;
        disk-space-after)
          count=0
          if [[ -f "$MOCK_STATE/disk-df-count" ]]; then read -r count <"$MOCK_STATE/disk-df-count"; fi
          count=$((count + 1)); printf '%s\n' "$count" >"$MOCK_STATE/disk-df-count"
          if ((count >= 2)); then printf 'Avail\n21474836480\n'; else printf 'Avail\n99999999999\n'; fi
          exit 0 ;;
        *) printf 'Avail\n99999999999\n'; exit 0 ;;
      esac
    fi
    [[ "$*" == '--output=avail -B1 /' ]] || exit 90
    if [[ "$MOCK_CASE" == root-space-during-export && -f "$MOCK_STATE/alb05.published" ]]; then
      printf 'Avail\n21474836480\n'; exit 0
    fi
    if [[ "$MOCK_CASE" == root-space-after-first || "$MOCK_CASE" == root-space-alert-fail ]]; then
      count=0
      if [[ -f "$MOCK_STATE/root-df-count" ]]; then read -r count <"$MOCK_STATE/root-df-count"; fi
      count=$((count + 1))
      printf '%s\n' "$count" >"$MOCK_STATE/root-df-count"
      if ((count >= 3)); then printf 'Avail\n21474836480\n'; exit 0; fi
    fi
    printf 'Avail\n99999999999\n' ;;
  findmnt)
    if [[ "$*" == *'--json'* ]]; then echo '{"filesystems":[{"target":"/","source":"/dev/root","uuid":"root-uuid","fstype":"ext4"}]}';
    elif [[ "$*" == *'-o UUID'* && -f "$MOCK_MOUNTED" ]]; then echo 1111-2222;
    elif [[ "$*" == *'-o FSTYPE'* && -f "$MOCK_MOUNTED" ]]; then echo ext4;
    elif [[ "$*" == *' -S '* ]]; then exit 1;
    else [[ -f "$MOCK_MOUNTED" ]]; fi ;;
  mount) : >"$MOCK_MOUNTED" ;;
  umount) /bin/rm -f -- "$MOCK_MOUNTED" ;;
  rsync)
    for argument in "$@"; do
      case "$argument" in
        --files-from=*)
          list=${argument#--files-from=}
          /usr/bin/tr '\0' '\n' <"$list" >>"$MOCK_SYNC_FILES"
          if [[ "$MOCK_CASE" == disk-rsync-fail && ! -f "$MOCK_STATE/rsync.failed" ]]; then
            : >"$MOCK_STATE/rsync.failed"; exit 42
          fi
          if [[ "$MOCK_CASE" == disk-signal-sync ]]; then kill -TERM "$PPID"; fi
          if [[ "$MOCK_CASE" == set-disk-fail ]] && grep -zq '^dumps/certificados/' "$list"; then exit 42; fi
          while IFS= read -r -d '' relative; do
            source_root=${@: -2:1}
            target_root=${@: -1}
            /bin/mkdir -p -- "${target_root%/}/${relative%/*}"
            /bin/cp -- "${source_root%/}/$relative" "${target_root%/}/$relative"
            if [[ "$MOCK_CASE" == set-disk-corrupt && "$relative" == dumps/certificados/* ]]; then printf 'corrupted\n' >"${target_root%/}/$relative"; fi
          done <"$list"
          ;;
      esac
    done ;;
  jq)
    if [[ "${1:-}" == -e ]]; then exec /usr/bin/jq "$@"; fi
    /bin/cat >/dev/null
    if [[ "$MOCK_CASE" == apt-running ]]; then printf 'alb05\nj\n'; fi ;;
  lxc)
    if [[ "$1" == exec && "${4:-}" == mktemp ]]; then
      [[ "$MOCK_CASE" != "file-mktemp-$2" && "$MOCK_CASE" != all-artifacts-fail ]] || exit 42
      if [[ "$2" == m2 && "$MOCK_CASE" == m2-retry-* ]]; then
        count=0
        if [[ -f "$MOCK_STATE/m2-mktemp-count" ]]; then read -r count <"$MOCK_STATE/m2-mktemp-count"; fi
        count=$((count + 1))
        printf '%s\n' "$count" >"$MOCK_STATE/m2-mktemp-count"
        printf -v suffix 'AB12%04d' "$count"
        : >"$MOCK_STATE/m2-remote-$suffix"
        printf '%s/bunker4-m2-files-%s\n' "$MOCK_TMP" "$suffix"
        exit 0
      fi
      printf '%s/bunker4-%s-files-AB12CD34\n' "$MOCK_TMP" "$2"
    elif [[ "$1" == exec && "${4:-}" == tar ]]; then
      if [[ "$2" == m2 && "$MOCK_CASE" == m2-retry-* ]]; then
        count=0
        if [[ -f "$MOCK_STATE/m2-tar-count" ]]; then read -r count <"$MOCK_STATE/m2-tar-count"; fi
        count=$((count + 1))
        printf '%s\n' "$count" >"$MOCK_STATE/m2-tar-count"
        case "$MOCK_CASE" in
          m2-retry-once) ((count > 1)) || exit 1 ;;
          m2-retry-twice) ((count > 2)) || exit 1 ;;
          m2-retry-exhausted|m2-retry-cleanup-fail|m2-retry-wait-fail|m2-retry-signal-wait) exit 1 ;;
        esac
      fi
      [[ "$MOCK_CASE" != "file-tar-$2" ]] || exit 42
    elif [[ "$1" == file && "${2:-}" == pull ]]; then
      service=${3%%/*}
      [[ "$MOCK_CASE" != "file-pull-$service" ]] || exit 42
      /bin/cat "$MOCK_ARCHIVE"
    elif [[ "$1" == exec && "${4:-}" == rm ]]; then
      if [[ "$2" == m2 && "$MOCK_CASE" == m2-retry-* ]]; then
        [[ "$MOCK_CASE" != m2-retry-cleanup-fail ]] || exit 42
        suffix=${!#}; suffix=${suffix##*-}
        [[ -f "$MOCK_STATE/m2-remote-$suffix" ]] || exit 91
        /bin/rm -f -- "$MOCK_STATE/m2-remote-$suffix"
      fi
      [[ "$MOCK_CASE" != "file-clean-$2" ]] || exit 42
    elif [[ "$1" == exec && "$2" == alb05 && "${3:-}" == --env && "${4:-}" == MYSQL_PWD= && "${5:-}" == -- && "${6:-}" == mysqldump ]]; then
      db=${!#}
      [[ "$MOCK_CASE" != "dump-$db" && "$MOCK_CASE" != all-artifacts-fail && !( "$MOCK_CASE" == set-db-fail && "$db" == camerica ) ]] || exit 42
      printf 'database:%s\n' "$db"
    elif [[ "$1" == exec && ( "${4:-}" == /bin/bash || "${4:-}" == mysqldump ) ]]; then
      db=${!#}
      [[ "$MOCK_CASE" != "dump-$db" && "$MOCK_CASE" != all-artifacts-fail && !( "$MOCK_CASE" == set-db-fail && "$db" == camerica ) ]] || exit 42
      printf 'database:%s\n' "$db"
    elif [[ "$1" == list && "${2:-}" == --format=json ]]; then echo '[]';
    elif [[ "$1" == list ]]; then
      service=$2
      [[ "$MOCK_CASE" != "container-status-$service" && "$MOCK_CASE" != all-artifacts-fail ]] || exit 42
      if [[ ( "$MOCK_CASE" == container-*"-$service" || ( "$MOCK_CASE" == apt-running && ( "$service" == alb05 || "$service" == j ) ) || ( "$MOCK_CASE" == root-space-during-export && "$service" == alb05 ) ) && ! -f "$MOCK_STATE/$service.stopped" ]]; then echo RUNNING; else echo STOPPED; fi
    elif [[ "$1" == stop ]]; then
      : >"$MOCK_STATE/$2.stopped"
      [[ "$MOCK_CASE" != "container-stop-$2" ]] || exit 42
    elif [[ "$1" == start ]]; then
      if [[ "$MOCK_CASE" == "container-restart-$2" && ! -f "$MOCK_STATE/$2.failed-once" ]]; then
        : >"$MOCK_STATE/$2.failed-once"; exit 42
      fi
      /bin/rm -f "$MOCK_STATE/$2.stopped"
    elif [[ "$1" == publish ]]; then
      [[ "$MOCK_CASE" != "container-publish-$2" ]] || exit 42
      if [[ "$MOCK_CASE" == root-space-during-export && "$2" == alb05 ]]; then : >"$MOCK_STATE/alb05.published"; fi
      if [[ "$MOCK_CASE" == "container-signal-$2" ]]; then kill -TERM "$PPID"; fi
    elif [[ "$1" == image && "${2:-}" == export ]]; then
      service=''
      for candidate in certificados alb05 j h m2 balancer; do
        if [[ "$3" == "$candidate-"* ]]; then service=$candidate; break; fi
      done
      [[ "$MOCK_CASE" != "container-export-$service" ]] || exit 42
      if [[ "$MOCK_CASE" == "container-xz-$service" ]]; then
        /bin/cp "$MOCK_ARCHIVE" "$4.tar.xz"
      elif [[ "$MOCK_CASE" != "container-missing-$service" ]]; then
        /bin/cp "$MOCK_ARCHIVE" "$4.tar.gz"
      fi
      if [[ "$MOCK_CASE" == "container-extra-$service" ]]; then : >"$4.rootfs"; fi
    elif [[ "$1" == image && "${2:-}" == rm ]]; then
      for candidate in certificados alb05 j h m2 balancer; do
        if [[ "$3" == "$candidate-"* && "$MOCK_CASE" == "container-image-clean-$candidate" ]]; then exit 42; fi
      done
    else echo synthetic; fi ;;
  gzip)
    if [[ "${1:-}" == -t ]]; then
      if [[ "$MOCK_CASE" == validate-* && "$*" == *"${MOCK_CASE#validate-}"* ]]; then exit 42; fi
      if [[ "$MOCK_CASE" == file-gzip-* && "$*" == *"${MOCK_CASE#file-gzip-}-files"* ]]; then exit 42; fi
      if [[ "$MOCK_CASE" == host-gzip && "$*" == *'.hetzner01.partial.'* ]]; then exit 42; fi
      if [[ "$MOCK_CASE" == container-gzip-* && "$*" == *".${MOCK_CASE#container-gzip-}-container.partial."* ]]; then exit 42; fi
      exec /usr/bin/gzip "$@"
    fi
    input=$(/bin/cat)
    [[ "$MOCK_CASE" != gzip-camerica || "$input" != *database:camerica* ]] || exit 42
    printf '%s\n' "$input" | /usr/bin/gzip ;;
  scp)
    if [[ -f "$3" ]]; then /usr/bin/sha256sum -- "$3" >>"$MOCK_UPLOAD_HASHES"; fi
    if [[ "$3" == *'/contabo1/backup-1-de-mes.tgz' ]]; then
      [[ -f "$3" ]] || exit 42
      if [[ "$4" != *'/home/contabo1/.backup-1-de-mes.tgz.stage/backup-1-de-mes.tgz.partial' ]]; then
        /bin/cp "$3" "$MOCK_CONTABO_REMOTE"
      else
        if [[ "$MOCK_CASE" == contabo-scp-fail ]]; then printf 'partial\n' >"$MOCK_CONTABO_STAGE"; exit 42; fi
        /bin/cp "$3" "$MOCK_CONTABO_STAGE"
      fi
    fi
    if [[ "$MOCK_CASE" == remote-partial-existing && "$*" == *'.partial'* && "$*" != *'.stage/'* ]]; then
      printf 'overwritten\n' >"$MOCK_REMOTE_PARTIAL"
    fi
    if [[ ( "$MOCK_CASE" == tamper-symlink || "$MOCK_CASE" == tamper-missing ) && "$3" == *'/alb05/camerica-'* ]]; then
      /bin/rm -f -- "$3"
      if [[ "$MOCK_CASE" == tamper-symlink ]]; then /bin/ln -s "$MOCK_OUTSIDE" "$3"; fi
    fi
    if [[ "$MOCK_CASE" == scp-* && "$*" == *"${MOCK_CASE#scp-}"* ]]; then exit 42; fi
    if [[ "$MOCK_CASE" == file-scp-* && "$*" == *"${MOCK_CASE#file-scp-}-files"* ]]; then exit 42; fi
    if [[ "$MOCK_CASE" == container-scp-* && "$*" == *"${MOCK_CASE#container-scp-}-container-"* ]]; then exit 42; fi
    if [[ "$MOCK_CASE" == host-scp && "$*" == *'/hetzner01/'* ]]; then exit 42; fi ;;
  ssh)
    if [[ "$*" == *' df -Pk /home' ]]; then
      case "$MOCK_CASE" in
        storage-space-error) exit 42 ;;
        storage-space-invalid) printf 'invalid\n'; exit 0 ;;
        storage-space-impossible) printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\nstorage 100 50 99999999 50%% /home\n'; exit 0 ;;
        storage-space-low|storage-space-mail-fail) available=20971520 ;;
        storage-space-after)
          count=0
          if [[ -f "$MOCK_STATE/storage-df-count" ]]; then read -r count <"$MOCK_STATE/storage-df-count"; fi
          count=$((count + 1)); printf '%s\n' "$count" >"$MOCK_STATE/storage-df-count"
          if ((count >= 2)); then available=20971520; else available=99999999; fi ;;
        *) available=99999999 ;;
      esac
      printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\nstorage 200000000 100000000 %s 50%% /home\n' "$available"
      exit 0
    fi
    if [[ "$*" == *'mkdir -p contabo1'* && "$MOCK_CASE" == contabo-dir-fail ]]; then exit 42; fi
    if [[ "$*" == *' mkdir /home/contabo1/'* && "$MOCK_CASE" == contabo-stage-fail ]]; then exit 42; fi
    if [[ "$*" == *' mv '* && "$*" == *'/home/contabo1/'* ]]; then
      [[ "$MOCK_CASE" != contabo-mv-fail ]] || exit 42
      [[ "$*" != *' mv -n '* ]] || exit 1
      /bin/mv "$MOCK_CONTABO_STAGE" "$MOCK_CONTABO_REMOTE"
      [[ "$MOCK_CASE" != contabo-mv-ambiguous ]] || exit 42
    fi
    if [[ "$MOCK_CASE" == remote-existing && "$*" == *' mv '* && "$*" != *'/home/contabo1/'* ]]; then
      if [[ "$*" == *' mv -n '* ]]; then exit 1; fi
      printf 'overwritten\n' >"$MOCK_REMOTE_EXISTING"
    fi
    if [[ "$MOCK_CASE" == dir-alb05 && "$*" == *'mkdir -p alb05'* ]]; then exit 42; fi
    if [[ "$MOCK_CASE" == host-dir && "$*" == *'mkdir -p hetzner01'* ]]; then exit 42; fi
    if [[ "$MOCK_CASE" == mv-* && "$*" == *' mv '* && "$*" == *"${MOCK_CASE#mv-}"* ]]; then exit 42; fi
    if [[ "$MOCK_CASE" == file-mv-* && "$*" == *' mv '* && "$*" == *"${MOCK_CASE#file-mv-}-files"* ]]; then exit 42; fi
    if [[ "$MOCK_CASE" == host-mv && "$*" == *' mv '* && "$*" == *'/hetzner01/'* ]]; then exit 42; fi
    if [[ "$MOCK_CASE" == container-mv-* && "$*" == *' mv '* && "$*" == *"${MOCK_CASE#container-mv-}-container-"* ]]; then exit 42; fi ;;
  tar)
    if [[ "${1:-}" == -tzf ]]; then
      if [[ "$MOCK_CASE" == file-tarcheck-* && "$*" == *"${MOCK_CASE#file-tarcheck-}-files"* ]]; then exit 42; fi
      if [[ "$MOCK_CASE" == host-tarcheck && "$*" == *'.hetzner01.partial.'* ]]; then exit 42; fi
      if [[ "$MOCK_CASE" == container-tarcheck-* && "$*" == *".${MOCK_CASE#container-tarcheck-}-container.partial."* ]]; then exit 42; fi
      PATH=/usr/bin:/bin exec /bin/tar "$@"
    fi
    if [[ "$MOCK_CASE" == host-scripts && "${2:-}" == *'.hetzner01.partial.'* ]]; then
      for required in /etc /var/spool/cron/crontabs/ "$MOCK_SCRIPT_DIR/root/scripts/"; do
        found=0
        for argument in "$@"; do [[ "$argument" != "$required" ]] || found=1; done
        ((found)) || exit 42
      done
      for filename in backup.sh limpiar.sh backup-settings.sh env.example; do
        found=0
        for argument in "$@"; do [[ "$argument" != "$MOCK_SCRIPT_DIR/$filename" ]] || found=1; done
        ((found)) || exit 42
      done
      for argument in "$@"; do
        if [[ "$argument" == "$MOCK_SCRIPT_DIR/.env" || "$argument" == "$MOCK_SCRIPT_DIR/.env.swp" || "$argument" == "$MOCK_SCRIPT_DIR" || "$argument" == "$MOCK_SCRIPT_DIR/" ]]; then exit 90; fi
      done
      PATH=/usr/bin:/bin /bin/tar -czf "$2" \
        "$MOCK_SCRIPT_DIR/fixture-etc" "$MOCK_SCRIPT_DIR/fixture-crontabs" "$MOCK_SCRIPT_DIR/fixture-legacy-scripts" \
        "$MOCK_SCRIPT_DIR/backup.sh" "$MOCK_SCRIPT_DIR/limpiar.sh" "$MOCK_SCRIPT_DIR/backup-settings.sh" "$MOCK_SCRIPT_DIR/env.example"
      exit $?
    fi
    [[ "$MOCK_CASE" != host-tar && "$MOCK_CASE" != all-artifacts-fail ]] || exit 42
    /bin/cp "$MOCK_ARCHIVE" "$2" ;;
  mktemp)
    if [[ "$MOCK_CASE" == host-mktemp && "$*" == *'.hetzner01.partial.'* ]]; then exit 42; fi
    if [[ "$MOCK_CASE" == container-mktemp-* && "$*" == *".${MOCK_CASE#container-mktemp-}-container.partial."* ]]; then exit 42; fi
    if [[ "$MOCK_CASE" == set-manifest-fail && "$*" == *'/h/.backup-set.partial.'* ]]; then exit 42; fi
    exec /usr/bin/mktemp "$@" ;;
  ln)
    if [[ "$MOCK_CASE" == host-link && "$*" == *'.hetzner01.partial.'* ]]; then exit 42; fi
    if [[ "$MOCK_CASE" == container-link-* && "$*" == *".${MOCK_CASE#container-link-}-container.partial."* ]]; then exit 42; fi
    if [[ "$MOCK_CASE" == set-publish-fail && "$*" == *'/h/.backup-set.partial.'* ]]; then exit 42; fi
    exec /bin/ln "$@" ;;
  sha256sum)
    if [[ "$MOCK_CASE" == set-hash-fail && "$*" == *'/m2/'* ]]; then exit 42; fi
    if [[ "$MOCK_CASE" == order-record-race-after-check && "$*" == *"$MOCK_SCRIPT_DIR/root/backup/dumps/h/.backup-set-"* && "$*" == *'.manifest'* ]]; then
      count=0; [[ ! -f "$MOCK_STATE/order-record-count" ]] || read -r count <"$MOCK_STATE/order-record-count"
      count=$((count + 1)); printf '%s\n' "$count" >"$MOCK_STATE/order-record-count"
      /usr/bin/sha256sum "$@"
      if ((count == 2)); then printf 'external writer mutation\n' >>"${!#}"; fi
      exit 0
    fi
    if [[ "$MOCK_CASE" == order-record-race && "$*" == *'/h/.backup-set-'* && "$*" == *'.manifest'* && ! -f "$MOCK_STATE/order-record-mutated" ]]; then
      /usr/bin/sha256sum "$@"
      printf 'external writer mutation\n' >>"${!#}"
      : >"$MOCK_STATE/order-record-mutated"
      exit 0
    fi
    if [[ "$MOCK_CASE" == set-race-hash && "$*" == *'/certificados/'* && ! -f "$MOCK_STATE/race-mutated" ]]; then
      /usr/bin/sha256sum "$@"
      printf 'concurrent modification\n' >>"${!#}"
      : >"$MOCK_STATE/race-mutated"
      exit 0
    fi
    exec /usr/bin/sha256sum "$@" ;;
  mkdir) exec /bin/mkdir "$@" ;;
  sync)
    if [[ "$MOCK_CASE" == order-sync-fail && "$*" == *"$MOCK_SCRIPT_DIR/root/backup/dumps/h/.backup-order-v1/.pending."* ]]; then exit 42; fi
    if [[ "$MOCK_CASE" == order-interrupted && "$*" == "-f -- $MOCK_SCRIPT_DIR/root/backup/dumps/h/.backup-order-v1" ]]; then exit 42; fi
    : ;;
  timeout)
    [[ "${1:-}" == 20s ]] || exit 90
    if [[ "$MOCK_CASE" == storage-space-timeout ]]; then exit 124; fi
    shift; exec "$@" ;;
  sleep)
    [[ "$#" == 1 && "$1" == 60 ]] || exit 90
    [[ "$MOCK_CASE" != m2-retry-wait-fail ]] || exit 42
    if [[ "$MOCK_CASE" == m2-retry-signal-wait ]]; then kill -TERM "$PPID"; exit 143; fi ;;
  *) : ;;
esac
EOF
chmod +x "$scratch/bin/mock"
for command in mail stat df findmnt jq lxc gzip scp tar mktemp ln mkdir mount umount ssh rsync flock systemctl sha256sum sleep timeout sync; do
  ln -s mock "$scratch/bin/$command"
done
test_entry="$scratch/backup.sh"
if [[ "${1:-}" == host-scripts-overlap ]]; then
  mkdir -p "$scratch/root/scripts/nested"
  cp "$scratch/backup.sh" "$scratch/limpiar.sh" "$scratch/backup-settings.sh" "$scratch/env.example" "$scratch/.env" "$scratch/root/scripts/nested/"
  test_entry="$scratch/root/scripts/nested/backup.sh"
fi
run_mock_backup() {
  env -i HOME="$scratch/home" TMPDIR="$scratch/tmp" PATH="$scratch/bin:/usr/bin:/bin" \
    MOCK_CASE="${1:-}" MOCK_COMMANDS="$scratch/commands" MOCK_BODY="$scratch/mail-body" \
    MOCK_SUBJECT="$scratch/mail-subject" MOCK_SUBJECTS="$scratch/mail-subjects" MOCK_MAIL_CALLS="$scratch/mail-calls" MOCK_ARCHIVE="$scratch/archive.tar.gz" MOCK_TMP="$scratch/tmp" MOCK_SCRIPT_DIR="$scratch" MOCK_STATE="$scratch/state" MOCK_MOUNTED="$scratch/mounted" MOCK_MOUNTPOINT="$scratch/mnt/disco2" MOCK_SYNC_FILES="$scratch/sync-files" MOCK_OUTSIDE="$scratch/outside-sentinel" MOCK_UPLOAD_HASHES="$scratch/upload-hashes" MOCK_REMOTE_EXISTING="$scratch/remote-existing" MOCK_REMOTE_PARTIAL="$scratch/remote-partial-existing" MOCK_CONTABO_REMOTE="$scratch/remote-contabo" MOCK_CONTABO_STAGE="$scratch/remote-contabo-stage" \
    /bin/bash "$test_entry" >"$scratch/output" 2>&1
}
rc=0
if [[ "${1:-}" == order-clock ]]; then sed -i "s/^printf -v RUN_STAMP .*/RUN_STAMP=2026-12-31_23-59-59/" "$scratch/backup.sh"; fi
run_mock_backup "${1:-}" || rc=$?
if [[ "${1:-}" == rerun || "${1:-}" == order-rerun ]]; then run_mock_backup "${1:-}" || rc=$?; fi
if [[ "${1:-}" == order-clock ]]; then
  sed -i 's/^RUN_STAMP=2026-12-31_23-59-59$/RUN_STAMP=2026-01-01_00-00-00/' "$scratch/backup.sh"
  run_mock_backup "$1" || rc=$?
fi
if [[ "${1:-}" == order-tamper ]]; then
  record=$(find "$scratch/root/backup/dumps/h" -maxdepth 1 -name '.backup-set-*.manifest' -type f -print -quit)
  printf 'unexpected\n' >>"$record"
  run_mock_backup "$1" || rc=$?
fi
if [[ "${1:-}" == order-interrupted ]]; then run_mock_backup "$1" || rc=$?; fi

[[ -f "$scratch/mail-subject" ]] || { echo 'No notification was attempted' >&2; exit 1; }
if [[ "${1:-}" == root-space-after-first || "${1:-}" == root-space-alert-fail ]]; then
  [[ "$rc" != 0 ]] || { echo 'Low root space reported success' >&2; exit 1; }
  [[ $(wc -l <"$scratch/mail-calls") == 2 ]] || { echo 'Immediate and final notifications were not sent' >&2; exit 1; }
  grep -Fq 'Root filesystem space' "$scratch/mail-body" || { echo 'Root space failure missing from summary' >&2; exit 1; }
  if [[ "$1" == root-space-alert-fail ]]; then
    grep -Fq 'Send root filesystem space alert' "$scratch/mail-body" || { echo 'Alert delivery failure missing from summary' >&2; exit 1; }
  fi
  grep -Eq '^lxc exec certificados -- tar ' "$scratch/commands" || { echo 'First archive was not attempted' >&2; exit 1; }
  grep -Eq '^lxc exec certificados -- rm ' "$scratch/commands" || { echo 'Owned container partial was not cleaned' >&2; exit 1; }
  if grep -Eq '^lxc file pull certificados/|^lxc publish ' "$scratch/commands"; then echo 'Root-writing work continued after low-space detection' >&2; exit 1; fi
  grep -Eq '^scp .*contabo1' "$scratch/commands" || { echo 'Independent StorageBox upload was skipped' >&2; exit 1; }
  if find "$scratch/root/backup/dumps" -name '.*.partial.*' -print | grep -q .; then echo 'Owned local partial remains' >&2; exit 1; fi
  echo 'Mid-run root capacity check passed'
  exit 0
fi
if [[ "${1:-}" == root-space-during-export ]]; then
  [[ "$rc" != 0 ]] || { echo 'Low root space during export reported success' >&2; exit 1; }
  [[ $(wc -l <"$scratch/mail-calls") == 2 ]] || { echo 'Immediate and final notifications were not sent' >&2; exit 1; }
  grep -Fq 'Root filesystem space' "$scratch/mail-body" || { echo 'Root space failure missing from summary' >&2; exit 1; }
  grep -Fxq 'lxc stop alb05' "$scratch/commands" || { echo 'Alb05 was not stopped in the simulation' >&2; exit 1; }
  grep -Fxq 'lxc start alb05' "$scratch/commands" || { echo 'Alb05 was not restarted after low space' >&2; exit 1; }
  grep -Eq '^lxc image rm alb05-backup-temporal-' "$scratch/commands" || { echo 'Owned image was not cleaned' >&2; exit 1; }
  if grep -Eq '^lxc image export alb05-backup-temporal-' "$scratch/commands"; then echo 'Image export continued after low-space detection' >&2; exit 1; fi
  if [[ -f "$scratch/state/alb05.stopped" ]]; then echo 'Alb05 remained stopped' >&2; exit 1; fi
  echo 'Low root capacity during export check passed'
  exit 0
fi
if [[ "${1:-}" == m2-retry-signal-wait ]]; then
  [[ "$rc" != 0 ]] || { echo 'Interrupted retry reported success' >&2; exit 1; }
  grep -Fq '[ERROR]' "$scratch/mail-subject" || { echo 'Interrupted retry was not reported' >&2; exit 1; }
  [[ $(grep -c '^lxc exec m2 -- tar ' "$scratch/commands") == 1 ]] || { echo 'Interrupted retry continued' >&2; exit 1; }
  if find "$scratch/root/backup/dumps/m2" -maxdepth 1 -name '.m2-files.partial.*' -print | grep -q .; then echo 'Local partial remained during retry wait' >&2; exit 1; fi
  if find "$scratch/state" -maxdepth 1 -name 'm2-remote-*' -print | grep -q .; then echo 'Remote partial remained during retry wait' >&2; exit 1; fi
  echo 'Interrupted m2 retry check passed'
  exit 0
fi
if [[ "${1:-}" == socket-alb05 && "$rc" != 0 ]]; then
  echo 'Alb05 socket backup failed without a password' >&2
  exit 1
fi
if grep -Eq '^ssh .* rm /home/' "$scratch/commands"; then
  echo 'Automatic StorageBox deletion was attempted' >&2; exit 1
fi
if grep -Eq '^lxc exec .* -- apt-get (clean|autoclean|autoremove)' "$scratch/commands"; then
  echo 'Backup invoked package maintenance inside a container' >&2; exit 1
fi
expected_mails=1
[[ "${1:-}" != rerun && "${1:-}" != order-rerun && "${1:-}" != order-clock && "${1:-}" != order-tamper && "${1:-}" != order-interrupted ]] || expected_mails=2
case "${1:-}" in disk-space-low|disk-space-after|disk-space-error|disk-space-invalid|disk-space-mail-fail|storage-space-low|storage-space-after|storage-space-error|storage-space-invalid|storage-space-impossible|storage-space-timeout|storage-space-mail-fail) expected_mails=2 ;; esac
[[ $(wc -l <"$scratch/mail-calls") == "$expected_mails" ]] || { echo 'Incorrect notification count' >&2; exit 1; }
if [[ "${1:-}" == container-signal-* ]]; then
  service=${1#container-signal-}
  [[ "$rc" != 0 ]] || { echo 'Signal reported success' >&2; exit 1; }
  grep -Fq '[ERROR]' "$scratch/mail-subject" || { echo 'Signal notification missing error subject' >&2; exit 1; }
  grep -Fq "lxc start $service" "$scratch/commands" || { echo 'Container restart was not attempted after signal' >&2; exit 1; }
  grep -Eq "^lxc image rm $service-backup-temporal-" "$scratch/commands" || { echo 'Published image was not cleaned after signal' >&2; exit 1; }
  if find "$scratch/root/backup/dumps" -name '.*.partial.*' -print | grep -q .; then
    echo 'Temporary export remained after signal' >&2; exit 1
  fi
  echo 'Container signal recovery check passed'
  exit 0
fi
if [[ "${1:-}" == disk-signal-sync ]]; then
  [[ "$rc" != 0 ]] || { echo 'Interrupted synchronization reported success' >&2; exit 1; }
  grep -Fq '[ERROR]' "$scratch/mail-subject" || { echo 'Interrupted synchronization missing error email' >&2; exit 1; }
  grep -q '^umount ' "$scratch/commands" || { echo 'Second disk was not released after interruption' >&2; exit 1; }
  if find "$scratch/tmp" -name 'bunker4-current-run.*' -print | grep -q .; then echo 'Current-run list remained after interruption' >&2; exit 1; fi
  echo 'Interrupted disk synchronization check passed'
  exit 0
fi
if [[ "${1:-}" == all-artifacts-fail ]]; then
  [[ "$rc" != 0 ]] || { echo 'Missing valid artifacts reported success' >&2; exit 1; }
  grep -Fq 'No validated artifacts are available for second-disk sync' "$scratch/mail-body" || { echo 'Missing artifact-list failure in email' >&2; exit 1; }
  if grep -Eq '^rsync .*--files-from=' "$scratch/commands"; then echo 'Empty artifact list was synchronized' >&2; exit 1; fi
  grep -Eq '^rsync .*root/scripts' "$scratch/commands" || { echo 'Independent second-disk sync was skipped' >&2; exit 1; }
  if find "$scratch/tmp" -name 'bunker4-current-run.*' -print | grep -q .; then echo 'Empty current-run list remained' >&2; exit 1; fi
  echo 'Empty current-run artifact check passed'
  exit 0
fi
assert_remote_remnant() {
  local service="$1" pattern="$2" artifact hash_line
  local -a matches=()
  mapfile -d '' -t matches < <(find "$scratch/root/backup/dumps/$service" -maxdepth 1 -type f -name "$pattern" -print0)
  [[ ${#matches[@]} == 1 ]] || { echo 'Could not identify the current local artifact' >&2; return 1; }
  artifact=${matches[0]}
  hash_line=$(/usr/bin/sha256sum -- "$artifact")
  grep -Fxq -- "$hash_line" "$scratch/upload-hashes" || { echo 'Local artifact changed after upload attempt' >&2; return 1; }
  grep -Fxq "WARN | Possible partial upload on StorageBox: /home/$service/.${artifact##*/}.stage/${artifact##*/}.partial; inspect remote state manually" "$scratch/mail-body" || {
    echo 'Exact possible remote partial path missing from email' >&2; return 1;
  }
  if grep -Fq " rmdir /home/$service/.${artifact##*/}.stage" "$scratch/commands"; then
    echo 'Failed publication attempted to remove its staging directory' >&2; return 1
  fi
}
if [[ "${1:-}" != file-mktemp-alb05 ]]; then
  grep -Fq 'lxc exec alb05 -- tar ' "$scratch/commands" || { echo 'Sibling file archive was skipped' >&2; exit 1; }
fi
if [[ "${1:-}" != container-status-alb05 && "${1:-}" != container-stop-alb05 && "${1:-}" != container-mktemp-alb05 ]]; then
  grep -Fq 'lxc publish alb05 ' "$scratch/commands" || { echo 'Sibling container export was skipped' >&2; exit 1; }
fi
for db in camerica cursos; do
  cmp -s <(printf 'known-good\n') "$scratch/root/backup/dumps/alb05/$db-$(date +%F).sql.gz" || { echo 'Existing backup was changed' >&2; exit 1; }
  if grep -F "scp " "$scratch/commands" | grep -Fq "$db-$(date +%F).sql.gz"; then
    echo 'Stale same-day artifact was uploaded' >&2; exit 1
  fi
done
for service in certificados alb05 j h m2 balancer; do
  extension=.tar.gz
  [[ "$service" != m2 && "$service" != balancer ]] || extension=.tgz
  cmp -s <(printf 'known-good\n') "$scratch/root/backup/dumps/$service/$service-files-$(date +%F)$extension" || { echo 'Existing file backup was changed' >&2; exit 1; }
  if grep -F 'scp ' "$scratch/commands" | grep -Fq "$service-files-$(date +%F)$extension"; then
    echo 'Stale same-day file artifact was uploaded' >&2; exit 1
  fi
  cmp -s <(printf 'known-good\n') "$scratch/root/backup/dumps/$service/$service-container-$(date +%F).tar.gz" || { echo 'Existing container backup was changed' >&2; exit 1; }
  if grep -F 'scp ' "$scratch/commands" | grep -Fq "$service-container-$(date +%F).tar.gz"; then
    echo 'Stale same-day container artifact was uploaded' >&2; exit 1
  fi
done
cmp -s <(printf 'known-good\n') "$scratch/root/backup/dumps/hetzner01/hetzner01-$(date +%F).tar.gz" || { echo 'Existing host backup was changed' >&2; exit 1; }
if grep -F 'scp ' "$scratch/commands" | grep -Fq "hetzner01-$(date +%F).tar.gz"; then
  echo 'Stale same-day host artifact was uploaded' >&2; exit 1
fi

case "${1:-}" in
  order-success|order-rerun|order-clock|order-corrupt|order-gap|order-symlink|order-sync-fail|order-tamper|order-interrupted|order-record-race|order-record-race-after-check)
    if [[ "$1" == order-success || "$1" == order-rerun || "$1" == order-clock ]]; then
      [[ "$rc" == 0 ]] || { echo 'Ordered evidence run failed' >&2; exit 1; }
    else
      [[ "$rc" != 0 ]] || { echo 'Unsafe ordered evidence reported success' >&2; exit 1; }
      grep -Fq 'ordered set evidence for h on primary' "$scratch/mail-body" || { echo 'Ordered evidence failure not reported' >&2; exit 1; }
      grep -Eq '^scp .*contabo1' "$scratch/commands" || { echo 'Independent backup work was skipped' >&2; exit 1; }
    fi
    expected=1; [[ "$1" != order-rerun && "$1" != order-clock && "$1" != order-tamper && "$1" != order-interrupted ]] || expected=2
    for disk in primary second; do
      root="$scratch/root/backup/dumps"
      [[ "$disk" != second ]] || root="$scratch/mnt/disco2/root/backup/dumps"
      for service in certificados alb05 j h m2 balancer hetzner01; do
        if [[ "$disk" == primary && "$service" == h && "$1" != order-success && "$1" != order-rerun && "$1" != order-clock ]]; then continue; fi
        dir="$root/$service/.backup-order-v1"
        [[ -d "$dir" && ! -L "$dir" ]] || { echo 'Ordered evidence directory missing' >&2; exit 1; }
        [[ $(find "$dir" -mindepth 1 -maxdepth 1 -type f | wc -l) == "$expected" ]] || { echo 'Wrong ordered evidence count' >&2; exit 1; }
        for ((n=1; n<=expected; n++)); do
          printf -v seq '%010d' "$n"
          marker="$dir/$seq"
          mapfile -t lines <"$marker"
          [[ ${#lines[@]} == 6 && "${lines[0]}" == backup-order-v1 && "${lines[1]}" == $'service\t'"$service" && "${lines[2]}" == $'destination\t'"$disk" && "${lines[3]}" == $'sequence\t'"$seq" && "${lines[4]}" == $'record\t'* && "${lines[5]}" == $'sha256\t'* ]] || { echo 'Invalid ordered evidence' >&2; exit 1; }
          record=${lines[4]#*$'\t'}; digest=${lines[5]#*$'\t'}
          [[ "$record" == .backup-set-*.manifest && "$record" != */* && -f "$root/$service/$record" ]] || { echo 'Ordered evidence references an unsafe record' >&2; exit 1; }
          actual=$(/usr/bin/sha256sum "$root/$service/$record"); [[ "${actual%% *}" == "$digest" ]] || { echo 'Ordered evidence record hash mismatch' >&2; exit 1; }
        done
      done
    done
    if [[ "$1" == order-corrupt ]]; then grep -Fxq invalid "$scratch/root/backup/dumps/h/.backup-order-v1/0000000001" || exit 1; fi
    if [[ "$1" == order-gap ]]; then [[ ! -e "$scratch/root/backup/dumps/h/.backup-order-v1/0000000001" ]] || exit 1; fi
    if [[ "$1" == order-symlink ]]; then [[ -L "$scratch/root/backup/dumps/h/.backup-order-v1/0000000001" ]] || exit 1; fi
    if [[ "$1" == order-tamper || "$1" == order-interrupted ]]; then
      [[ ! -e "$scratch/root/backup/dumps/h/.backup-order-v1/0000000002" ]] || { echo 'Uncertain chain was extended' >&2; exit 1; }
    fi
    if [[ "$1" == order-record-race ]]; then
      [[ ! -e "$scratch/root/backup/dumps/h/.backup-order-v1/0000000001" ]] || { echo 'Stale ordered evidence was published' >&2; exit 1; }
    fi
    if [[ "$1" == order-record-race-after-check ]]; then
      [[ $(/usr/bin/stat -c '%h' "$scratch/root/backup/dumps/h/.backup-order-v1/0000000001") == 2 ]] || { echo 'Changed manifest did not freeze the chain' >&2; exit 1; }
    fi
    if [[ "$1" == order-interrupted ]]; then
      [[ $(/usr/bin/stat -c '%h' "$scratch/root/backup/dumps/h/.backup-order-v1/0000000001") == 2 ]] || { echo 'Interrupted publication lost its freeze marker' >&2; exit 1; }
    fi
    if [[ "$1" == order-clock ]]; then
      grep -Fq '2026-12-31_23-59-59' "$scratch/root/backup/dumps/h/.backup-order-v1/0000000001" || exit 1
      grep -Fq '2026-01-01_00-00-00' "$scratch/root/backup/dumps/h/.backup-order-v1/0000000002" || exit 1
    fi
    ;;
  host-scripts)
    if [[ "$rc" != 0 ]]; then
      echo 'Host script archive failed' >&2
      grep '^FAIL |' "$scratch/mail-body" >&2 || :
      grep -E '^(tar|gzip|/bin/tar):' "$scratch/output" >&2 || :
      exit 1
    fi
    mapfile -d '' -t host_archives < <(find "$scratch/root/backup/dumps/hetzner01" -maxdepth 1 -type f -name 'hetzner01-????-??-??_*.tar.gz' -print0)
    [[ ${#host_archives[@]} == 1 ]] || { echo 'Expected one new host archive' >&2; exit 1; }
    /bin/tar -tzf "${host_archives[0]}" >"$scratch/host-entries"
    for filename in backup.sh limpiar.sh backup-settings.sh env.example; do
      member="${scratch#/}/$filename"
      grep -Fxq "$member" "$scratch/host-entries" || { echo 'New script missing from host archive' >&2; exit 1; }
      /bin/tar -xOzf "${host_archives[0]}" "$member" | cmp -s "$scratch/$filename" - || { echo 'Archived script bytes changed' >&2; exit 1; }
    done
    for member in fixture-etc/config fixture-crontabs/root fixture-legacy-scripts/old-script; do
      grep -Fxq "${scratch#/}/$member" "$scratch/host-entries" || { echo 'Existing host archive member was skipped' >&2; exit 1; }
      /bin/tar -xOzf "${host_archives[0]}" "${scratch#/}/$member" | cmp -s "$scratch/$member" - || { echo 'Existing host archive member changed' >&2; exit 1; }
    done
    if grep -Eq '(^|/)\.env($|\.)' "$scratch/host-entries"; then echo 'Environment file was included in host archive' >&2; exit 1; fi
    hash_line=$(/usr/bin/sha256sum -- "${host_archives[0]}")
    grep -Fxq -- "$hash_line" "$scratch/upload-hashes" || { echo 'Host archive was not uploaded' >&2; exit 1; }
    cmp -s "${host_archives[0]}" "$scratch/mnt/disco2/root/backup/dumps/hetzner01/${host_archives[0]##*/}" || { echo 'Host archive was not copied to disk two' >&2; exit 1; }
    ;;
  host-scripts-missing|host-scripts-symlink|host-scripts-hardlink|host-scripts-hardlink-swap|host-scripts-overlap)
    [[ "$rc" != 0 ]] || { echo 'Unsafe script source reported success' >&2; exit 1; }
    grep -Eq 'Reject (missing or unsafe backup script source|backup script directory inside an archived tree)' "$scratch/mail-body" || { echo 'Unsafe script source was not reported' >&2; exit 1; }
    if grep -Eq '^tar -czf .*\.hetzner01\.partial\.' "$scratch/commands"; then echo 'Unsafe host archive was created' >&2; exit 1; fi
    if grep -Eq '^scp .*/hetzner01/.*\.partial' "$scratch/commands"; then echo 'Unsafe host archive was uploaded' >&2; exit 1; fi
    grep -Eq '^scp .*contabo1' "$scratch/commands" || { echo 'Independent contabo1 upload was skipped' >&2; exit 1; }
    ;;
  disk-space-low|disk-space-after|disk-space-error|disk-space-invalid|disk-space-mail-fail|storage-space-low|storage-space-after|storage-space-error|storage-space-invalid|storage-space-impossible|storage-space-timeout|storage-space-mail-fail)
    if [[ "$1" == *-mail-fail ]]; then
      [[ "$rc" != 0 ]] || { echo 'Capacity alert delivery failure reported success' >&2; exit 1; }
      grep -Fq 'Send destination capacity warning' "$scratch/mail-body" || { echo 'Capacity alert delivery failure missing from summary' >&2; exit 1; }
    else
      [[ "$rc" == 0 ]] || { echo 'Non-root capacity warning stopped independent work' >&2; exit 1; }
    fi
    grep -Fq '[WARN]' "$scratch/mail-subjects" || { echo 'Immediate capacity warning email missing' >&2; exit 1; }
    case "$1" in
      disk-space-low|disk-space-after|disk-space-mail-fail) grep -Fq 'Second backup disk free space is at or below 20 GiB' "$scratch/mail-body" || { echo 'Second-disk warning missing' >&2; exit 1; } ;;
      disk-space-error|disk-space-invalid) grep -Fq 'Could not measure second backup disk free space' "$scratch/mail-body" || { echo 'Second-disk measurement warning missing' >&2; exit 1; } ;;
      storage-space-low|storage-space-after|storage-space-mail-fail) grep -Fq 'StorageBox free space is at or below 20 GiB' "$scratch/mail-body" || { echo 'StorageBox warning missing' >&2; exit 1; } ;;
      storage-space-error|storage-space-invalid|storage-space-impossible|storage-space-timeout) grep -Fq 'Could not measure StorageBox free space' "$scratch/mail-body" || { echo 'StorageBox measurement warning missing' >&2; exit 1; } ;;
    esac
    [[ $(wc -l <"$scratch/sync-files") == 18 ]] || { echo 'Capacity warning skipped second-disk artifacts' >&2; exit 1; }
    grep -Eq '^scp .*contabo1' "$scratch/commands" || { echo 'Capacity warning skipped StorageBox upload' >&2; exit 1; }
    ;;
  m2-retry-once|m2-retry-twice|m2-retry-exhausted|m2-retry-cleanup-fail|m2-retry-wait-fail)
    case "$1" in
      m2-retry-once) expected_attempts=2; expected_waits=1 ;;
      m2-retry-twice|m2-retry-exhausted) expected_attempts=3; expected_waits=2 ;;
      m2-retry-wait-fail) expected_attempts=1; expected_waits=1 ;;
      m2-retry-cleanup-fail) expected_attempts=1; expected_waits=0 ;;
    esac
    [[ $(grep -c '^lxc exec m2 -- tar ' "$scratch/commands") == "$expected_attempts" ]] || { echo 'Incorrect m2 archive attempt count' >&2; exit 1; }
    waits=$(grep -c '^sleep 60$' "$scratch/commands" || :)
    [[ "$waits" == "$expected_waits" ]] || { echo 'Incorrect retry delay count' >&2; exit 1; }
    unique_paths=$(awk '$1 == "lxc" && $2 == "exec" && $3 == "m2" && $5 == "tar" { print $7 }' "$scratch/commands" | sort -u | wc -l)
    [[ "$unique_paths" == "$expected_attempts" ]] || { echo 'A retry reused a temporary archive path' >&2; exit 1; }
    sequence=$(awk '
      $1 == "lxc" && $2 == "exec" && $3 == "m2" && $5 == "mktemp" { print "mktemp" }
      $1 == "lxc" && $2 == "exec" && $3 == "m2" && $5 == "tar" { print "tar" }
      $1 == "lxc" && $2 == "exec" && $3 == "m2" && $5 == "rm" { print "rm" }
      $1 == "sleep" && $2 == "60" { print "wait" }
    ' "$scratch/commands")
    case "$1" in
      m2-retry-once) expected_sequence=$'mktemp\ntar\nrm\nwait\nmktemp\ntar\nrm' ;;
      m2-retry-twice|m2-retry-exhausted) expected_sequence=$'mktemp\ntar\nrm\nwait\nmktemp\ntar\nrm\nwait\nmktemp\ntar\nrm' ;;
      m2-retry-cleanup-fail) expected_sequence=$'mktemp\ntar\nrm' ;;
      m2-retry-wait-fail) expected_sequence=$'mktemp\ntar\nrm\nwait' ;;
    esac
    [[ "$sequence" == "$expected_sequence" ]] || { echo 'Incorrect retry operation order' >&2; exit 1; }
    if [[ "$1" != m2-retry-cleanup-fail ]]; then grep -Fq 'Retry file archive m2' "$scratch/mail-body" || { echo 'Retry was not reported' >&2; exit 1; }; fi
    grep -Eq '^scp .*moodle2_recuperada_contabo3.*\.partial' "$scratch/commands" || { echo 'M2 database upload was skipped' >&2; exit 1; }
    grep -Eq '^scp .*m2-container-.*\.partial' "$scratch/commands" || { echo 'M2 container upload was skipped' >&2; exit 1; }
    if [[ "$1" == m2-retry-once || "$1" == m2-retry-twice ]]; then
      [[ "$rc" == 0 ]] || { echo 'Successful retry reported failure' >&2; exit 1; }
      grep -Fq '[OK]' "$scratch/mail-subject" || { echo 'Successful retry email is not OK' >&2; exit 1; }
      grep -Eq '^scp .*m2-files-.*\.partial' "$scratch/commands" || { echo 'Successful retry was not uploaded' >&2; exit 1; }
      mapfile -d '' -t m2_files < <(find "$scratch/root/backup/dumps/m2" -maxdepth 1 -type f -name 'm2-files-????-??-??_*.tgz' -print0)
      [[ ${#m2_files[@]} == 1 ]] || { echo 'Successful retry did not publish exactly one new artifact' >&2; exit 1; }
      cmp -s "$scratch/archive.tar.gz" "${m2_files[0]}" || { echo 'Successful retry artifact changed' >&2; exit 1; }
      cmp -s "${m2_files[0]}" "$scratch/mnt/disco2/root/backup/dumps/m2/${m2_files[0]##*/}" || { echo 'Successful retry was not synchronized' >&2; exit 1; }
    else
      [[ "$rc" != 0 ]] || { echo 'Failed retry reported success' >&2; exit 1; }
      grep -Fq '[ERROR]' "$scratch/mail-subject" || { echo 'Failed retry was not reported' >&2; exit 1; }
      if grep -Eq '^lxc file pull m2/' "$scratch/commands" || grep -Eq '^scp .*m2-files-.*\.partial' "$scratch/commands"; then echo 'Failed m2 archive was pulled or uploaded' >&2; exit 1; fi
      case "$1" in
        m2-retry-exhausted) grep -Eq '^FAIL \| rc=1 \| .*Create file archive for m2' "$scratch/mail-body" || { echo 'Exhausted retry failure missing' >&2; exit 1; } ;;
        m2-retry-cleanup-fail) grep -Eq '^FAIL \| rc=42 \| .*Remove temporary container archive for m2' "$scratch/mail-body" || { echo 'Retry cleanup failure missing' >&2; exit 1; } ;;
        m2-retry-wait-fail) grep -Eq '^FAIL \| rc=42 \| .*Wait before retrying file archive for m2' "$scratch/mail-body" || { echo 'Retry delay failure missing' >&2; exit 1; } ;;
      esac
    fi
    if [[ "$1" != m2-retry-cleanup-fail ]] && find "$scratch/state" -maxdepth 1 -name 'm2-remote-*' -print | grep -q .; then echo 'Owned remote partial remains' >&2; exit 1; fi
    if find "$scratch/root/backup/dumps/m2" -maxdepth 1 -name '.m2-files.partial.*' -print | grep -q .; then echo 'Local partial remains' >&2; exit 1; fi
    ;;
  socket-alb05)
    for db in camerica cursos; do
      grep -Fxq "lxc exec alb05 --env MYSQL_PWD= -- mysqldump --protocol=SOCKET --user=b4_alb05_backup --skip-password --no-tablespaces $db" "$scratch/commands" || {
        echo 'Alb05 socket dump invocation was not used' >&2; exit 1
      }
      grep -Eq "^scp .*$db.*\\.partial" "$scratch/commands" || { echo 'Alb05 database upload was skipped' >&2; exit 1; }
    done
    grep -Fq '[OK]' "$scratch/mail-subject" || { echo 'Socket backup notification was not successful' >&2; exit 1; }
    ;;
  retired-site)
    [[ "$rc" == 0 ]] || { echo 'Retired-service check did not complete successfully' >&2; exit 1; }
    if grep -Eq 'site-eim|wordpress-eim' "$scratch/commands"; then
      echo 'Retired site-eim is still used by the backup' >&2
      exit 1
    fi
    grep -Eq '^scp .*camerica.*\.partial' "$scratch/commands" || { echo 'Alb05 backup was skipped' >&2; exit 1; }
    cmp -s <(printf 'historical-primary\n') "$scratch/root/backup/dumps/site-eim/historical-backup" || { echo 'Historical primary backup changed' >&2; exit 1; }
    cmp -s <(printf 'historical-secondary\n') "$scratch/mnt/disco2/root/backup/dumps/site-eim/historical-backup" || { echo 'Historical second-disk backup changed' >&2; exit 1; }
    if find "$scratch/root/backup/dumps/site-eim" "$scratch/mnt/disco2/root/backup/dumps/site-eim" -name '.backup-set-*.manifest' -print | grep -q .; then
      echo 'A retired service set record was created' >&2; exit 1
    fi
    ;;
  set-success|set-db-fail|set-disk-fail|set-disk-corrupt|set-hash-fail|set-manifest-fail|set-publish-fail|set-race-hash)
    primary="$scratch/root/backup/dumps"
    secondary="$scratch/mnt/disco2/root/backup/dumps"
    if [[ "$1" == set-success ]]; then
      [[ "$rc" == 0 ]] || { echo 'Complete set run failed' >&2; exit 1; }
    else
      [[ "$rc" != 0 ]] || { echo 'Incomplete set run reported success' >&2; exit 1; }
    fi
    for service in certificados alb05 j h m2 balancer hetzner01; do
      for root in "$primary" "$secondary"; do
        count=$(find "$root/$service" -maxdepth 1 -name '.backup-set-*.manifest' -type f | wc -l)
        expected=1
        if [[ "$1" == set-db-fail && "$service" == alb05 ]]; then expected=0; fi
        if [[ "$1" == set-hash-fail && "$service" == m2 ]]; then expected=0; fi
        if [[ "$1" == set-race-hash && "$service" == certificados ]]; then expected=0; fi
        if [[ ( "$1" == set-manifest-fail || "$1" == set-publish-fail ) && "$service" == h ]]; then expected=0; fi
        if [[ ( "$1" == set-disk-fail || "$1" == set-disk-corrupt ) && "$service" == certificados && "$root" == "$secondary" ]]; then expected=0; fi
        [[ "$count" == "$expected" ]] || { echo "Wrong complete-set evidence count for $service" >&2; exit 1; }
        if [[ "$expected" == 1 ]]; then
          mapfile -d '' -t records < <(find "$root/$service" -maxdepth 1 -name '.backup-set-*.manifest' -type f -print0)
          record=${records[0]}
          [[ $(sed -n '1p' "$record") == 'backup-set-v1' && $(sed -n '2p' "$record") == $'service\t'"$service" ]] || { echo 'Incorrect set record header' >&2; exit 1; }
          case "$service" in certificados|balancer) components=2 ;; alb05) components=4 ;; hetzner01) components=1 ;; *) components=3 ;; esac
          [[ $(grep -c '^artifact' "$record") == "$components" ]] || { echo 'Incorrect set component count' >&2; exit 1; }
          while IFS=$'\t' read -r tag digest name; do
            [[ "$tag" == artifact ]] || continue
            [[ "$digest" =~ ^[0-9a-f]{64}$ && "$name" != */* && -f "$root/$service/$name" ]] || { echo 'Invalid set component' >&2; exit 1; }
            actual=$(/usr/bin/sha256sum "$root/$service/$name"); actual=${actual%% *}
            [[ "$actual" == "$digest" ]] || { echo 'Set component hash mismatch' >&2; exit 1; }
          done <"$record"
        fi
      done
    done
    if [[ "$1" == set-disk-corrupt ]]; then grep -Fq 'Verify set component for certificados on second' "$scratch/mail-body" || { echo 'Corrupt second-disk set was not reported' >&2; exit 1; }; fi
    if [[ "$1" == set-hash-fail || "$1" == set-manifest-fail || "$1" == set-publish-fail ]]; then
      grep -Eq '^FAIL \| rc=42 \| .*complete-set record|^FAIL \| rc=42 \| .*Hash set component' "$scratch/mail-body" || { echo 'Set evidence failure was not reported' >&2; exit 1; }
    fi
    if [[ "$1" == set-race-hash ]]; then grep -Fq 'Set component changed while recording certificados on primary' "$scratch/mail-body" || { echo 'Concurrent modification was not reported' >&2; exit 1; }; fi
    if find "$primary" "$secondary" -name '.backup-set.partial.*' -print | grep -q .; then echo 'Temporary set record remains' >&2; exit 1; fi
    ;;
  contabo-success)
    [[ "$rc" == 0 ]] || { echo 'Contabo publication failed' >&2; exit 1; }
    cmp -s <(printf 'new-contabo-copy\n') "$scratch/remote-contabo" || { echo 'Contabo replacement failed' >&2; exit 1; }
    grep -Eq '^scp .* /home/contabo1/' "$scratch/commands" && { echo 'Unexpected direct copy' >&2; exit 1; }
    grep -Eq '^scp .*\.stage/backup-1-de-mes\.tgz\.partial$' "$scratch/commands" || { echo 'Contabo did not use staging' >&2; exit 1; }
    grep -Eq '^ssh .* mv /home/contabo1/.*\.partial /home/contabo1/backup-1-de-mes\.tgz$' "$scratch/commands" || { echo 'Fixed-name replacement was not attempted' >&2; exit 1; }
    ;;
  contabo-mv-ambiguous)
    [[ "$rc" != 0 ]] || { echo 'Ambiguous Contabo publication reported success' >&2; exit 1; }
    cmp -s <(printf 'new-contabo-copy\n') "$scratch/remote-contabo" || { echo 'Ambiguous replacement was not simulated' >&2; exit 1; }
    grep -Fq 'Final StorageBox target may already have been replaced: /home/contabo1/backup-1-de-mes.tgz' "$scratch/mail-body" || { echo 'Ambiguous replacement target was not reported' >&2; exit 1; }
    grep -Fq 'StorageBox staging directory may remain: /home/contabo1/.backup-1-de-mes.tgz.stage' "$scratch/mail-body" || { echo 'Ambiguous staging directory was not reported' >&2; exit 1; }
    if grep -Fq ' rmdir /home/contabo1/' "$scratch/commands"; then echo 'Ambiguous replacement attempted staging cleanup' >&2; exit 1; fi
    ;;
  contabo-scp-fail|contabo-mv-fail|contabo-dir-fail|contabo-stage-fail|contabo-missing)
    [[ "$rc" != 0 ]] || { echo 'Contabo failure reported success' >&2; exit 1; }
    cmp -s <(printf 'existing-contabo-copy\n') "$scratch/remote-contabo" || { echo 'Existing contabo copy changed after failure' >&2; exit 1; }
    grep -Fq '[ERROR]' "$scratch/mail-subject" || { echo 'Contabo failure missing from subject' >&2; exit 1; }
    grep -Eq '^FAIL \| rc=42 \| .*contabo1' "$scratch/mail-body" || { echo 'Contabo failure missing from email' >&2; exit 1; }
    if [[ "$1" == contabo-scp-fail || "$1" == contabo-mv-fail ]]; then
      [[ -f "$scratch/remote-contabo-stage" ]] || { echo 'Contabo partial was removed' >&2; exit 1; }
      grep -Fq 'Possible partial upload on StorageBox: /home/contabo1/.backup-1-de-mes.tgz.stage/backup-1-de-mes.tgz.partial' "$scratch/mail-body" || { echo 'Contabo partial missing from email' >&2; exit 1; }
    fi
    if grep -Fq ' rmdir /home/contabo1/' "$scratch/commands"; then echo 'Contabo failure attempted staging cleanup' >&2; exit 1; fi
    if [[ "$1" != contabo-mv-fail ]] && grep -Eq '^ssh .* mv .* /home/contabo1/backup-1-de-mes\.tgz$' "$scratch/commands"; then echo 'Contabo publication attempted after failure' >&2; exit 1; fi
    ;;
  dump-camerica|gzip-camerica|validate-camerica|scp-camerica|mv-camerica)
    [[ "$rc" != 0 ]] || { echo 'Failure reported success' >&2; exit 1; }
    grep -Fq '[ERROR]' "$scratch/mail-subject" || { echo 'Missing error notification' >&2; exit 1; }
    grep -Eq '^FAIL \| rc=42 \| .*camerica' "$scratch/mail-body" || { echo 'Failure status or artifact missing from email' >&2; exit 1; }
    grep -Eq '^scp .*cursos.*\.partial' "$scratch/commands" || { echo 'Sibling database was not uploaded' >&2; exit 1; }
    if [[ "$1" != scp-camerica && "$1" != mv-camerica ]] && grep -Eq '^scp .*camerica.*\.partial' "$scratch/commands"; then
      echo 'Failed database was uploaded' >&2; exit 1
    fi
    if [[ "$1" != mv-camerica ]] && grep -Eq '^ssh .*mv .*camerica' "$scratch/commands"; then
      echo 'Failed database was published remotely' >&2; exit 1
    fi
    if [[ "$1" == scp-camerica || "$1" == mv-camerica ]]; then
      grep -Eq '^WARN \| Possible partial upload on StorageBox: .*camerica.*\.partial' "$scratch/mail-body" || { echo 'Remote partial was not reported' >&2; exit 1; }
      assert_remote_remnant alb05 'camerica-????-??-??_??-??-??-????????.sql.gz'
    fi
    ;;
  dump-cursos)
    [[ "$rc" != 0 ]] || { echo 'Failure reported success' >&2; exit 1; }
    grep -Fq 'cursos' "$scratch/mail-body" || { echo 'Failed artifact missing from email' >&2; exit 1; }
    grep -Eq '^scp .*camerica.*\.partial' "$scratch/commands" || { echo 'Sibling database was not uploaded' >&2; exit 1; }
    if grep -Eq '^scp .*cursos.*\.partial' "$scratch/commands"; then echo 'Failed database was uploaded' >&2; exit 1; fi
    ;;
  dir-alb05)
    [[ "$rc" != 0 ]] || { echo 'Remote directory failure reported success' >&2; exit 1; }
    grep -Fq 'Prepare remote backup directory alb05' "$scratch/mail-body" || { echo 'Remote directory failure missing from email' >&2; exit 1; }
    if grep -Eq '^scp .*alb05/' "$scratch/commands"; then echo 'Upload attempted after remote directory failure' >&2; exit 1; fi
    ;;
  disk-rsync-fail)
    [[ "$rc" != 0 ]] || { echo 'Second-disk transfer failure reported success' >&2; exit 1; }
    grep -Eq '^FAIL \| rc=42 \| .*Sync validated artifact dumps/certificados/certificados-files-' "$scratch/mail-body" || { echo 'Failed second-disk artifact missing from email' >&2; exit 1; }
    [[ $(grep -c '^rsync .*--files-from=' "$scratch/commands") == 18 ]] || { echo 'Second-disk failure prevented sibling artifact transfers' >&2; exit 1; }
    grep -Eq '^rsync .*root/scripts' "$scratch/commands" || { echo 'Independent second-disk sync was skipped' >&2; exit 1; }
    grep -q '^umount ' "$scratch/commands" || { echo 'Second disk was not released after transfer failure' >&2; exit 1; }
    ;;
  remote-existing)
    cmp -s <(printf 'existing-remote-artifact\n') "$scratch/remote-existing" || { echo 'Existing remote artifact was overwritten' >&2; exit 1; }
    [[ "$rc" != 0 ]] || { echo 'Remote destination conflict reported success' >&2; exit 1; }
    grep -Eq '^FAIL \| rc=1 \| .*Publish remote' "$scratch/mail-body" || { echo 'Remote destination conflict was not reported' >&2; exit 1; }
    grep -Fq 'Possible partial upload on StorageBox' "$scratch/mail-body" || { echo 'Possible remote partial was not reported' >&2; exit 1; }
    if grep -E '^ssh .* rmdir ' "$scratch/commands" | grep -Fv '/home/contabo1/' | grep -q .; then echo 'Conflicting publication removed a staging directory' >&2; exit 1; fi
    ;;
  remote-partial-existing)
    cmp -s <(printf 'existing-remote-partial\n') "$scratch/remote-partial-existing" || { echo 'Existing remote partial was overwritten' >&2; exit 1; }
    [[ "$rc" == 0 ]] || { echo 'Independent staging failed unexpectedly' >&2; exit 1; }
    ;;
  tamper-symlink|tamper-missing)
    [[ "$rc" != 0 ]] || { echo 'Changed artifact reported success' >&2; exit 1; }
    grep -Eq '^FAIL \| rc=1 \| .*Skip missing or symlinked validated artifact dumps/alb05/camerica-' "$scratch/mail-body" || { echo 'Changed artifact was not identified in email' >&2; exit 1; }
    if grep -Eq '^dumps/alb05/camerica-' "$scratch/sync-files"; then echo 'Changed artifact was synchronized' >&2; exit 1; fi
    grep -Eq '^dumps/alb05/cursos-' "$scratch/sync-files" || { echo 'Valid sibling database was skipped' >&2; exit 1; }
    cmp -s <(printf 'outside-sentinel\n') "$scratch/outside-sentinel" || { echo 'Symlink target changed' >&2; exit 1; }
    ;;
  dump-joomlaeimbase|dump-wordpresshostelbase|dump-moodle2_recuperada_contabo3|validate-*|scp-*|mv-*)
    db=${1#*-}
    case "$db" in
      cursos) service=alb05 ;;
      joomlaeimbase) service=j ;;
      wordpresshostelbase) service=h ;;
      moodle2_recuperada_contabo3) service=m2 ;;
    esac
    [[ "$rc" != 0 ]] || { echo 'Database failure reported success' >&2; exit 1; }
    grep -Eq "^FAIL \\| rc=42 \\| .*$service/$db" "$scratch/mail-body" || { echo 'Database failure missing from email' >&2; exit 1; }
    cmp -s <(printf 'known-good\n') "$scratch/root/backup/dumps/$service/$db-$(date +%F).sql.gz" || { echo 'Existing database backup was changed' >&2; exit 1; }
    grep -Fq "lxc exec $service -- tar " "$scratch/commands" || { echo 'Sibling file archive was skipped' >&2; exit 1; }
    grep -Fq "lxc publish $service " "$scratch/commands" || { echo 'Sibling container export was skipped' >&2; exit 1; }
    if [[ "$1" != scp-* && "$1" != mv-* ]] && grep -Eq "^scp .*$db" "$scratch/commands"; then
      echo 'Failed database was uploaded' >&2; exit 1
    fi
    if [[ "$1" == scp-* || "$1" == mv-* ]]; then
      grep -Eq "^WARN \\| Possible partial upload on StorageBox: .*$db.*\\.partial" "$scratch/mail-body" || { echo 'Remote partial was not reported' >&2; exit 1; }
      assert_remote_remnant "$service" "$db-????-??-??_??-??-??-????????.sql.gz"
    fi
    ;;
  file-mktemp-*|file-tar-*|file-pull-*|file-clean-*|file-gzip-*|file-tarcheck-*|file-scp-*|file-mv-*)
    service=${1#file-}
    service=${service#*-}
    [[ "$rc" != 0 ]] || { echo 'File artifact failure reported success' >&2; exit 1; }
    grep -Eq "^FAIL \\| rc=42 \\| .*${service}" "$scratch/mail-body" || { echo 'File failure missing from email' >&2; exit 1; }
    extension=.tar.gz
    [[ "$service" != m2 && "$service" != balancer ]] || extension=.tgz
    cmp -s <(printf 'known-good\n') "$scratch/root/backup/dumps/$service/$service-files-$(date +%F)$extension" || { echo 'Existing file backup was changed' >&2; exit 1; }
    grep -Fq "lxc publish $service " "$scratch/commands" || { echo 'Sibling container export was skipped' >&2; exit 1; }
    case "$service" in
      alb05) db=camerica ;;
      j) db=joomlaeimbase ;;
      h) db=wordpresshostelbase ;;
      m2) db=moodle2_recuperada_contabo3 ;;
      *) db=cursos ;;
    esac
    grep -Eq "^scp .*$db.*\\.partial" "$scratch/commands" || { echo 'Independent database upload was skipped' >&2; exit 1; }
    if [[ "$1" != file-scp-* && "$1" != file-mv-* ]] && grep -Eq "^scp .*$service-files" "$scratch/commands"; then
      echo 'Failed file artifact was uploaded' >&2; exit 1
    fi
    if [[ "$1" == file-tar-* ]] && grep -Fq "lxc file pull $service/" "$scratch/commands"; then
      echo 'Failed archive was pulled' >&2; exit 1
    fi
    if [[ "$1" == file-tar-* && "$service" != m2 ]]; then
      [[ $(grep -c "^lxc exec $service -- tar " "$scratch/commands") == 1 ]] || { echo 'A non-m2 archive was retried' >&2; exit 1; }
      if grep -q '^sleep ' "$scratch/commands"; then echo 'Unexpected wait for a non-m2 failure' >&2; exit 1; fi
    fi
    if [[ "$1" == file-tar-* || "$1" == file-pull-* ]]; then
      grep -Fq "lxc exec $service -- rm " "$scratch/commands" || { echo 'Container partial cleanup was not attempted' >&2; exit 1; }
    fi
    if [[ "$1" == file-scp-* || "$1" == file-mv-* ]]; then
      grep -Eq "^WARN \\| Possible partial upload on StorageBox: .*$service-files.*\\.partial" "$scratch/mail-body" || { echo 'Remote partial was not reported' >&2; exit 1; }
      assert_remote_remnant "$service" "$service-files-????-??-??_??-??-??-????????$extension"
    fi
    ;;
  host-mktemp|host-tar|host-gzip|host-tarcheck|host-link|host-scp|host-mv|host-dir)
    [[ "$rc" != 0 ]] || { echo 'Host artifact failure reported success' >&2; exit 1; }
    grep -Eq '^FAIL \| rc=42 \| .*hetzner01' "$scratch/mail-body" || { echo 'Host artifact failure missing from email' >&2; exit 1; }
    grep -Eq '^scp .*contabo1' "$scratch/commands" || { echo 'Independent contabo1 upload was skipped' >&2; exit 1; }
    if [[ "$1" != host-scp && "$1" != host-mv ]] && grep -Eq '^scp .*/hetzner01/.*\.partial' "$scratch/commands"; then
      echo 'Failed host artifact was uploaded' >&2; exit 1
    fi
    if [[ "$1" == host-scp || "$1" == host-mv ]]; then
      grep -Eq '^WARN \| Possible partial upload on StorageBox: /home/hetzner01/.*\.partial' "$scratch/mail-body" || { echo 'Remote host partial was not reported' >&2; exit 1; }
      assert_remote_remnant hetzner01 'hetzner01-????-??-??_??-??-??-????????.tar.gz'
    fi
    if [[ "$1" == host-tar ]]; then
      grep -Eq '^FAIL \| rc=42 \| .*Create host file archive hetzner01$' "$scratch/mail-body" || { echo 'Exact host failure missing from email' >&2; exit 1; }
      grep -Fq " /etc /var/spool/cron/crontabs/ $scratch/root/scripts/" "$scratch/commands" || { echo 'Host archive sources changed' >&2; exit 1; }
    fi
    ;;
  container-status-*|container-stop-*|container-publish-*|container-export-*|container-image-clean-*|container-restart-*|container-gzip-*|container-tarcheck-*|container-extra-*|container-xz-*|container-missing-*|container-mktemp-*|container-link-*|container-scp-*|container-mv-*)
    service=${1#container-}
    case "$service" in image-clean-*) service=${service#image-clean-} ;; *) service=${service#*-} ;; esac
    [[ "$rc" != 0 ]] || { echo 'Container artifact failure reported success' >&2; exit 1; }
    grep -Eq "^FAIL \\| rc=(42|1) \\| .*${service}" "$scratch/mail-body" || { echo 'Container failure missing from email' >&2; exit 1; }
    grep -Eq "^scp .*$service-files.*\\.partial" "$scratch/commands" || { echo 'Sibling file upload was skipped' >&2; exit 1; }
    case "$service" in
      alb05) db=camerica ;; j) db=joomlaeimbase ;;
      h) db=wordpresshostelbase ;; m2) db=moodle2_recuperada_contabo3 ;; *) db=cursos ;;
    esac
    grep -Eq "^scp .*$db.*\\.partial" "$scratch/commands" || { echo 'Independent database upload was skipped' >&2; exit 1; }
    if [[ "$1" != container-scp-* && "$1" != container-mv-* ]] && grep -Eq "^scp .*$service-container-" "$scratch/commands"; then
      echo 'Failed container artifact was uploaded' >&2; exit 1
    fi
    if [[ "$1" == container-scp-* || "$1" == container-mv-* ]]; then
      grep -Eq "^WARN \\| Possible partial upload on StorageBox: .*$service-container-.*\\.partial" "$scratch/mail-body" || { echo 'Remote container partial was not reported' >&2; exit 1; }
      assert_remote_remnant "$service" "$service-container-????-??-??_??-??-??-????????.tar.gz"
    fi
    if [[ "$1" != container-status-* && "$1" != container-mktemp-* ]]; then
      grep -Fq "lxc start $service" "$scratch/commands" || { echo 'Stopped container restart was not attempted' >&2; exit 1; }
    fi
    if [[ "$1" == container-publish-* ]]; then
      if grep -Eq "^lxc image rm $service-" "$scratch/commands"; then
        echo 'Ambiguous image was deleted without ownership proof' >&2; exit 1
      fi
      grep -Fq "Possible orphaned image after failed publication for $service" "$scratch/mail-body" || {
        echo 'Possible orphan was not reported in email' >&2; exit 1;
      }
      grep -Fq "attempted alias $service-backup-temporal-" "$scratch/mail-body" || {
        echo 'Descriptive attempted alias missing from email' >&2; exit 1;
      }
    elif [[ "$1" != container-status-* && "$1" != container-mktemp-* && "$1" != container-stop-* ]]; then
      grep -Eq "^lxc image rm $service-" "$scratch/commands" || { echo 'Temporary image cleanup was not attempted' >&2; exit 1; }
    fi
    if [[ "$1" == container-restart-* && -f "$scratch/state/$service.stopped" ]]; then
      echo 'Container remained stopped after the recovery attempt' >&2; exit 1
    fi
    ;;
  success|rerun|apt-running)
    if [[ "$rc" != 0 ]]; then
      echo 'Successful mock run failed' >&2
      grep '^FAIL |' "$scratch/mail-body" >&2 || :
      exit 1
    fi
    for db in camerica cursos; do
      grep -Eq "^scp .*$db.*\\.partial" "$scratch/commands" || { echo 'Missing staged database upload' >&2; exit 1; }
      grep -Eq "^ssh .*mv .*$db" "$scratch/commands" || { echo 'Missing remote database publication' >&2; exit 1; }
      if [[ "$1" == rerun ]]; then
        count=$(find "$scratch/root/backup/dumps/alb05" -maxdepth 1 -name "$db-*.sql.gz" ! -name "$db-$(date +%F).sql.gz" -type f | wc -l)
        [[ "$count" == 2 ]] || { echo 'Same-day rerun did not retain two distinct artifacts' >&2; exit 1; }
        remote_count=$(awk -v db="$db" '$1 == "ssh" && $0 ~ / mv / && index($0, db) { print $NF }' "$scratch/commands" | sort -u | wc -l)
        [[ "$remote_count" == 2 ]] || { echo 'Same-day rerun reused a remote artifact name' >&2; exit 1; }
      fi
    done
    for pair in 'j:joomlaeimbase' 'h:wordpresshostelbase' 'm2:moodle2_recuperada_contabo3'; do
      service=${pair%%:*}
      db=${pair#*:}
      cmp -s <(printf 'known-good\n') "$scratch/root/backup/dumps/$service/$db-$(date +%F).sql.gz" || { echo 'Existing database backup was changed' >&2; exit 1; }
      grep -Eq "^scp .*$db.*\\.partial" "$scratch/commands" || { echo 'Missing staged database upload' >&2; exit 1; }
      grep -Eq "^ssh .*mv .*$db" "$scratch/commands" || { echo 'Missing remote database publication' >&2; exit 1; }
      if [[ "$1" == rerun ]]; then
        count=$(find "$scratch/root/backup/dumps/$service" -maxdepth 1 -name "$db-*.sql.gz" ! -name "$db-$(date +%F).sql.gz" -type f | wc -l)
        [[ "$count" == 2 ]] || { echo 'Same-day rerun did not retain two distinct artifacts' >&2; exit 1; }
      fi
    done
    for service in certificados alb05 j h m2 balancer; do
      extension=.tar.gz
      [[ "$service" != m2 && "$service" != balancer ]] || extension=.tgz
      grep -Eq "^lxc publish $service --alias $service-backup-temporal-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{2}-[0-9]{2}-[0-9]{2}-[[:alnum:]]{8}$" "$scratch/commands" || { echo 'Missing descriptive temporary image alias' >&2; exit 1; }
      grep -Eq "^scp .*$service-files.*\\.partial" "$scratch/commands" || { echo 'Missing staged file upload' >&2; exit 1; }
      grep -Eq "^ssh .*mv .*$service-files" "$scratch/commands" || { echo 'Missing remote file publication' >&2; exit 1; }
      expected=1
      [[ "$1" != rerun ]] || expected=2
      count=$(find "$scratch/root/backup/dumps/$service" -maxdepth 1 -name "$service-files-*$extension" ! -name "$service-files-$(date +%F)$extension" -type f | wc -l)
      [[ "$count" == "$expected" ]] || { echo 'Incorrect number of new file artifacts' >&2; exit 1; }
      grep -Eq "^scp .*$service-container-.*\\.partial" "$scratch/commands" || { echo 'Missing staged container upload' >&2; exit 1; }
      grep -Eq "^ssh .*mv .*$service-container-" "$scratch/commands" || { echo 'Missing remote container publication' >&2; exit 1; }
      count=$(find "$scratch/root/backup/dumps/$service" -maxdepth 1 -name "$service-container-*.tar.gz" ! -name "$service-container-$(date +%F).tar.gz" -type f | wc -l)
      [[ "$count" == "$expected" ]] || { echo 'Incorrect number of new container artifacts' >&2; exit 1; }
      if [[ "$1" == rerun ]]; then
        aliases=$(awk -v service="$service" '$1 == "lxc" && $2 == "publish" && $3 == service && $4 == "--alias" { print $5 }' "$scratch/commands" | sort -u | wc -l)
        [[ "$aliases" == 2 ]] || { echo 'Same-day rerun reused a temporary image alias' >&2; exit 1; }
      fi
    done
    publish_count=$(grep -c '^lxc publish ' "$scratch/commands")
    [[ "$publish_count" == "$((expected * 6))" ]] || { echo 'Unexpected number of image publications' >&2; exit 1; }
    rmdir_count=$(grep -c '^ssh .* rmdir /home/' "$scratch/commands")
    [[ "$rmdir_count" == "$((expected * 19))" ]] || { echo 'Unexpected number of empty staging-directory removals' >&2; exit 1; }
    if [[ "$1" == apt-running ]]; then
      for service in alb05 j; do
        grep -Fq "lxc stop $service" "$scratch/commands" || { echo 'Initially running container was not stopped' >&2; exit 1; }
        grep -Fq "lxc start $service" "$scratch/commands" || { echo 'Initially running container was not restarted' >&2; exit 1; }
      done
    elif grep -q '^lxc start ' "$scratch/commands"; then
      echo 'Initially stopped container was unexpectedly started' >&2; exit 1
    fi
    grep -Eq '^scp .*/hetzner01/.*\.partial' "$scratch/commands" || { echo 'Missing staged host upload' >&2; exit 1; }
    grep -Eq '^ssh .*mv .*/hetzner01/' "$scratch/commands" || { echo 'Missing remote host publication' >&2; exit 1; }
    expected=1
    [[ "$1" != rerun ]] || expected=2
    count=$(find "$scratch/root/backup/dumps/hetzner01" -maxdepth 1 -name 'hetzner01-*.tar.gz' ! -name "hetzner01-$(date +%F).tar.gz" -type f | wc -l)
    [[ "$count" == "$expected" ]] || { echo 'Incorrect number of new host artifacts' >&2; exit 1; }
    if [[ "$1" == rerun ]]; then
      remote_count=$(awk '$1 == "ssh" && $0 ~ / mv / && $0 ~ /\/hetzner01\// { print $NF }' "$scratch/commands" | sort -u | wc -l)
      [[ "$remote_count" == 2 ]] || { echo 'Same-day rerun reused a remote host artifact name' >&2; exit 1; }
    fi
    ;;
  *) echo 'Unknown test case' >&2; exit 2 ;;
esac
grep -Eq '^rsync .*--files-from=' "$scratch/commands" || { echo 'Validated artifacts were not synchronized to the second disk' >&2; exit 1; }
[[ -s "$scratch/sync-files" ]] || { echo 'Validated artifact list was empty' >&2; exit 1; }
if [[ "$1" == success || "$1" == rerun || "$1" == apt-running ]]; then
  expected_artifacts=18
  [[ "$1" != rerun ]] || expected_artifacts=36
  [[ $(wc -l <"$scratch/sync-files") == "$expected_artifacts" ]] || { echo 'Unexpected current-run artifact count' >&2; exit 1; }
  [[ $(grep -c '^rsync .*--files-from=' "$scratch/commands") == "$expected_artifacts" ]] || { echo 'Artifacts were not synchronized independently' >&2; exit 1; }
fi
if grep -Eq '^rsync .*--delete' "$scratch/commands"; then echo 'Unexpected destructive disk synchronization' >&2; exit 1; fi
for db in camerica cursos; do
  if grep -Fxq "dumps/alb05/$db-$(date +%F).sql.gz" "$scratch/sync-files"; then
    echo 'Stale database was included in second-disk synchronization' >&2; exit 1
  fi
done
if [[ "$1" == dump-camerica || "$1" == gzip-camerica || "$1" == validate-camerica ]]; then
  if grep -Eq '^dumps/alb05/camerica-' "$scratch/sync-files"; then echo 'Failed database was included in second-disk synchronization' >&2; exit 1; fi
  grep -Eq '^dumps/alb05/cursos-' "$scratch/sync-files" || { echo 'Valid sibling database was skipped on the second disk' >&2; exit 1; }
fi
if [[ "$1" == scp-camerica || "$1" == mv-camerica ]]; then
  grep -Eq '^dumps/alb05/camerica-' "$scratch/sync-files" || { echo 'Locally valid database was skipped after remote failure' >&2; exit 1; }
fi
if find "$scratch/tmp" -name 'bunker4-current-run.*' -print | grep -q .; then
  echo 'Current-run artifact list remained' >&2; exit 1
fi
if find "$scratch/root/backup/dumps" -name '.*.partial.*' -print | grep -q .; then
  echo 'Temporary local artifact remains' >&2; exit 1
fi
echo 'Independent backup artifact check passed'
