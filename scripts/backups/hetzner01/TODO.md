# Tareas pendientes de fiabilidad de las copias de seguridad de Hetzner01

Guía de configuración y funcionamiento: [README.md](README.md).
Las casillas marcadas indican el trabajo implementado y comprobado en el ámbito
descrito; no implican que el despliegue ni la restauración real estén verificados.

Alcance:

- `backup.sh` — flujo de copia de seguridad de producción copiado de `/root/scripts/backup.sh`.
- `limpiar.sh` — flujo de retención de producción copiado de `/root/scripts/limpiar.sh`.
- `backup-settings.sh` — funciones compartidas para cargar la configuración y comprobar el segundo disco.

No ejecutar ninguno de los dos scripts desde este repositorio. Implementar y probar los cambios con comandos simulados y directorios temporales antes de desplegarlos en `hetzner01`.

## Incidentes observados

- Los archivos de `m2` cambiaron repetidamente mientras `tar` leía los datos de Moodle (2026-10-26, 2026-11-01, 2026-11-14 y 2026-12-01).
- El archivo fallido de `m2` del 2026-12-01 se extrajo y subió igualmente porque el manejador global de errores registra los fallos y reanuda la ejecución.
- El segundo disco se quedó sin espacio el 2026-10-26, 2026-11-14, 2026-11-21 y 2026-12-01.
- En el momento de la inspección, `/root/backup` ocupaba aproximadamente 313 GB, el segundo disco tenía una capacidad aproximada de 477 GB y el sistema de archivos raíz estaba ocupado al 84%, con aproximadamente 67 GB disponibles.
- Los volcados locales incluían 389 archivos con fechas desde enero de 2025.

## P0 — evitar copias de seguridad inválidas y limpiezas inseguras

- [x] Corregir la discrepancia del dispositivo usado para la limpieza. Ambos scripts usan configuración compartida e identifican el segundo disco por UUID y tipo de sistema de archivos; hay pruebas simuladas. El comportamiento de una versión desplegada concreta debe verificarse por separado.
- [ ] Antes de borrar cualquier cosa, verificar el UUID esperado, el tipo de sistema de archivos, el punto de montaje y la estructura de directorios. No continuar si hay alguna discrepancia.
  La validación precede al borrado de archivos de respaldo, pero la limpieza independiente de imágenes LXD ocurre antes de cargar esa configuración y verificar el montaje.
- [ ] Añadir bloqueo y limpieza al recibir `EXIT` o señales en el script de limpieza para impedir ejecuciones concurrentes y garantizar que se desmonte todo disco montado por el script.
  El bloqueo compartido y las trampas están implementados y cubiertos con simulaciones; un fallo de desmontaje se informa, pero no puede garantizarse que el sistema operativo lo complete.
- [ ] Hacer que cada flujo de artefactos falle de forma segura: crear, validar, extraer y solo después subir. Un comando fallido debe impedir todos los pasos dependientes de ese artefacto.
- [ ] Escribir los artefactos con nombres temporales únicos, validarlos y renombrarlos de forma atómica a sus rutas definitivas solo si todo se realizó correctamente.
- [ ] Eliminar los artefactos parciales o inválidos del entorno local y de los contenedores después de una operación fallida. No subirlos a StorageBox ni copiarlos al segundo disco.
- [ ] Garantizar que la captura de la base de datos de `m2` y de `moodledata` sea consistente en un mismo instante. Pospuesto por decisión del operador: la poca actividad habitual durante el respaldo no garantiza consistencia; las capturas siguen realizándose por separado.
- [ ] Aplicar la misma revisión de consistencia a cada servicio que vuelca una base de datos en funcionamiento por separado de sus archivos.
- [ ] Validar los archivos empaquetados y los volcados SQL comprimidos antes de transferirlos y registrar los resultados de la validación en el resumen.

## P0 — credenciales y salida sensible

- [ ] Rotar todas las contraseñas y frases de acceso que estén incorporadas en los scripts copiados; considerarlas expuestas.
- [ ] Eliminar las contraseñas de bases de datos y las frases de cifrado del código fuente y de los argumentos de línea de comandos. Cargarlas desde archivos de configuración o credenciales accesibles solo por root.
- [ ] Garantizar que los resúmenes generados y los registros enviados por correo oculten las credenciales, los argumentos de comandos que contengan secretos y otros valores sensibles.
  El correo envía un resumen en vez del log completo y evita incluir argumentos de comandos en los fallos registrados. El log local captura salida de comandos y no se ha demostrado una redacción general de todos los posibles secretos.
- [ ] Revisar el historial del repositorio antes de publicar estos archivos. Si se incorporaron secretos en algún commit, eliminarlos del historial únicamente mediante un procedimiento de remediación de credenciales planificado explícitamente; la rotación sigue siendo obligatoria.

## P1 — gestión de retención y capacidad

- [x] Definir y documentar por separado la política de retención prevista para el disco local, el segundo disco y StorageBox. Su integración real sigue pendiente de verificación.
  Política confirmada: conservar tres conjuntos completos identificables por servicio y disco; conservar las copias antiguas, incompletas o ambiguas para revisión manual y no borrar automáticamente en StorageBox hasta contar con evidencia fiable en ese destino.
  La versión local de `limpiar.sh` elimina únicamente conjuntos antiguos con registros de orden verificables, tras comprobar tres conjuntos más recientes en ese destino. Conserva los archivos no identificados y los manifiestos anteriores; una anomalía detiene la limpieza y requiere revisión manual. Valida los hashes leyendo los archivos, lo que puede tardar y generar carga considerable en ambos discos. Los registros de conjuntos eliminados se conservan para mantener el orden y reconocer una limpieza completada. Una interrupción durante el borrado puede dejar un conjunto parcial que requerirá revisión manual.
  La limpieza de imágenes LXD identificables sigue siendo independiente. Los manifiestos existentes no prueban el orden de ejecución; los nuevos registros de orden son separados por servicio y destino y no modifican los manifiestos anteriores. Los hashes no prueban que una restauración funcione. La integración real sigue pendiente; no ejecutar en producción hasta completar las verificaciones y coordinar con el operador.
  La prohibición de borrado automático también incluye los archivos temporales `.partial`: si una transferencia falla, se informa en el correo para su inspección manual.
  Excepción autorizada: tras una publicación exitosa, el script puede eliminar únicamente el directorio temporal que creó para esa transferencia si está vacío. No debe borrar archivos ni directorios con contenido.
  La prueba aportada por el operador indica que `mv -n` no sobrescribió un destino existente y devolvió código 1. El flujo de publicación usa un directorio temporal exclusivo y se verificó con simulaciones; falta comprobar la integración real. Excepción autorizada: `contabo1/backup-1-de-mes.tgz` mantiene su nombre fijo y se reemplaza después de completar la nueva subida. Si la publicación devuelve un resultado ambiguo, el correo advierte que el destino podría haberse reemplazado y que la carpeta temporal podría permanecer.
- [ ] Completar y verificar la cobertura de retención para todas las familias actuales. La implementación ordenada incluye `certificados`, `alb05`, `j`, `h`, `m2`, `balancer` y `hetzner01` en ambos discos; la integración real sigue pendiente. `contabo1` usa la excepción remota de nombre fijo descrita arriba y no participa en esa retención. `site-eim` fue retirado del respaldo activo; sus copias anteriores deben conservarse para revisión manual.
- [x] Eliminar la regla de limpieza duplicada `balancer-files-*`.
- [ ] Identificar y eliminar las imágenes temporales huérfanas de LXD creadas por el respaldo, comprobando su pertenencia y evitando borrar imágenes en uso o de terceros.
  Las imágenes temporales usan alias con el formato `<contenedor>-backup-temporal-<fecha-hora>-<identificador>`. Si la publicación falla antes de asignar el alias, puede quedar una imagen sin ese nombre; el aviso por correo no demuestra por sí solo su pertenencia.
  La limpieza automática solo contempla imágenes privadas de contenedor con ese único alias y sin operaciones LXD activas; las imágenes sin alias o con otros alias se conservan para inspección manual.
- [x] Sustituir el procesamiento de la salida de `ls`, las expansiones sin comillas y `rm -fv $ARCHIVO` por enumeración y eliminación seguras; hay pruebas simuladas para rutas y nombres.
- [x] Definir el orden de los candidatos sin depender del orden de los nombres de archivo. La política aceptada usa secuencias verificables por servicio y destino en lugar de marcas de tiempo; los registros históricos sin orden fiable se conservan.
- [ ] Añadir un modo de simulación que muestre los archivos exactos y la cantidad de bytes que se eliminarían.
- [ ] Rechazar la limpieza cuando una máscara no coincida con ningún archivo, coincida con una ruta inesperada o un directorio enlazado simbólicamente, o incluya cualquier elemento fuera de las raíces de respaldo configuradas.
- [ ] Ejecutar la retención con suficiente anticipación para garantizar espacio para la siguiente copia de seguridad, conservando el último conjunto de restauración válido conocido hasta que se haya validado su reemplazo.
- [ ] Añadir comprobaciones previas de capacidad para el sistema de archivos raíz, el espacio temporal de los contenedores, el segundo disco y el destino remoto. Incluir un margen de seguridad y el tamaño esperado de los nuevos artefactos.
  La versión local alerta al llegar a 20 GiB (interpretación conservadora de 20 GB). Si `/` está por debajo del umbral o no puede medirse, omite nuevas operaciones de creación de artefactos; revisa también el segundo disco y StorageBox y avisa sin detener sus copias. Estas comprobaciones no detienen una escritura grande ya iniciada ni controlan otros procesos, por lo que no garantizan que `/` nunca se llene. La consulta real a StorageBox sigue sin probarse.
- [ ] Decidir explícitamente si el segundo disco es un espejo o un archivo independiente. Usar una política de eliminación de rsync solo después de esa decisión; no añadir `--delete` sin evaluarlo.
- [ ] Alertar antes de que la capacidad alcance un nivel crítico, en lugar de esperar a `ENOSPC`.

## P1 — corrección de la orquestación de copias de seguridad

- [ ] Sustituir el comportamiento global de «registrar y continuar» por pasos explícitos que tengan en cuenta las dependencias. Los servicios independientes pueden continuar, pero las operaciones dependientes de extracción, subida y sincronización deben detenerse si falla su productor.
  Para el archivo de `m2`, la versión local realiza hasta dos reintentos de creación, con un minuto entre intentos. Si ninguno tiene éxito, informa el fallo y no sube el archivo parcial; el resto de los artefactos independientes continúa.
- [ ] Mantener las garantías de recuperación de contenedores: cada contenedor detenido por el script debe reiniciarse tanto si hay éxito, fallo, señal o salida inesperada.
- [x] Usar alias temporales de imagen y rutas de artefactos únicos para que los datos obsoletos de una ejecución fallida no interfieran con la siguiente; existen pruebas simuladas. Las imágenes sin alias identificable siguen pendientes de revisión manual.
- [ ] Evitar que las ejecuciones repetidas el mismo día sobrescriban artefactos. Usar `RUN_STAMP` u otro identificador único de ejecución en los nombres de archivo y manifiestos.
- [ ] Validar que cada artefacto esperado pertenezca a la ejecución actual antes de subirlo.
- [ ] Generar un manifiesto por ejecución que incluya servicio, ruta del artefacto, tamaño, suma de comprobación, marca de tiempo y estado de validación.
  Existen registros por servicio y destino con ejecución, nombres y hashes; no incluyen todos los campos pedidos, como tamaño y estado explícito.
- [ ] Comprobar los resultados de las transferencias remotas y verificar el tamaño y la suma de comprobación remotos cuando sea posible.
- [ ] Hacer que la sincronización con el segundo disco dependa únicamente de los artefactos validados de la ejecución actual, no de todos los archivos acumulados en `/root/backup`.
  Los artefactos generados se sincronizan individualmente tras validarse; existen además sincronizaciones independientes de otras rutas.
  La versión local incluye `backup.sh`, `limpiar.sh`, `backup-settings.sh` y `env.example` del repositorio en el archivo del host, que luego se copia al segundo disco y a StorageBox. El `.env` del repositorio no se incluye por esa vía; no se crea una copia independiente de esa carpeta.
- [x] Retirar la limpieza de paquetes y especialmente la ejecución no supervisada de `apt-get autoremove -y` de la ruta crítica del respaldo, o trasladarlas a una tarea de mantenimiento controlada por separado.
- [ ] Garantizar que todos los directorios de volcado necesarios se declaren desde un único inventario de servicios; evitar omisiones manuales y bloques de servicios repetidos.

## P2 — mantenibilidad y observabilidad

- [ ] Refactorizar las definiciones de servicios como datos o configuración, junto con funciones reutilizables para volcar bases de datos, empaquetar archivos, exportar contenedores, validar y transferir.
- [ ] Añadir entradas estructuradas al resumen para los pasos dependientes omitidos, artefactos validados, bytes escritos, espacio libre antes y después, y acciones de retención.
- [ ] Conservar los registros operativos localmente con una política de retención explícita; no enviar registros completos ilimitados por correo de forma predeterminada.
- [ ] Distinguir los niveles de gravedad de advertencia, fallo de artefacto, fallo de servicio y fallo de infraestructura.
- [ ] Documentar las dependencias de ejecución y sus versiones mínimas (`bash`, LXD/LXC, rsync, tar, gzip, clientes de bases de datos, mail, SSH/SCP, `flock` y `findmnt`).
- [ ] Añadir comprobaciones de ShellCheck y de formato.

## Pruebas necesarias antes del despliegue

- [x] Comprobar la sintaxis de ambos scripts con `bash -n`. La batería simulada de la retención comprobó los archivos de shell individualmente.
- [x] Añadir pruebas automatizadas con comandos destructivos y remotos simulados y directorios temporales fuera del repositorio. La batería documentada pasó 349 casos funcionales y 27 comprobaciones estáticas, más tres pruebas de regresión adicionales.
- [ ] Demostrar que un fallo en `tar`, el volcado, la extracción, la validación o la subida no puede publicar un artefacto obsoleto o parcial.
- [ ] Demostrar que la limpieza nunca borra fuera de una raíz de respaldo autorizada y conserva la cantidad configurada de conjuntos de restauración válidos.
- [ ] Demostrar que un fallo de montaje, un UUID o punto de montaje incorrecto, las señales y una interrupción de rsync dejan el host en un estado seguro.
- [ ] Demostrar que un contenedor detenido se reinicia después de cada escenario de fallo probado.
- [ ] Demostrar que las ejecuciones repetidas el mismo día no pueden sobrescribir ni reutilizar artefactos de una ejecución anterior.
- [ ] Realizar un simulacro de restauración para cada clase de servicio: SQL más archivos, exportación completa de LXD, copia del segundo disco y copia de StorageBox. El operador realizará las pruebas manualmente en el futuro; mientras tanto, la restauración permanece sin verificar.
- [ ] Desplegar primero en modo de simulación, revisar el plan completo y después habilitar los cambios en producción en un paso autorizado por separado.
  El modo de simulación de limpieza aún no existe; no confundir las pruebas automatizadas con una simulación sobre los datos reales del servidor.

## Notas de despliegue

- Las copias del repositorio no se despliegan automáticamente en `/root/scripts`.
- Antes del despliegue, compararlas con los scripts en producción para detectar divergencias.
- Respaldar los scripts actuales de producción, desplegar de forma atómica, conservar los permisos de ejecución y registrar el commit desplegado.
- Ejecutar una copia de seguridad supervisada y una simulación supervisada de limpieza antes de restaurar la programación de cron.
