# Pingüin · trabajo local

Lee PROJECT_STATE.md y ROADMAP.md antes de editar. Revisa la compilación y los cambios existentes. Usa PowerShell 7 desde esta carpeta y conserva los mundos y las sesiones activas. Las pruebas trabajan en carpetas y puertos aislados.

## Navegación

Si existe graphify-out/graph.json, ejecuta `graphify query "nombre de función" --budget 400` antes de búsquedas amplias. Si falta, ejecuta `./scripts/graphify.ps1`. Tras un lote de cambios usa `./scripts/graphify.ps1 -Query stream_chunks` una vez. Este flujo ejecuta Graphify local y luego integra los archivos Goose. La extensión del proyecto requiere Node.js. Si falta, usa el mapa de docs/ARCHITECTURE.md y verifica las fuentes directamente. No subas el código a terceros.

## Verificación

Mantén el protocolo, el mundo y la administración en Goose. Limita C a adaptadores del sistema. Ejecuta `./scripts/test.ps1` y `./scripts/test.ps1 -Profile Release`. Registra resultados medidos y límites en PROJECT_STATE.md. No expongas puertos públicos, cambies el sistema, elimines datos del usuario ni publiques sin autorización.

Ejecuta también `./scripts/test.ps1 -Profile ReleasePortable` y `node scripts/test-graphify.mjs`. Usa `./scripts/load-benchmark.ps1` en un proceso separado. Identifica mediciones por SHA-256 y no reemplaces los archivos de benchmarks/baselines. No uses el puerto del servidor anterior.
