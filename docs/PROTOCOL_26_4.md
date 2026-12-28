# Protocolo Java 26.4 y 26.4.1

## Matriz de compatibilidad

| Minecraft Java | Protocolo | Paquete conocido en configuración | Evidencia |
| --- | --- | --- | --- |
| [26.4](https://www.minecraft.net/en-us/article/minecraft-java-edition-26-4) | 778 | `minecraft`, `core`, `26.4` | IDs y layouts contrastados con ViaVersion. El cliente 26.4 no está preparado en esta máquina; la aceptación del paquete y el juego con un cliente 778 real quedan por verificar. |
| [26.4.1](https://www.minecraft.net/en-us/article/minecraft-java-edition-26-4-1) | 779 | `minecraft`, `core`, `26.4.1` | Referencia de paquetes y códecs de Horizon. Versiones de Horizon Nightly del 25 y 27 de diciembre de 2026 presentes, ambas con 26.4.1 preparado. El prototipo 779 anterior se probó en Horizon real para spawn, movimiento, carga de chunks y edición. |

La detección de instalaciones fue de solo lectura. Las dos versiones tienen números de protocolo distintos. Elegir el paquete conocido y la versión según el handshake. ViaVersion reutiliza las mismas tablas cliente/servidor para 778 y 779 y reescribe únicamente `set_game_rule` en el sentido cliente a servidor. Los paquetes de jugadores y entidades descritos aquí conservan sus IDs y campos. [Versiones de protocolo](https://github.com/ViaVersion/ViaVersion/blob/master/api/src/main/java/com/viaversion/viaversion/api/protocol/version/ProtocolVersion.java) · [Adaptador 778 → 779](https://github.com/ViaVersion/ViaVersion/blob/master/common/src/main/java/com/viaversion/viaversion/protocols/v26_4to26_4_1/Protocol26_4To26_4_1.java)

Los registros publicados de 26.4 y 26.4.1 contienen los mismos 379 identificadores para los 24 registros del catálogo de Pingüin. Son conjuntos de nombres. El orden de los registros dinámicos se establece al enviar cada lista al cliente. Para el registro estático de tipos de entidad, la tabla numérica 26.4 de ViaVersion coincide en las 163 entradas con el registro exportado por Horizon 26.4.1. `minecraft:player` tiene ID **161** en ambos (`A1 01` como VarInt). [Registros 26.4](https://github.com/misode/mcmeta/tree/26.4-registries) · [Registros 26.4.1](https://github.com/misode/mcmeta/tree/26.4.1-registries) · [Tabla numérica 26.4 de ViaVersion](https://github.com/ViaVersion/ViaVersion/blob/master/common/src/main/resources/assets/viaversion/data/identifiers-26.4.nbt)

## Juego, servidor → cliente

Los IDs son VarInt en el paquete y aquí se muestran también en hexadecimal. Enteros de ancho fijo, floats y UUID usan orden de red. `string` es longitud en bytes como VarInt seguida de UTF-8. `bool` y los ángulos compactos ocupan un byte. Para un ángulo compacto, cuantizar grados a 256 unidades por vuelta y conservar los ocho bits bajos.

| Paquete | ID | Campos en orden |
| --- | --- | --- |
| `player_info_update` | 72 / `0x48` | Máscara u8, cantidad VarInt, y para cada entrada UUID y campos de las acciones habilitadas en orden ascendente de bit. Para alta visible en creativo, máscara `0x0D` con nombre, cantidad de propiedades VarInt igual a cero, modo creativo VarInt igual a uno, y listado `true`. |
| `add_entity` | 1 / `0x01` | ID de entidad VarInt, UUID, tipo de entidad VarInt, X/Y/Z f64, velocidad `LpVec3`, pitch/yaw/yaw de cabeza en tres bytes, datos VarInt. Velocidad cero es un único byte `00` y datos de jugador se envían como VarInt cero. Enviar después de dar de alta el perfil con el mismo UUID. |
| `entity_position_sync` | 36 / `0x24` | ID de entidad VarInt, discriminante VarInt `0` para trayectoria lineal absoluta, X/Y/Z f64, yaw/pitch/yaw de cabeza f32, `onGround` bool. Para la variante escalonada, discriminante `1`, cantidad VarInt, pasos con X/Y/Z f64 y desplazamiento temporal VarInt, y bool de inicio inmediato; luego los mismos tres ángulos y suelo. |
| `move_entity_pos` | 55 / `0x37` | ID de entidad VarInt, propiedades VarInt, deltas X/Y/Z i16 para trayectoria lineal. Bit 0 de propiedades indica suelo; los bits desde 1 indican cantidad de pasos y se dejan a cero para el caso lineal. Deltas cuantizados a 1/4096 de bloque sobre la base de la última posición enviada. |
| `move_entity_pos_rot` | 56 / `0x38` | Variante pos seguida de yaw y pitch compactos. |
| `move_entity_rot` | 58 / `0x3A` | ID de entidad VarInt, `onGround` bool, yaw y pitch compactos. |
| `rotate_head` | 86 / `0x56` | ID de entidad VarInt y yaw de cabeza compacto. |
| `remove_entities` | 79 / `0x4F` | Cantidad VarInt e IDs de entidad VarInt. |
| `player_info_remove` | 71 / `0x47` | Cantidad VarInt y UUIDs de los perfiles a retirar. Eliminar la entidad visible antes de retirar su perfil. |

Bits de `player_info_update`, del menor al mayor.

1. Alta. Nombre y lista de propiedades del perfil.
2. Inicio de chat. Presencia bool y, si está presente, UUID de sesión, expiración i64, clave y firma como arreglos de bytes con longitud VarInt.
3. Modo de juego. VarInt.
4. Visibilidad en lista. Bool.
5. Latencia. VarInt.
6. Nombre mostrado. Componente NBT opcional.
7. Orden en lista. VarInt.
8. Sombrero. Bool.

Para evitar deriva en los deltas se cuantizan ambos extremos como `round(pos × 4096)` y se resta el valor de la base al del siguiente punto. Con delta cero el cliente conserva la coordenada base exacta. Si un delta no entra en i16, se puede enviar `entity_position_sync` con posición absoluta. Los deltas escalonados insertan un bool de inicio inmediato antes de los pasos, con tiempo VarInt y tres i16 por paso. [IDs de Horizon](https://github.com/horizon-rust/horizon/blob/main/crates/horizon-protocol/src/ids.rs) · [Códecs de juego](https://github.com/horizon-rust/horizon/blob/main/crates/horizon-protocol/src/packets/play.rs) · [Lista de jugadores](https://github.com/horizon-rust/horizon/blob/main/crates/horizon-protocol/src/packets/play/player_info.rs) · [LpVec3](https://github.com/horizon-rust/horizon/blob/main/crates/horizon-protocol/src/buf.rs)

## Juego, cliente → servidor

Los tamaños siguientes incluyen el ID VarInt del paquete, pero excluyen el prefijo de longitud del frame. En la confirmación de teletransporte se supone un ID de teletransporte que ocupa un byte.

| Paquete | ID | Tamaño | Campos |
| --- | --- | --- | --- |
| `accept_teleportation` | 0 / `0x00` | 34 | ID de teletransporte VarInt, X/Y/Z f64, yaw/pitch f32. Verificar ID y coordenadas antes de aceptar movimiento. |
| `move_player_pos` | 30 / `0x1E` | 26 | X/Y/Z f64, flags u8. |
| `move_player_pos_rot` | 31 / `0x1F` | 34 | X/Y/Z f64, yaw/pitch f32, flags u8. |
| `move_player_rot` | 32 / `0x20` | 10 | Yaw/pitch f32, flags u8. |
| `move_player_status_only` | 33 / `0x21` | 2 | Flags u8. |

En los flags, el bit 0 es `onGround` y el bit 1 es colisión horizontal. Validar los floats y el rango de coordenadas antes de calcular chunks o difundir información a otros clientes. `keep_alive` de juego usa ID 46 de servidor o 28 de cliente, con un i64 de red en ambos sentidos. [Referencia de paquetes 26.4.1](https://protocol.derklaro.dev/) · [Códecs de juego](https://github.com/horizon-rust/horizon/blob/main/crates/horizon-protocol/src/packets/play.rs)

Para conversación local, `system_chat` de servidor es `0x7D`, un componente NBT de red seguido de bool overlay. `chat` del cliente es `0x09`: mensaje string, timestamp i64, salt i64, firma opcional precedida de bool y `LastSeenUpdate` (desplazamiento VarInt, tres bytes de acuses y checksum i8). Se trata de formatos de transporte; no se valida identidad o firma en el modo local sin autenticación. [Códec de chat](https://github.com/horizon-rust/horizon/blob/main/crates/horizon-protocol/src/packets/play.rs)

El comparativo de layouts cubre los paquetes de presencia, movimiento, desconexión y mensajes descritos. La interoperabilidad de varios clientes, los estados de juego restantes y el soporte 778 integral requieren sus propias pruebas.

## Estado de esta compilación

| Nivel | Implementado | Probado automáticamente | Validado con cliente real |
| --- | --- | --- | --- |
| 1 · Detección y MOTD | Ambos protocolos | 779 | Pendiente |
| 2 · Login local y configuración | Ambos protocolos | 778 y 779 | Pendiente |
| 3 · Mundo, posición y columnas | Parcial, plano y procedural | 778 y 779, luz detallada en 779 | Pendiente |
| 4 · Interacción | Parcial, minería, recogida y fabricación | Ambos sentidos | Pendiente |
| 5 · Sesión compartida | Movimiento, altas, bajas y cambios de bloques | Dos clientes mixtos y carga sintética 779 | Pendiente |
| 6 · Comportamiento completo | Pendiente | Pendiente | Pendiente |
| Recursos gráficos del cliente | No aplicable | No aplicable | No aplicable |

Status selecciona 778 cuando lo solicita el sondeo y anuncia 779 de forma predeterminada. Login rechaza otros protocolos. Configuration exige coincidencia del paquete conocido y envía el catálogo sin valores de registro incrustados. Play admite 24 secciones y paletas uniformes o mixtas con 4096 entradas de bloques y biomas por sección, dos mapas de altura en terreno procedural y luz vertical. [Formato de columnas de Horizon](https://github.com/horizon-rust/horizon/blob/main/crates/horizon-protocol/src/chunk.rs). Se ensayaron los menús 0, 1 y 2, clics y componentes de desgaste, entidades de objetos y recogida, clima, salud y reaparición. Faltan componentes de inventario generales, negociación de compresión y autenticación de sesión. No se anuncia cifrado. No hay verificación de identidad.
