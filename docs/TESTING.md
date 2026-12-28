# Pruebas locales

Ejecutar desde pinguin en PowerShell 7. Las suites arrancan su propio proceso en loopback con un mundo temporal y puerto independiente. El cliente de integración vive en tests/WireClient.cs y solo se compila para pruebas.

```powershell
./scripts/test.ps1 -Profile Debug
./scripts/test.ps1 -Profile Release
./scripts/test.ps1 -Profile ReleasePortable
node scripts/test-graphify.mjs
```

| Prueba | Cobertura |
| --- | --- |
| Test-Pinguin.ps1 | Tramas excesivas, estado, ping, 779, registros, posición, luz, nueve columnas, cambios, reinicio y cruces en ambos ejes. |
| Test-Multiplayer.ps1 · TEST-01 a 03 | Login mixto 778/779, UUID y entidades distintas, visibilidad, rotación de cabeza, movimientos relativos, absolutos y tramas parciales. |
| TEST-04 a 07 | Destruir y colocar, dos acciones sobre la misma posición, baja y reconexión, Status durante Play y clientes defectuosos. |
| TEST-08, 09 y 11 | Persistencia después del reinicio, 20 ciclos, reutilización de ranuras, handles, archivo bloqueado y reintento. |
| Test-Admin.ps1 · TEST-10 | Configuración, UTF-8, consola, guardado, cierre, avance del reloj y distribución ordenada de MSPT. |
| test-graphify.mjs · TEST-12 | Índices con links y edges, módulos, llamadas, trabajadores, C, comentarios, actualización repetida, reubicación y eliminación. |

Los resultados de la entrega multijugador anterior están en [el registro de pruebas](../benchmarks/reports/tests.txt). Una prueba de handles acotados no descarta fugas lentas.

Para validar visualmente hacen falta perfiles autorizados independientes. Usar una carpeta vacía y un puerto libre. Revisar MOTD, aparición, cruce de columnas, ángulos, baja, reconexión, edición desde ambos clientes y restauración del mundo. Conservar las sesiones existentes.

Para V3 usa `./scripts/test.ps1 -Profile Release -Gameplay`. Test-Terrain valida el formato y la regeneración de columnas. Test-Survival verifica el tránsito de objetos, el guardado de bloques e inventarios, el barril compartido, clima, tiempo, colisiones y reaparición. Test-Workbench verifica la mesa 3×3, la fabricación de un pico y la persistencia del desgaste.

### Desde una copia nueva

Primero importa el registro de protocolo según [Compilación](BUILD.md). Después ejecuta `./scripts/test.ps1 -Profile Debug` para protocolo y multijugador o `./scripts/test.ps1 -Profile Release -Gameplay` para las mecánicas. Usa `Test-Migration.ps1` si ya dispones de las compilaciones históricas requeridas. Las pruebas deben usar mundos desechables y loopback.
