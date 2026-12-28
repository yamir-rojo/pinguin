# Registro de cambios

## 0.1.0-dev · 2026-12-28

- Claraboya V9. Luz solar lateral, fuego residual que se apaga en agua, nueve recetas de herramientas y desgaste. Configuración local en 25573.

- Taller V8. Salidas laterales de tolvas, remolacha cultivable y caída de objetos al perder apoyo. Configuración local en 25572.

- Fundición V7. Configuración local en 25571, piscinas subterráneas iluminadas con generador independiente, zanahorias, patatas y cocción. Tolvas verticales de cinco espacios para barriles, hornos y recogida de pilas. PNGW 5 conserva los archivos anteriores al migrar.

- Se conserva el servidor para Java 26.4.1 con aparición creativa, luz, movimiento, descarga de columnas y persistencia de piedra y aire.
- Se añade consola local, estado de sesión, límite de cambios y mensaje configurable.
- Compilaciones Windows reproducibles, prueba de configuración y consola, paquete local y medición externa de arranque y reposo.
- Adaptador de navegación de código Goose para Graphify.
- Sesiones locales 778 y 779 independientes. Seguimiento de jugadores, rotación, movimiento relativo y absoluto, bajas y reingreso.
- Recepción incremental y salidas acotadas sin bloqueo. Una columna compartida y guardado atómico en un trabajador de Goose con acuse posterior.
- Motor de ticks a 50 ms, comandos players, tps y mspt, métricas de red, pruebas de integración y carga gradual. Graphify reconoce thread_fn y thread_spawn.
- V3 experimental con generador procedural v1, biomas, ríos, cuevas, árboles, minerales, caché limitada y alturas. El plano creativo sigue disponible.
- Supervivencia, inventario por UUID, recogida y transferencia de objetos, herramientas con desgaste, recetas 2×2 y 3×3, barril compartido, daño, muerte y reaparición.
- Nuevos comandos locales de juego y paquete con configuración de supervivencia independiente.

### Living V4 · experimental

- Horno compartido, combustible, vidrio, alimentos y fundición. Animales, combate, botín y criaturas nocturnas.
- Luz de bloque, antorchas, cubos, agua por niveles y asentamiento de arena y grava.
- PNGW 2 para supervivencia procedural. Guarda horno, hora y clima junto con el mundo. Migración en archivo separado desde PNGW 1.

### Supervivencia V5 · experimental

- Perfiles por UUID, experiencia, reaparición configurable y guardado de criaturas. PNGW 3 migra desde PNGW 1 y 2 en archivo separado.
- Armadura de hierro, espadas, recetas, desgaste y sincronización del equipo. Los hostiles sortean obstáculos cercanos.
- Lava, luz, daño y solidificación al tocar agua. Nuevo perfil local en 25569.

### Cosecha V6 · experimental

- Barriles y hornos por coordenadas, combustible de lava y migración de PNGW 1–3 a PNGW 4 por separado.
- Azadas, trigo, riego, fertilizante, cosecha, pan y fabricación por lotes. Traslado rápido de pilas.
- Reglas persistentes de mundo y clima con duración opcional. Perfil local en 25570.
