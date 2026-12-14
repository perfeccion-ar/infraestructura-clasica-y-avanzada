#!/bin/bash

echo ============================
echo Comenzando limpieza a las
date
echo

function borrar() {
	local NUMERO_COPIAS=$1
	local DIRECTORIO_BACKUP=$2
	local MASCARA=$3
        echo
        echo "Procesando folder $DIRECTORIO_BACKUP"
        echo "Mascara: $MASCARA"
	ARCHIVOS=($(ls $DIRECTORIO_BACKUP/$MASCARA -1 | sort))

	TAMANO_ARRAY=${#ARCHIVOS[@]}
	echo Cantidad de copias disponibles: $TAMANO_ARRAY
        echo Numero de copias a mantener: $NUMERO_COPIAS
        FIN_ARRAY=$(($TAMANO_ARRAY-$NUMERO_COPIAS))
        FIN_ARRAY_ABSOLUTIZADO=$( sed "s/-//" <<< $FIN_ARRAY )
	if [ "$TAMANO_ARRAY" -gt "$NUMERO_COPIAS" ]; then
          echo Borraré estas $FIN_ARRAY_ABSOLUTIZADO copias:
	  ARCHIVOS_A_BORRAR=( "${ARCHIVOS[@]:0:FIN_ARRAY_ABSOLUTIZADO}" )
	  for ARCHIVO in "${ARCHIVOS_A_BORRAR[@]}"; do
	    # echo borro $ARCHIVO
	    rm -fv $ARCHIVO
	  done
	else
	  echo "Hay solo $TAMANO_ARRAY copias disponibles: no se borraran"
	fi
}

echo Archivos de backup del segundo disco
NUMERO_COPIAS=3 # deberia ser suficiente para un mes y medio, la mitad del otro storage de backup

mount /dev/nvme0n1p1 /mnt/disco2
DIRECTORIO_BACKUP="/mnt/disco2/root/backup/dumps/balancer"

MASCARA="balancer-container-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="balancer-files-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="balancer-files-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

DIRECTORIO_BACKUP="/mnt/disco2/root/backup/dumps/h"

MASCARA="h-container-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="h-files-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="wordpresshostelbase-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

DIRECTORIO_BACKUP="/mnt/disco2/root/backup/dumps/hetzner01"

MASCARA="hetzner01-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

DIRECTORIO_BACKUP="/mnt/disco2/root/backup/dumps/j"

MASCARA="j-container-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="j-files-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="joomlaeimbase-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

DIRECTORIO_BACKUP="/mnt/disco2/root/backup/dumps/m2"

# Override para este servicio que es el que mas disco consume
NUMERO_COPIAS=3
MASCARA="m2-container-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="m2-files-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="moodle2_recuperada_contabo3-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

umount /mnt/disco2

echo Fin disco secundario, iniciando limpieza de disco principal

# NUMERO_COPIAS=12 # deberia ser suficiente para casi tres meses (hay meses con 5 semanas)
NUMERO_COPIAS=4 # deberia ser suficiente para casi un mes y medio
echo "Copias a mantener: $NUMERO_COPIAS"

echo Carpetas importantes de Hetzner01: scripts, /etc y crontabs
DIRECTORIO_BACKUP="/root/backup/dumps/hetzner01"

MASCARA="hetzner01*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

echo Balancer:
DIRECTORIO_BACKUP="/root/backup/dumps/balancer"

MASCARA="balancer-files*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="balancer-container*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

echo Hostel:
DIRECTORIO_BACKUP="/root/backup/dumps/h"

MASCARA="h-files*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="wordpresshostelbase*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="h-container*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

echo Joomla:
DIRECTORIO_BACKUP="/root/backup/dumps/j"

MASCARA="j-files*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="joomlaeimbase*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="j-container*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

echo Moodle 2:
DIRECTORIO_BACKUP="/root/backup/dumps/m2"

MASCARA="m2-files*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="moodle2_recuperada_contabo3*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="m2-container*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"


echo Alb05:
DIRECTORIO_BACKUP="/root/backup/dumps/alb05"

MASCARA="alb05-files*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="camerica-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"

MASCARA="cursos-*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"


MASCARA="alb05-container*"
borrar "$NUMERO_COPIAS" "$DIRECTORIO_BACKUP" "$MASCARA"


echo
echo Limpieza terminada a las
date
echo ======================================
