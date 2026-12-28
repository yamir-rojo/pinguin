# Guía de juego · Pingüin V9

Servidor experimental para Java 26.4 y 26.4.1. Funciona sin JVM. Solo escucha en 127.0.0.1. Los UUID locales carecen de autenticación. No reenviar el puerto ni exponer el servicio a Internet.

## Jugar en Claraboya V9

Compila el servidor con el preset daylight y conecta desde la misma máquina al puerto configurado. Escribe `stop` en la consola para cerrar y esperar los guardados.

Con la configuración incluida apareces en (0.5, 67, 0.5). Hay un barril compartido en (2, 67, 2) y un roble cerca de (6, 6) en el plano X/Z. Mantén pulsado para talar. Los recursos entran en el inventario. Puedes soltar una unidad o una pila y otro jugador puede recogerla.

- Un tronco en la cuadrícula produce cuatro tablones. Dos tablones en vertical producen cuatro palos. Cuatro tablones en cuadrado producen una mesa.
- Coloca la mesa y ábrela. Pon tres tablones o bloques de adoquín en la fila superior y dos palos debajo del centro para obtener un pico. Para un pico de hierro usa tres lingotes.
- Hay un horno compartido en (-2, 67, 2). Introduce hierro en bruto, arena, adoquín o carne cruda y usa carbón, tablones o troncos como combustible. Cada unidad tarda 200 pasos de horno. El progreso se guarda al cerrar con `stop`.
- Puedes cazar cerdos y ovejas, cocinar la carne y comerla. De noche aparecen criaturas hostiles. Usa `time 14000` para verlas y `time 1000` para volver al día.
- Coloca carbón sobre un palo para fabricar cuatro antorchas de suelo. En la mesa coloca hierro en las dos esquinas superiores y en el centro para obtener un cubo. Apunta a una fuente para llenarlo o a una superficie sólida para vaciarlo. El agua se extiende y retrocede. La arena y la grava sin apoyo se asientan de inmediato.
- El inventario se conserva al morir. Al reaparecer vuelves al punto del mundo con la salud recuperada. El servidor guarda posición, orientación, salud, hambre, oxígeno y experiencia por UUID. Al entrar, una posición obstruida, sin apoyo o en lava se sustituye por una aparición segura.
- Para fabricar una espada pon dos tablones, dos adoquines o dos lingotes de hierro en vertical y un palo debajo. El combate desgasta el arma. Fabrica casco, pechera, grebas o botas en la mesa con hierro. Mayús + clic permite equipar y quitar piezas. La armadura mitiga los ataques de criaturas. La caída, el ahogamiento y la lava siguen causando daño completo.
- Ganas experiencia al cazar, extraer carbón con pico y retirar material procesado del horno. Se conservan los puntos al morir. La barra aún no tiene usos de encantamiento.
- El generador `volcanic` añade piscinas de lava entre las alturas −58 y −40. También puedes conseguir lava con `give Ana lava_bucket 1`. Daña por contacto y emite luz. Al tocar agua, una fuente forma obsidiana y el flujo forma adoquín.

El sol se propaga lateralmente bajo techos y alrededor de entradas de cuevas. Al tocar lava puedes seguir ardiendo hasta 15 segundos con un punto de daño por segundo. El agua en los pies o la cabeza apaga el fuego.

En la mesa, una pala usa una unidad de material sobre dos palos verticales. Para la azada, coloca dos unidades juntas en la fila superior y dos palos debajo de un extremo. Para el hacha añade una tercera unidad bajo el otro extremo. Usa tablones, adoquín o hierro. Las palas aceleran la excavación de tierra, arena y grava. Las hachas aceleran la rotura de troncos y tablones.

## Agricultura y almacenamiento

Romper hierba corta también puede dar una zanahoria, una patata o semillas de remolacha. Siémbralas como el trigo. Una zanahoria o patata joven devuelve una unidad y una madura da tres. La remolacha madura da una raíz comestible y dos semillas. El horno convierte patatas en patatas asadas.

Para fabricar una tolva, coloca un barril en el centro de la mesa y cinco lingotes en las casillas 1, 3, 4, 6 y 8, numeradas por filas desde 1. Apunta a la cara superior con el siguiente contenedor en mano para apilar un barril, una tolva y otro barril. Abre con la mano vacía. Cada ocho ticks el servidor revisa hasta 16 tolvas. Cada una intenta enviar una unidad hacia abajo y recoger otra de arriba. Puedes alimentar un horno por arriba y extraer el producto por debajo. Sin otro contenedor encima, la tolva también recoge pilas arrojadas directamente sobre ella si caben completas. Para orientar la salida de lado, coloca la tolva contra la cara lateral del contenedor de destino. La entrada sigue arriba. Un horno alimentado de lado recibe combustible. Los objetos en el suelo caen al retirar su apoyo.

1. Rompe hierba corta para conseguir semillas. Fabrica una azada en la mesa con dos tablones juntos y dos palos en vertical debajo de uno de ellos.
2. Usa la azada sobre césped o tierra descubierta. Siembra en la cara superior y coloca agua a cuatro bloques o menos. Mantente a menos de 16 bloques y deja luz sobre la planta. El servidor comprueba el crecimiento en grupos pequeños cada 40 ticks.
3. Para acelerar el cultivo usa polvo de hueso. Cada hueso de las criaturas nocturnas produce tres unidades. Rompe el trigo maduro para obtener un trigo y dos semillas. Tres trigos en fila dan un pan.
4. En la mesa rodea el centro vacío con ocho tablones para obtener un barril o con ocho adoquines para un horno. Cada ubicación conserva su contenido y el progreso de cocción. Un cubo de lava aporta 20 000 pasos de combustible y devuelve el cubo vacío.
5. Para recuperar un contenedor colocado, vacíalo y cierra sus ventanas en todos los clientes. Los dos del origen se conservan. El límite de esta versión es de 4096 contenedores adicionales por mundo.

Usa Mayús + clic para mover pilas entre la barra rápida y la mochila o fabricar por lotes hasta agotar ingredientes o espacio.

## Configuración

Edita `config/server.conf` con el servidor detenido. Se acepta UTF-8 sin BOM, una clave por línea. El puerto de la línea de comandos prevalece sobre la configuración. Sin archivo se usa el plano creativo clásico en 25565.

| Clave | Valores |
| --- | --- |
| port | 1 a 65535 |
| motd | Hasta 256 bytes UTF-8 imprimibles |
| max_edits | 1 a 65536 cambios de bloque |
| generator | volcanic, procedural o flat |
| seed | Entero con signo de 64 bits |
| sea_level | 32 a 112 |
| generate_caves, generate_vegetation, daylight_cycle | true o false |
| gamemode | survival o creative |

El puerto, la carpeta, el generador y el modo seleccionan el archivo de mundo. El formato clásico conserva `pinguin-<puerto>.world`. V9 usa `pinguin-25573-terrain2-survival.world`. V8 usa `pinguin-25572-terrain2-survival.world`. V7 usa `pinguin-25571-terrain2-survival.world`. V6 usa `pinguin-25570-terrain1-survival.world`. Para importar un mundo procedural de supervivencia anterior, trabaja en otra carpeta con una copia del archivo y su configuración, manteniendo el puerto original libre. Al leer PNGW 1, 2, 3 o 4 con `generator=procedural` se conserva el original y se guarda en `pinguin-<puerto>-terrain1-survival-v5.world` (PNGW 5). Los siguientes arranques prefieren esa copia. No cambies la semilla ni las opciones del generador para ese archivo. Usa un directorio nuevo para otro mundo. Guarda una copia de la configuración y del mundo con el servidor detenido.

## Consola

`help`, `status`, `seed`, `players`, `tps`, `mspt`, `memory`, `chunks`, `entities`, `save`, `stop`. Ejemplos de administración local:

```
time 18000
weather storm 60
weather clear
gamerule doWeatherCycle true
gamerule fallDamage false
setspawn Ana
spawn Ana
experience Ana 25
teleport Ana 0 73 0
give Ana log 4
craft Ana
clear Ana
kill Ana
```

En supervivencia procedural, `gamerule` guarda los cambios de `doWeatherCycle`, `doDaylightCycle`, `doMobSpawning`, `fallDamage` y `naturalRegeneration`. Usa `true` o `false`. Una regla explícita del ciclo solar tiene prioridad sobre `daylight_cycle`. El clima automático empieza desactivado. `weather` admite una duración opcional en segundos de simulación.

`setspawn` usa la ubicación segura del jugador. `experience` suma puntos. Ambos requieren supervivencia procedural. Los cuatro últimos requieren supervivencia. `craft` convierte un tronco seleccionado en tablones. `give` admite log, planks, stick, table, barrel, hopper, furnace, carrot, potato, baked_potato, beetroot, beetroot_seeds, wooden_hoe, seeds, wheat, bone, bone_meal, iron, raw_iron, coal, torch, bucket, water_bucket, lava_bucket, wooden_sword, stone_sword, iron_sword, iron_helmet, iron_chestplate, iron_leggings, iron_boots, glass, gravel, stone, cobblestone, dirt, sand, apple y bread. `clear` vacía el inventario del jugador.

## Desarrollo

En el árbol de fuentes, `./scripts/test.ps1 -Profile Release -Gameplay` prueba terreno, supervivencia, fabricación, gravedad, horno, fauna, luz, agua, lava, progresión, armadura, cultivos, almacenamiento, tolvas, hortalizas, lava natural y reglas. `./scripts/package.ps1 -Preset daylight -Tag daylight-v9` crea el paquete con la configuración de supervivencia. Mantén el nombre del ZIP libre o elige otra etiqueta. El archivo del repositorio config/server.conf sigue usando el plano creativo. Consulta [PROJECT_STATE.md](../PROJECT_STATE.md) antes de editar.

La compatibilidad se verificó por TCP con clientes de integración. Siguen pendientes la validación visual en Horizon y con un cliente oficial, la física continua, la luz solar lateral y la navegación a larga distancia. Las criaturas conservan su estado, posición y tiempos de reaparición. El servidor guarda al desconectar, al cerrar y periódicamente con jugadores conectados. Proyecto independiente de Mojang y Microsoft.
