echo ======================================================
echo Comienzo script a las 
date

echo "Comienzo script a las " >> /root/scripts/backup.log
echo "Comienzo script a las " >> /root/scripts/backup.err
date >> /root/scripts/backup.log
date >> /root/scripts/backup.err

echo ""
echo apagando VM
/usr/bin/sudo -H -u s bash -c 'VBoxManage controlvm srdep01 acpipowerbutton'
echo esperando 20 minutos antes de continuar
sleep 1200

mkdir /media/sdb1 -p

echo ""
echo Montando segundo disco
mount /dev/sdb1 /media/sdb1

echo "Sincronizando"
/usr/bin/rsync -a --exclude=/home/s/.gvfs --prune-empty-dirs /home/. /media/sdb1

echo ""
echo Comparando
echo Origen
du -sh /home/

echo Destino
du -sh /media/sdb1 --exclude='*tar.gz'

echo ""
echo "borrando oreganos viejos"
find /media/sdb1/s/Escritorio/MaquinasVirtuales/ -iname '*.tar.gz' -mtime +20 -delete

echo Comprimiendo
tar -cvzf /media/sdb1/s/Escritorio/MaquinasVirtuales/oregano.vdi-`date +%Y%m%d_%H%M%S`.tar.gz /home/s/Escritorio/MaquinasVirtuales/oregano.vdi

umount /media/sdb1
echo ""
echo Terminado a las
date

echo "Terminado a las " >> /root/scripts/backup.log
echo "Terminado a las " >> /root/scripts/backup.err
date >> /root/scripts/backup.log
date >> /root/scripts/backup.err
echo ======================================================
