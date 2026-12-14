  ssh root@$servidor "tar -cz --exclude='*.txt'  --exclude='*.bmp'  --exclude='*.zip' --exclude='*.xls' --exclude='*.xlsx' --exclude='*.csv' --exclude='*.eml' --exclude='*.doc' --exclude='*.docx' --exclude='*.kml' -f /root/backup/backup-produccion-$(date +%Y.%m.%d-%H%M%S).tar.gz /opt/apache-tomcat-8.5.53/webapps/SIGA-SC "

Atencion con el -f
http://superuser.com/a/559341/415047
