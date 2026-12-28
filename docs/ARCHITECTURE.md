# Arquitectura de Pingüin

El hilo principal en Pinguin.goose es propietario de las conexiones, el estado de los jugadores y los cambios confirmados del mundo. El reloj monotónico de Goose dirige la simulación. El ejecutable usa Winsock en tcp.c y la consola y memoria de Windows en console.c. Los únicos componentes auxiliares de pruebas son externos al servidor.

| Duración | Datos y límites |
| --- | --- |
| Proceso | 136 descriptores como máximo. Hasta 128 en juego. Cola por conexión de hasta 2 MiB, con memoria reutilizable de slice_pool. |
| Mundo | Una columna plana o hasta 12 columnas procedurales en caché y hasta 65 536 diferencias de 9 bytes. Cada cliente recibe una ventana de 3 × 3. Supervivencia conserva los inventarios por UUID, el barril y hasta 256 objetos en suelo. |
| Sesión | Estado, UUID y nombre local, ID de entidad creciente sin reutilización, coordenadas y ángulos, seguimiento, trama de hasta 4096 bytes más cabecera, ping y plazos. |
| Tick | Trabajo entre esperas de select, reconciliación de visibilidad y movimiento cada 50 ms. Historial circular de hasta 6000 intervalos. |
| Guardado | Hasta 256 acciones ordenadas y una copia pendiente. El trabajador de Goose se crea con el primer guardado. |

## Flujo

1. tcp_poll usa select y sockets sin bloqueo. service lee una vez por conexión lista. receive_pending conserva fragmentos y dispatch recorre Handshake, Status, Login, Configuration y Play. Una escritura parcial conserva su desplazamiento. Un destinatario estancado pierde la sesión tras 5 s sin progreso o al llenar su cola.
2. send_world y stream_chunks envían el plano o generan las secciones bajo demanda con terrain.goose y chunks.goose. play valida teletransporte y coordenadas. simulate determina por pareja si corresponde alta, movimiento relativo, absoluto o baja. disconnect retira referencias antes de reutilizar una ranura.
3. poll_storage serializa acciones y envía una copia por qput a write_world. En el formato PNGW v1 se incluyen parámetros, diferencias, cuentas, barril y objetos. Solo después de la sustitución atómica correcta se publica la edición. Un error conserva el estado anterior. El ID de entidad impide entregar el acuse a otra sesión. close_storage drena las acciones antes de esperar al trabajador.
4. admin.goose lee config/server.conf y atiende comandos locales. La ruta de mundo depende del puerto y del directorio de trabajo. El arranque integra registry-779.txt y negocia el paquete base por protocolo.

Graphify requiere scripts/graphify.ps1 para añadir símbolos Goose y enlaces con C al índice nativo. Los enlaces spawns identifican trabajadores. Comprobar siempre las fuentes.
