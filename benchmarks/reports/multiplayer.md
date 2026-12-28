# Carga multijugador · Release · 28/12/2026

SHA-256 `8B44B91CB205362366038C3F93045B6003B011D9652612C01036C94D07E5A841`. Carpeta sin metadatos Git. Windows 11 26200, Ryzen 5 7600, 6 núcleos y 12 procesadores lógicos, 31,66 GiB de RAM visible. KernelOS Performance V6.2. Goose v2026.6, MSVC 19.44.35230, -O2.

## Escalera

Un proceso de servidor, un generador externo y un mundo plano temporal sin ediciones. Login completo 779, nueve columnas iniciales y mensajes de movimiento a 5 Hz por cliente con cruces de columna. Carga concentrada. Tras 11 s de calentamiento se tomaron cinco muestras y tres rondas de reemplazo del 20 % redondeado hacia arriba en cada nivel positivo. Se validaron estado, tráfico activo y continuidad de conexiones. No se decodificó cada réplica en la prueba masiva. La suite de dos jugadores verifica el contenido.

| Clientes | RSS MiB | Residente privada MiB | Private Bytes MiB | Δ RSS KiB/jug. | Δ privada KiB/jug. | Δ compromiso KiB/jug. | TPS 10 s | Mayor P99 ms |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 0 | 5,17 | 0,72 | 13,94 | — | — | — | 20,01 | 0,13 |
| 1 | 5,71 | 1,26 | 13,88 | 552,00 | 548,00 | -60,00 | 20,00 | 0,14 |
| 2 | 5,71 | 1,27 | 13,88 | 280,00 | 278,00 | -30,00 | 20,01 | 0,16 |
| 5 | 5,73 | 1,28 | 13,88 | 114,40 | 113,60 | -12,00 | 20,01 | 0,27 |
| 10 | 5,75 | 1,30 | 13,88 | 59,60 | 59,20 | -6,00 | 20,01 | 0,40 |
| 25 | 5,91 | 1,46 | 13,89 | 30,24 | 30,08 | -1,92 | 20,00 | 0,73 |
| 50 | 6,04 | 1,59 | 13,90 | 17,92 | 17,84 | -0,72 | 20,01 | 0,97 |
| 100 | 7,03 | 2,58 | 14,95 | 19,08 | 19,04 | 10,32 | 20,00 | 1,81 |
| 128 | 7,20 | 2,75 | 14,99 | 16,28 | 16,25 | 8,41 | 20,01 | 3,16 |

Medianas de fase estable salvo P99. Cada incremento usa la mediana del mismo proceso con cero jugadores. Pendientes por mínimos cuadrados de todos los niveles en KiB por cliente, 13,70 residente, 13,69 residente privada y 9,52 privada comprometida. Los valores incluyen crecimiento de buffers y cachés compartidas. La primera conexión activa la reserva para envío de columnas. Las pendientes no predicen cargas superiores.

En 69 muestras el TPS mínimo de 10 s fue 19,97. Al final de la escalera se completaron 3578 ticks en 179,03 s. P50, P95 y P99 acumulados de 0.0465, 1.0065 y 3.3309 ms. Máximo 11.2558 ms, 0 ticks de más de 50 ms y retraso máximo 17.1316 ms. La columna plana compartida se construyó una vez en 26 µs. El generador alcanzó 216,30 MiB de RSS. Se ejecutaron pruebas aisladas en la misma máquina durante parte de la escalera.

[JSON individual y agregado](../results/windows-load-20261228-051502770.json) · [CSV](../results/windows-load-20261228-051502770.csv)

## Repetición de 128 clientes

Proceso nuevo con niveles 0 y 128, calentamiento de 16 s por nivel, 12 muestras por nivel y cinco rondas de recambio de 26 jugadores. Tiempo total 65,63 s. Durante la fase estable de 128 clientes, medianas de 7,48 MiB residentes, 3,03 MiB residentes privados y 14,96 MiB de memoria privada comprometida. Incrementos a 128 respecto al nivel cero en el mismo orden, 18,44 / 18,41 / 8,19 KiB por cliente. CPU mediana del servidor 2,71 % de un procesador lógico y del generador 11,49 %. Mediana TPS 20,00.

El último informe cubre 1310 ticks, incluido reposo inicial y recambio. Media 0,441 ms, P50 0,116 ms, P95 1,262 ms, P99 4,189 ms, máximo 11,795 ms y cero ticks por encima de 50 ms. Retraso máximo de planificación 16,43 ms. El último sondeo registró 201 handles, un hilo de servidor sin ediciones y cero bytes en cola. No se midió una distribución exclusiva del intervalo de 128 jugadores. Los scripts guardan CPU del proceso en equivalentes de un procesador lógico. No se midió la distribución física por núcleo.

[JSON](../results/windows-load-20261228-051633062.json) · [CSV](../results/windows-load-20261228-051633062.csv)

Ambas ejecuciones alcanzaron el límite configurado sin identificar el límite físico. Faltan sesiones de horas, simulación compleja, ediciones masivas y una comparación equivalente con otros servidores. La variante de 100 clientes en results/REPORT.md corresponde a una compilación intermedia.

## Reproducción

```powershell
./scripts/build.ps1 -Profile Release
./scripts/load-benchmark.ps1 -Players '1,2,5,10,25,50,100,128'
./scripts/load-benchmark.ps1 -Players '128' -Samples 12 -WarmupSeconds 16 -ChurnRounds 5
```

Los criterios de parada usan MinTps 19,8, MaxP99 50 ms, MaxPrivateMiB 512, un ritmo de movimiento de al menos el 90 % del objetivo y continuidad de sesiones. Las colas se muestrean externamente. Falta detectar automáticamente su tendencia sostenida.
