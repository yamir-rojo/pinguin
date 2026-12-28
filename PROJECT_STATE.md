# Pingüin · 0.1.0-dev · 28/12/2026

Claraboya V9 experimental en build/Daylight-V9, 127.0.0.1:25573 con config/daylight.conf. Taller V8 sigue en 25572. Fundición V7 sigue en 25571. Cosecha V6 en build/Harvest-V6, 127.0.0.1:25570 con config/harvest.conf. Supervivencia V5 sigue en 25569. Living V4 permanece en 25568. Survival V3 permanece en 25567. El proceso original en 25565 y los ZIP anteriores se conservaron. Los ejecutables de la entrega multijugador están en build/reference-multiplayer. La publicación incluye el código fuente y el flujo de generación local de registros.

## Estado

- terrain.goose genera a partir de semilla terreno coherente, seis biomas, fuentes naturales, cuevas, minerales y vegetación. chunks.goose conserva 12 columnas base e incorpora diferencias en una copia. El cliente recibe 3 × 3 columnas, 24 secciones, paletas por bloque, alturas, luz solar vertical y lateral y luz de bloque por propagación local. La luz solar se recalcula en las columnas visibles afectadas por bloques opacos, con una zona de 44×44 bloques. Hojas y fluidos conservan el modelo de transparencia anterior.
- fauna.goose controla ocho plazas de criaturas, cuatro diurnas pasivas y cuatro nocturnas hostiles, combate, botín, reaparición y movimiento local. Navegación local de hostiles con hasta 96 nodos. Se guardan posiciones, salud y tiempos de reaparición.
- stations.goose guarda barriles, tolvas y hornos por posición, con dos fijos en el origen y hasta 4096 colocados. El servidor bloquea la rotura si contienen objetos o están abiertos. furnace.goose admite cubos de lava y guarda el recipiente. PNGW 5 lee PNGW 1 a 4 y migra en archivo separado con sufijo -v5. Prioridad de lectura -v5, -v4, -v3, -v2, base.
- Las tolvas conservan su dirección por etiqueta de bloque. Admiten las cuatro orientaciones laterales y hacia abajo. El módulo drop_physics.goose verifica 16 slots de objetos por tick y actualiza su altura al perder apoyo. La caída carece de interpolación, corrientes y combustión.
- automation.goose procesa hasta 16 tolvas por tanda de ocho ticks. Transfiere entre estaciones y recoge una pila completa del suelo por tanda. Publica las modificaciones de menús al confirmar el guardado. El generador volcanic separa las piscinas naturales de lava en terrain2.
- Las palas, hachas y azadas tienen recetas de madera, piedra y hierro, desgaste y usos en el mundo. survival.goose aplica daño residual de lava, apaga el fuego al tocar agua y sincroniza el indicador visual. El temporizador de fuego se reinicia al cargar.
- farming.goose evalúa trigo, zanahorias, patatas y remolacha en grupos de hasta cuatro plantas cercanas cada 40 ticks. Riego y luz aproximados. rules.goose controla clima, reloj, aparición, caídas y regeneración. Inventario y mesa comparten transferencia y fabricación múltiple.
- profiles.goose guarda posición, orientación, constantes vitales y XP por UUID. Revalida espacio libre y apoyo al entrar. Guardado en transacciones, cada 600 ticks con jugadores, al desconectar y al cerrar. progression.goose emite equipo y experiencia (105/106). Espadas y armadura de hierro usan inventario y mesa. Comandos experience y setspawn.
- water.goose programa hasta 32 celdas cada tres ticks, con cola de 4096 y reexploración de ediciones al cargar. Cubos por trazado de rayo. Lava cada 12 ticks, luz, daño, contacto con agua y solidificación. Arena y grava se asientan en la transacción del bloque, sin animación de caída.
- Pinguin.goose integra red, colisiones de caja, alcance, minería, colocación, teletransporte, reloj, clima y guardado. Un escritor serializa en una sola sustitución atómica cambios, inventarios, barril y objetos arrojados. El plano creativo conserva el formato anterior.
- inventory.goose, workstation.goose y barrel.goose controlan pilas, cursor, revisiones, rejillas 2×2 y 3×3, desgaste y un barril compartido. survival.goose calcula hambre, saturación, regeneración, caídas y ahogamiento.
- Perfiles de configuración separados. El repositorio conserva el original y el paquete con preset survival instala config/survival.conf como config/server.conf en 25567. El preset living usa config/living.conf en 25568. Mantener loopback.

## Verificación y continuación

```powershell
./scripts/test.ps1 -Profile Release -Gameplay
./Test-Multiplayer.ps1 -ServerPath build/Release/pinguin.exe
1,2,3,4 | ForEach-Object { ./Test-Migration.ps1 -Legacy $_ -ServerPath build/Release/pinguin.exe }
./scripts/package.ps1 -Preset daylight -Tag daylight-v9
node scripts/test-graphify.mjs
```

V8. Debug y Release pasaron protocolo, administración y multijugador. Release migró el mundo V7 preservando el hash original y pasó las regresiones de cultivos, lava natural, recogida y horno automatizado. SideHopper, Beetroot y DropPhysics pasaron en Debug, Release y ReleasePortable. El portable extraído coincide por SHA-256 con sus tres entradas de origen. En 25572 entraron juntos clientes 778 y 779. Graphify actualizado en los dos índices. Horizon pendiente.

V7. Debug pasó protocolo, administración, multijugador y migración PNGW 1–4 sin alterar originales. Release pasó Gameplay y se volvieron a probar supervivencia, lava natural, vegetales y ambos modos de Automation tras añadir la recogida. El ZIP extraído coincide por SHA-256 con sus tres entradas de origen. Portable pasó Collector, NaturalLava, Vegetables y Automation -Kiln. En 25571 entraron juntos clientes TCP 778 y 779 y Status volvió de dos a cero al salir. Graphify actualizado en ambos índices y prueba del adaptador aprobada. Horizon pendiente.

V6. Debug pasó protocolo, administración, multijugador y migraciones desde PNGW 1, 2 y 3 con comprobación del hash del original. Release pasó terreno, supervivencia, mesa, gravedad, horno, fauna, luz, agua, progresión, lava, armadura, almacenamiento, agricultura, crecimiento, transferencia rápida, recetas, reglas, horno colocado con lava y multijugador. El lanzador se interrumpió antes de Rules mientras se creaba el archivo. Los casos que faltaban pasaron por separado. ZIP extraído con hashes verificados. Storage, Growth, Rules y Furnace -Placed -LavaFuel pasaron en el portable. Dos clientes de integración 778/779 entraron juntos en el servidor de 25570. Graphify local y compartido y prueba del adaptador aprobados. Sin validación visual con Horizon.

Próximo trabajo. Mejorar atenuación solar por material y física continua. Preparar dimensiones y autenticación oficial. Validar con un perfil independiente de Horizon. Mantener loopback hasta implementar autenticación oficial. Reutilizar las pruebas locales sin repetir el benchmark de carga. Elegir una nueva etiqueta al empaquetar.
