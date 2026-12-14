#!/bin/bash
set -E -o pipefail
umask 077

printf -v BACKUP_DATE '%(%Y-%m-%d)T' -1
printf -v RUN_STAMP '%(%Y-%m-%d_%H-%M-%S)T' -1
printf -v START_EPOCH '%(%s)T' -1
readonly BACKUP_DATE RUN_STAMP START_EPOCH
readonly MAIL_TO="sergio@eim.esc.edu.ar"
readonly SECOND_DISK_DEVICE="/dev/nvme1n1p1"

FAILURES=0
LAST_RC=0
SECOND_DISK_MOUNTED=0
declare -A PENDING_RESTARTS=()

LOG_DIR="/root/scripts"
INITIAL_SETUP_RC=0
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
    local command="${4:-unknown}"

    FAILURES=$((FAILURES + 1))
    if ! printf 'FAIL | rc=%s | line=%s | %s | command=%s\n' \
        "$rc" "$line" "$description" "$command" >>"$SUMMARY_FILE"; then
        printf 'ERROR: could not append failure to %s\n' "$SUMMARY_FILE" >&2
    fi
    printf 'ERROR: %s (rc=%s, line=%s)\n' "$description" "$rc" "$line" >&2
}

enable_error_trap() {
    trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR
}

on_error() {
    local rc="$1"
    local line="$2"
    local command="$3"
    trap - ERR
    record_failure "Unhandled command failure" "$rc" "$line" "$command"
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
        record_failure "$description" "$LAST_RC" "$LINENO" "$*"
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
        ((LAST_RC == 0)) || return 0
    fi

    unset 'PENDING_RESTARTS[$container]'
}

cleanup_pending_containers() {
    local container
    for container in "${!PENDING_RESTARTS[@]}"; do
        ensure_container_running "$container"
    done
}

cleanup_second_disk() {
    ((SECOND_DISK_MOUNTED == 1)) || return 0

    if findmnt -rn -S "$SECOND_DISK_DEVICE" -T /mnt/disco2 >/dev/null 2>&1; then
        run_step "Unmount second backup disk during cleanup" umount /mnt/disco2
        ((LAST_RC == 0)) || return 0
    fi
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

    printf '\nFULL BACKUP OUTPUT\n==================\n' >>"$MAIL_BODY"
    rc=$?
    ((rc == 0)) || record_failure "Write full-output heading" "$rc" "$LINENO" "printf"

    cat "$RUN_LOG" >>"$MAIL_BODY"
    rc=$?
    ((rc == 0)) || record_failure "Read backup log for email" "$rc" "$LINENO" "cat $RUN_LOG"
}

finalize() {
    local exit_code=$?
    local end_epoch duration finished_at subject mail_rc final_rc=0 metadata_rc

    trap - ERR EXIT
    trap '' INT TERM

    cleanup_pending_containers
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
    local container="$1"
    local image_alias="${container}-image"
    local export_path="/root/backup/dumps/${container}/${container}-container-${BACKUP_DATE}"
    local original_status rc export_ok=0

    original_status="$(lxc list "$container" --format csv -c s)"
    rc=$?
    if ((rc != 0)); then
        record_failure "Read state for container ${container}" "$rc" "$LINENO" "lxc list"
        return 0
    fi

    if [[ "$original_status" == "RUNNING" ]]; then
        PENDING_RESTARTS["$container"]=1
        run_step "Stop container ${container}" lxc stop "$container"
        if ((LAST_RC != 0)); then
            ensure_container_running "$container"
            return 0
        fi
    fi

    run_step "Publish container ${container} as ${image_alias}" lxc publish "$container" --alias "$image_alias"
    if ((LAST_RC == 0)); then
        run_step "Export image ${image_alias}" lxc image export "$image_alias" "$export_path"
        ((LAST_RC == 0)) && export_ok=1
        run_step "Remove temporary image ${image_alias}" lxc image rm "$image_alias"
    fi

    ensure_container_running "$container"

    if ((export_ok == 1)); then
        printf 'Container export created: %s.tar.gz\n' "$export_path"
    else
        printf 'Container export FAILED: %s\n' "$container" >&2
    fi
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

# Pre cleaning
salida=""
if salida="$(lxc list --format=json | jq -r '.[] | select(.state.status == "Running") | .name')"; then
    printf 'OK | List running containers for cache cleanup\n' >>"$SUMMARY_FILE" || \
        record_failure "Write cleanup inventory result" 1 "$LINENO" "summary append"
else
    rc=$?
    record_failure "List running containers for cache cleanup" "$rc" "$LINENO" "lxc list | jq"
fi

mapfile -t running_containers <<<"$salida"
for i in "${running_containers[@]}"; do
    [[ -n "$i" ]] || continue
    echo "Limpiando cache apt-get de $i"
    lxc exec "$i" -- apt-get clean
    lxc exec "$i" -- apt-get autoclean
    lxc exec "$i" -- apt-get autoremove -y
done

# Mkdir dump directories
mkdir -p /root/backup/dumps/j  /root/backup/dumps/h /root/backup/dumps/m2 /root/backup/dumps/hetzner01 /root/backup/dumps/alb05 /root/backup/dumps/site-eim /root/backup/dumps/certificados

### certificados ###########################################################################################

# Files

echo && echo -  Files Certificados

/snap/bin/lxc exec certificados -- tar -czf /tmp/certificados-files.tgz /home/ubuntu/diplomadigital /home/ubuntu/guada /home/ubuntu/my-streamlit-app/
lxc file pull certificados/tmp/certificados-files.tgz /root/backup/dumps/certificados/certificados-files-${BACKUP_DATE}.tar.gz
lxc exec certificados -- rm /tmp/certificados-files.tgz # lighter dump container

# Complete container, for quick restore

export_lxd_container_image certificados

echo && echo -  certificados to the StorageBox

echo && echo -  Tip: check with ftp u378313-sub1@u378313-sub1.your-storagebox.de

ssh -p 23 u378313-sub1@u378313-sub1.your-storagebox.de mkdir -p certificados
scp -P 23 /root/backup/dumps/certificados/certificados-files-${BACKUP_DATE}.tar.gz u378313-sub1@u378313-sub1.your-storagebox.de:/home/certificados
scp -P 23 /root/backup/dumps/certificados/certificados-container-${BACKUP_DATE}.tar.gz u378313-sub1@u378313-sub1.your-storagebox.de:/home/certificados

### alb05 ###########################################################################################

# Bases

/snap/bin/lxc exec alb05 -- mysqldump -u root -p'REDACTED' camerica | gzip > /tmp/camerica-${BACKUP_DATE}.sql.gz
mv /tmp/camerica-${BACKUP_DATE}.sql.gz /root/backup/dumps/alb05/

/snap/bin/lxc exec alb05 -- mysqldump -u root -p'REDACTED' cursos | gzip > /tmp/cursos-${BACKUP_DATE}.sql.gz
mv /tmp/cursos-${BACKUP_DATE}.sql.gz /root/backup/dumps/alb05/

# Files

echo && echo -  Files Alb05

/snap/bin/lxc exec alb05 -- tar -czf /tmp/alb05-files.tgz /etc /var/www
lxc file pull alb05/tmp/alb05-files.tgz /root/backup/dumps/alb05/alb05-files-${BACKUP_DATE}.tar.gz
lxc exec alb05 -- rm /tmp/alb05-files.tgz # lighter dump container

# Complete container, for quick restore

export_lxd_container_image alb05

echo && echo -  alb05 to the StorageBox

echo && echo -  Tip: check with ftp u378313-sub1@u378313-sub1.your-storagebox.de

ssh -p 23 u378313-sub1@u378313-sub1.your-storagebox.de mkdir -p alb05
scp -P 23 /root/backup/dumps/alb05/camerica-${BACKUP_DATE}.sql.gz u378313-sub1@u378313-sub1.your-storagebox.de:/home/alb05
scp -P 23 /root/backup/dumps/alb05/cursos-${BACKUP_DATE}.sql.gz u378313-sub1@u378313-sub1.your-storagebox.de:/home/alb05
scp -P 23 /root/backup/dumps/alb05/alb05-files-${BACKUP_DATE}.tar.gz u378313-sub1@u378313-sub1.your-storagebox.de:/home/alb05
scp -P 23 /root/backup/dumps/alb05/alb05-container-${BACKUP_DATE}.tar.gz u378313-sub1@u378313-sub1.your-storagebox.de:/home/alb05

### J ################################################################################################

# Bases

echo && echo -  Bases j

/snap/bin/lxc exec j -- mysqldump joomlaeimbase | gzip > /tmp/joomlaeimbase-${BACKUP_DATE}.sql.gz
mv /tmp/joomlaeimbase-${BACKUP_DATE}.sql.gz /root/backup/dumps/j/

# Files

echo && echo -  Files j

/snap/bin/lxc exec j -- tar -czf /tmp/j-files.tgz /etc /var/www
lxc file pull j/tmp/j-files.tgz /root/backup/dumps/j/j-files-${BACKUP_DATE}.tar.gz
lxc exec j -- rm /tmp/j-files.tgz # lighter dump container

# Complete container, for quick restore

export_lxd_container_image j

echo && echo -  j to the StorageBox

echo && echo -  Tip: check with ftp u378313-sub1@u378313-sub1.your-storagebox.de

ssh -p 23 u378313-sub1@u378313-sub1.your-storagebox.de mkdir -p j
scp -P 23 /root/backup/dumps/j/joomlaeimbase-${BACKUP_DATE}.sql.gz u378313-sub1@u378313-sub1.your-storagebox.de:/home/j
scp -P 23 /root/backup/dumps/j/j-files-${BACKUP_DATE}.tar.gz u378313-sub1@u378313-sub1.your-storagebox.de:/home/j
scp -P 23 /root/backup/dumps/j/j-container-${BACKUP_DATE}.tar.gz u378313-sub1@u378313-sub1.your-storagebox.de:/home/j

### site-eim ################################################################################################

# Bases

echo && echo -  Bases site-eim
# Contraseña usada aquí porque hice override con mysql-native-password durante la creación de la base, quitando auth_socket
# Ver procedimiento en https://gitlab.com/bunker4/infraestructura-clasica/-/wikis/Instalaci%C3%B3n-de-Wordpress-en-una-VPS/P%C3%A1gina-propia-en-Wordpress,-con-Apache2,-MySQL,-PHP-y-phpMyAdmin-(Stack-LAMP)#base-de-datos
/snap/bin/lxc exec site-eim -- mysqldump -u root -p'REDACTED' wordpress-eim | gzip > /tmp/wordpress-eim-${BACKUP_DATE}.sql.gz
mv /tmp/wordpress-eim-${BACKUP_DATE}.sql.gz /root/backup/dumps/site-eim

# Files

echo && echo -  Files site-eim

/snap/bin/lxc exec site-eim -- tar -czf /tmp/site-eim-files.tgz /etc /var/www
lxc file pull site-eim/tmp/site-eim-files.tgz /root/backup/dumps/site-eim/site-eim-files-${BACKUP_DATE}.tar.gz
lxc exec site-eim -- rm /tmp/site-eim-files.tgz # lighter dump container

# Complete container, for quick restore

export_lxd_container_image site-eim

echo && echo -  site-eim to the StorageBox

echo && echo -  Tip: check with ftp u378313-sub1@u378313-sub1.your-storagebox.de

ssh -p 23 u378313-sub1@u378313-sub1.your-storagebox.de mkdir -p site-eim
scp -P 23 /root/backup/dumps/site-eim/wordpress-eim-${BACKUP_DATE}.sql.gz u378313-sub1@u378313-sub1.your-storagebox.de:/home/site-eim
scp -P 23 /root/backup/dumps/site-eim/site-eim-files-${BACKUP_DATE}.tar.gz u378313-sub1@u378313-sub1.your-storagebox.de:/home/site-eim
scp -P 23 /root/backup/dumps/site-eim/site-eim-container-${BACKUP_DATE}.tar.gz u378313-sub1@u378313-sub1.your-storagebox.de:/home/site-eim

### H ################################################################################################

# Bases

echo && echo -  Bases h

/snap/bin/lxc exec h -- mysqldump wordpresshostelbase | gzip > /tmp/wordpresshostelbase-${BACKUP_DATE}.sql.gz
mv /tmp/wordpresshostelbase-${BACKUP_DATE}.sql.gz /root/backup/dumps/h/

# Files

echo && echo -  Files h

/snap/bin/lxc exec h -- tar -czf /tmp/h-files.tgz /etc /var/www
lxc file pull h/tmp/h-files.tgz /root/backup/dumps/h/h-files-${BACKUP_DATE}.tar.gz
lxc exec h -- rm /tmp/h-files.tgz # lighter dump container

# Complete container, for quick restore

export_lxd_container_image h

echo && echo -  h to the StorageBox

echo && echo -  Tip: check with ftp u378313-sub1@u378313-sub1.your-storagebox.de

ssh -p 23 u378313-sub1@u378313-sub1.your-storagebox.de mkdir -p h
scp -P 23 /root/backup/dumps/h/wordpresshostelbase-${BACKUP_DATE}.sql.gz u378313-sub1@u378313-sub1.your-storagebox.de:/home/h
scp -P 23 /root/backup/dumps/h/h-files-${BACKUP_DATE}.tar.gz u378313-sub1@u378313-sub1.your-storagebox.de:/home/h
scp -P 23 /root/backup/dumps/h/h-container-${BACKUP_DATE}.tar.gz u378313-sub1@u378313-sub1.your-storagebox.de:/home/h

### m2 ###############################################################################################

# Bases

echo && echo -  Bases m2

/snap/bin/lxc exec m2 -- mysqldump moodle2_recuperada_contabo3 | gzip > /tmp/moodle2_recuperada_contabo3-${BACKUP_DATE}.sql.gz
mv /tmp/moodle2_recuperada_contabo3-${BACKUP_DATE}.sql.gz /root/backup/dumps/m2/

# Files

echo && echo -  Files m2

/snap/bin/lxc exec m2 -- tar -czf /tmp/m2-files.tgz /etc /var/www /var/spool/cron/crontabs/ # yes, moodle crontabs too!
lxc file pull m2/tmp/m2-files.tgz /root/backup/dumps/m2/m2-files-${BACKUP_DATE}.tgz
lxc exec m2 -- rm /tmp/m2-files.tgz # lighter dump container

# Complete container, for quick restore

export_lxd_container_image m2

echo && echo -  m2 to the StorageBox

ssh -p 23 u378313-sub1@u378313-sub1.your-storagebox.de mkdir -p m2

scp -P 23 /root/backup/dumps/m2/moodle2_recuperada_contabo3-${BACKUP_DATE}.sql.gz u378313-sub1@u378313-sub1.your-storagebox.de:/home/m2
scp -P 23 /root/backup/dumps/m2/m2-files-${BACKUP_DATE}.tgz                       u378313-sub1@u378313-sub1.your-storagebox.de:/home/m2
scp -P 23 /root/backup/dumps/m2/m2-container-${BACKUP_DATE}.tar.gz                   u378313-sub1@u378313-sub1.your-storagebox.de:/home/m2

### balancer ##########################################################################################

# Files: web server raiz, etc, ssl certificates...

echo && echo -  Files balancer

# Important, by instance, to save the cronjobs of the balancer, there are the ingenious ways to renew the damm LetsEncrypt thing
/snap/bin/lxc exec balancer -- tar -czf /tmp/balancer-files-${BACKUP_DATE}.tgz /etc /var/www /var/spool/cron/crontabs/root

lxc file pull balancer/tmp/balancer-files-${BACKUP_DATE}.tgz /root/backup/dumps/balancer/
lxc exec balancer -- rm /tmp/balancer-files-${BACKUP_DATE}.tgz # lighter dump container

# Complete container, for quick restore

export_lxd_container_image balancer

echo && echo -  balancer to the StorageBox

ssh -p 23 u378313-sub1@u378313-sub1.your-storagebox.de mkdir -p balancer

scp -P 23 /root/backup/dumps/balancer/balancer-files-${BACKUP_DATE}.tgz     u378313-sub1@u378313-sub1.your-storagebox.de:/home/balancer
scp -P 23 /root/backup/dumps/balancer/balancer-container-${BACKUP_DATE}.tar.gz u378313-sub1@u378313-sub1.your-storagebox.de:/home/balancer

### hetzner01 ########################################################################################

# Files

echo && echo -  Files hetzner

tar czf /root/backup/dumps/hetzner01/hetzner01-${BACKUP_DATE}.tar.gz /etc /var/spool/cron/crontabs/ /root/scripts/

echo && echo -  Files hetzner01 to the StorageBox

ssh -p 23 u378313-sub1@u378313-sub1.your-storagebox.de mkdir -p hetzner01

scp -P 23 /root/backup/dumps/hetzner01/hetzner01-${BACKUP_DATE}.tar.gz u378313-sub1@u378313-sub1.your-storagebox.de:/home/hetzner01

### cp second disk ##################################################################################

echo && echo - Copying to second disk
if findmnt -rn -S "$SECOND_DISK_DEVICE" >/dev/null 2>&1; then
    record_failure "Skip second-disk copies because ${SECOND_DISK_DEVICE} was already mounted" 1 "$LINENO" "findmnt $SECOND_DISK_DEVICE"
    LAST_RC=1
elif findmnt -rn /mnt/disco2 >/dev/null 2>&1; then
    record_failure "Skip second-disk copies because /mnt/disco2 was already mounted" 1 "$LINENO" "findmnt /mnt/disco2"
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
fi

if ((LAST_RC == 0 && SECOND_DISK_MOUNTED == 1)); then

    run_step "Sync backup data to second disk" rsync -rltz --no-owner --no-group --no-perms /root/backup /mnt/disco2/root/
    run_step "Sync backup scripts to second disk" rsync -rltz --no-owner --no-group --no-perms /root/scripts /mnt/disco2/root/
    run_step "Sync crontabs to second disk" rsync -rltz --no-owner --no-group --no-perms /var/spool/cron/crontabs /mnt/disco2/

    run_step "Create second-disk home directory" mkdir -p /mnt/disco2/home/s
    run_step "Sync perfeccion.ar to second disk" rsync -rltz --no-owner --no-group --no-perms /home/s/perfeccion.ar /mnt/disco2/home/s
    run_step "Sync diplomadigital to second disk" rsync -rltz --no-owner --no-group --no-perms /home/s/diplomadigital /mnt/disco2/home/s

    run_step "Unmount second backup disk" umount /mnt/disco2
    ((LAST_RC == 0)) && SECOND_DISK_MOUNTED=0
else
    if ((SECOND_DISK_MOUNTED == 1)); then
        record_failure "Skip second-disk copies because mount failed" 1 "$LINENO" "mount /mnt/disco2"
        cleanup_second_disk
    fi
fi

#### contabo1 a Storagebox ##############################################################

echo && echo -  Contabo1 to the StorageBox

ssh -p 23 u378313-sub1@u378313-sub1.your-storagebox.de mkdir -p contabo1

scp -P 23 /root/backup/dumps/contabo1/backup-1-de-mes.tgz u378313-sub1@u378313-sub1.your-storagebox.de:/home/contabo1

# Ocupa mucho, ya no llega de moodle.eim.esc.edu.ar
# scp -P 23 /root/backup/dumps/contabo1/backup-15-de-mes.tgz u378313-sub1@u378313-sub1.your-storagebox.de:/home/contabo1

###################################################################################

echo && echo -  Info. Space in Storage:

ssh -p 23 u378313@u378313.your-storagebox.de ls -l
ssh -p 23 u378313@u378313.your-storagebox.de df -hT

echo - Clean with mc or filezilla, user u378313-sub1 - use ftp option. No sftp or scp.
### TODO #############################################################################################

# To unencrypt: cd /algunlado && gpg --batch --passphrase "REDACTED" --decrypt /root/backup/dumps/j-${BACKUP_DATE}-encriptado | tar -xzvf -
# echo && echo -  Second copy encrypted, to difficult ransom regex file extension finder
# tar czvpf - /root/backup/dumps/-j${BACKUP_DATE}.tgz | gpg --symmetric --cipher-algo aes256 --pinentry-mode=loopback --passphrase "REDACTED" -o /root/backup/dumps/j-${BACKUP_DATE}-encriptado

echo
echo '********** Backup steps completed; preparing summary ***********'
date
