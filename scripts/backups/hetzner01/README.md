# Copias de seguridad de Hetzner01

Este directorio contiene los scripts de respaldo y limpieza de Hetzner01. Las
políticas descritas corresponden al código del repositorio; su despliegue y el
resultado de una ejecución concreta deben comprobarse en el servidor.

**Antes de ejecutar una limpieza:** no existe un modo de simulación que muestre
los archivos y bytes que se borrarían. La limpieza puede eliminar respaldos
verificados e imágenes temporales de LXD. Las pruebas automatizadas indicadas
abajo usan datos temporales y comandos simulados, no son una prueba en producción.

## Archivos

| Archivo | Función |
| --- | --- |
| `backup.sh` | Genera y valida artefactos, los publica y registra conjuntos completos. |
| `limpiar.sh` | Limpia imágenes LXD identificables y aplica la retención de respaldos verificables. |
| `backup-settings.sh` | Carga la configuración compartida y comprueba la identidad del segundo disco. |
| `env.example` | Plantilla sin credenciales para la configuración local del host. |
| `tests/` | Pruebas que ejecutan copias temporales con rutas y comandos simulados. |
| [TODO.md](TODO.md) | Pendientes, decisiones, limitaciones y pruebas aún necesarias. |

## Configuración

En el servidor, los tres scripts y `.env` deben estar juntos. La ruta prevista
para ellos es `/root/Bunker4/infraestructura-clasica-y-avanzada/scripts/backups/hetzner01`;
eso no confirma que una versión determinada esté desplegada allí.

Usar `env.example` como referencia para crear `.env` **si aún no existe**, sin
sobrescribir una configuración existente. El directorio debe pertenecer a root y
no ser modificable por otros usuarios; `.env` debe pertenecer a root y tener
permisos `0600`. El archivo se interpreta como código Bash de confianza: no usar
contenido de origen desconocido. No incluir `.env` ni credenciales en Git.

Las variables `BACKUP_DISK_UUID` y `BACKUP_DISK_FSTYPE` identifican el segundo
disco. Ambas deben configurarse antes de usarlo. El respaldo de `alb05` también
requiere que la cuenta `b4_alb05_backup` esté preparada para autenticación local
por socket, como indica `env.example`.

El archivo versionado del host incluye los cuatro archivos del repositorio
`backup.sh`, `limpiar.sh`, `backup-settings.sh` y `env.example`, sin añadir el
`.env` de ese directorio por esa vía. **También incluye rutas históricas como
`/etc` y `/root/scripts`: no se garantiza que su contenido esté libre de secretos.**

## Retención y precauciones

- En el disco principal y en el segundo disco se conservan tres conjuntos completos
  verificables por servicio y destino. El orden de los conjuntos nuevos procede
  de registros por destino, no del reloj.
- Las copias históricas, incompletas o ambiguas que no puedan ordenarse y
  verificarse se conservan para revisión manual, incluso si hay más de tres.
  Para que un conjunto nuevo sea candidato a eliminación deben existir tres
  conjuntos verificables posteriores en ese mismo servicio y destino.
- Antes de borrar archivos de respaldo, la limpieza valida las evidencias y los
  hashes de ambos discos. Esto puede releer una cantidad considerable de datos.
  Un fallo de validación, evidencia dudosa o fallo al borrar respaldos detiene la
  retención; si ocurre durante un borrado, puede quedar un conjunto parcial que
  requiere revisión manual. Un fallo de la limpieza LXD se registra por separado
  y no impide por sí solo que continúe la retención de respaldos.
- No se aplica retención automática en StorageBox: se conservan también los
  archivos `.partial`. La excepción acordada es reemplazar
  `contabo1/backup-1-de-mes.tgz` después de completar la nueva subida; tras una
  publicación exitosa también se puede retirar el directorio temporal propio si
  quedó vacío.
- La limpieza LXD es independiente: solo intenta eliminar imágenes privadas con
  el alias exclusivo de respaldo reconocido y sin operaciones LXD activas. Las
  imágenes sin alias identificable se conservan. **Esta etapa ocurre antes de
  verificar la configuración y el montaje del segundo disco.**
- El operador acordó no mover ni borrar copias manualmente mientras se ejecutan
  `backup.sh` o `limpiar.sh`. El bloqueo compartido no controla otros procesos
  que no lo utilicen.

El respaldo avisa al llegar a **20 GiB libres**; en `/` evita iniciar nuevas
creaciones de artefactos si se alcanza el umbral o no puede medir el espacio.
No puede detener escrituras ya iniciadas ni impedir que otros procesos llenen el
disco. En el segundo disco y StorageBox avisa, pero no detiene la copia por ese
umbral; la consulta real de capacidad de StorageBox sigue sin verificarse.

Un hash coincidente demuestra igualdad de bytes, **no** que una restauración
funcione ni que la base de datos y los archivos sean consistentes entre sí. Las
pruebas de restauración y la consistencia entre capturas siguen pendientes.

## Pruebas locales

Desde la raíz del repositorio, estos ejemplos comprueban sintaxis y escenarios
simulados; no ejecutan directamente los scripts operativos:

```bash
cd scripts/backups/hetzner01
bash -n backup.sh
bash -n limpiar.sh
bash tests/test-artifacts.sh order-clock
bash tests/test-retention-safety.sh ordered-basic
bash tests/test-retention-safety.sh ordered-rm-fail
```

La batería documentada para la retención pasó 349 casos simulados y 27
comprobaciones estáticas; posteriormente pasaron tres pruebas adicionales. Eso
no sustituye la verificación en el servidor ni un simulacro de restauración.

## Dependencias y despliegue

Entre las dependencias se encuentran Bash, LXD/LXC, rsync, tar, gzip, SSH/SCP,
mail, utilidades de montaje y bloqueo, `jq`, `sha256sum` y `sync`, además de los
clientes de bases de datos necesarios en los contenedores. Las versiones mínimas
no están establecidas; ver [TODO.md](TODO.md).

Antes de cualquier despliegue, comparar el commit y los scripts con lo que hay
en el servidor, respaldar los archivos actuales, revisar configuración y
permisos y coordinar la ejecución con el operador. No habilitar cron ni ejecutar
una limpieza en producción sin autorización separada. El modo de simulación
solicitado y las restauraciones supervisadas continúan pendientes.
