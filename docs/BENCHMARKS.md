# Mediciones de Pingüin

[Informe multijugador final](../benchmarks/reports/multiplayer.md) · [Pruebas](../benchmarks/reports/tests.txt)

## Comparación local de V9

Windows 11 x64 (build 26200), Ryzen 5 7600, 32 GiB. Una ejecución por servidor con un mundo nuevo de supervivencia, semilla `123456789`, protocolo 779, loopback y compresión de red desactivada. Se usó el mismo cliente de integración TCP sin renderizado. Se midió solo el proceso de servidor.

- Pingüin Claraboya V9, compilación nativa ReleasePortable, generador volcánico, 9 columnas enviadas.
- [Pumpkin 0.3.1 para Windows x64](https://github.com/Pumpkin-MC/Pumpkin/releases/tag/0.3.1%2B26.4.1-26.70), con Bedrock, plugins, Nether y End desactivados. Visión y simulación configuradas en 2. Envió 49 columnas distintas.
- [Servidor Vanilla 26.4.1](https://www.minecraft.net/en-us/download/server) con Temurin 25.0.5, `-Xms64M -Xmx1024M`, visión y simulación configuradas en 2. Envió 49 columnas distintas. El servidor inició también Nether y End.

Se esperaron ocho segundos tras la respuesta de estado y se tomó la RAM residente de reposo. Tras completar la conexión y recibir los primeros chunks, se esperaron otros ocho segundos. Se midió el incremento de tiempo de CPU del proceso durante diez segundos con el jugador quieto y se tomó una segunda lectura de RAM. El 100 % de CPU equivale a un procesador lógico ocupado todo el intervalo. Se comprobó al final que seguía conectado exactamente un jugador. Los valores de RAM usan el conjunto de trabajo de Windows.

Los valores comparan estas configuraciones en el spawn. Los generadores, la carga de chunks y la simulación difieren. El número de columnas enviadas tampoco mide las columnas que el servidor conserva en memoria. La prueba no mide exploración, picos, latencia con carga, rendimiento a escala ni paridad de funcionalidades.

[Datos de la prueba](../benchmarks/v9-local-comparison.csv).

## Línea base histórica

Medición del 28 de diciembre de 2026 en Windows 11, compilación 26200, con un AMD Ryzen 5 7600 de 12 procesadores lógicos. Se ejecutaron cinco instancias independientes del binario Release con el protocolo 779, cada una en un directorio temporal y un puerto local asignado por Windows.

| Métrica | Mediana |
| --- | ---: |
| Arranque hasta recibir el estado del servidor | 46,13 ms |
| Arranque hasta recibir la respuesta al ping | 46,17 ms |
| CPU en reposo, normalizada a un procesador lógico | 0,00 % medido |
| Memoria residente total | 4,99 MiB |
| Memoria residente privada | 0,61 MiB |

El cronómetro empieza al lanzar el proceso e incluye el sondeo de la conexión TCP. Las cinco respuestas de estado anunciaron el protocolo 779 y cero jugadores, y las cinco respuestas al ping devolvieron el valor exacto enviado por el cliente. Las mediciones de CPU y memoria se realizaron después de cerrar esa conexión, esperar 500 ms y observar unos dos segundos de reposo. El 0,00 % indica que Windows no registró un incremento de tiempo de CPU en esas ventanas.

Estas cifras describen un arranque local y el reposo con cero jugadores. Los informes posteriores incluyen jugadores y ticks. La memoria residente total incluye páginas compartidas y la privada solo cuenta páginas residentes exclusivas del proceso.

Desde la carpeta `pinguin`, con PowerShell 7:

```powershell
pwsh -File scripts/build.ps1 -Profile Release
pwsh -File scripts/benchmark.ps1
```

`-ServerPath`, `-Runs`, `-IdleMilliseconds` y `-OutputPath` permiten repetir la medición con otro binario, duración, número de ejecuciones o archivo de salida.

- [Mediciones en JSON](../benchmarks/windows-local.json)
- [Mediciones en CSV](../benchmarks/windows-local.csv)

## Reproducción y compilación final

El [ejecutable anterior](../benchmarks/baselines/before.exe) conserva el SHA-256 de la línea base. [Cinco repeticiones](../benchmarks/baselines/reproduction.json) dieron 43,89 ms hasta Status y los mismos 4,99 y 0,61 MiB. La [Release final](../benchmarks/results/idle-final.json) dio 43,95 ms hasta Status, 43,99 ms hasta Pong, 5,15 MiB residentes, 0,71 MiB residentes privados y 13,93 MiB de Private Bytes. Hay 160 KiB más de residencia y 108 KiB más de residencia privada que en la línea base. No hay evidencia suficiente de mejora de arranque.

TotalProcessorTime avanzó en múltiplos observados de 15,625 ms durante la escalera. La mediana de 0 ms de CPU en ventanas de unos dos segundos no permite concluir consumo nulo. Los valores negativos de compromiso incremental en niveles pequeños reflejan variaciones del proceso.

El MSPT suma tiempo monotónico activo del bucle, incluidas red y simulación, excluyendo la espera de select. El trabajo independiente del escritor aparece en la CPU del proceso. Los percentiles toman hasta 6000 intervalos completados. TPS usa 10, 60 o 300 s con el historial disponible al inicio. Aún no se completó una ventana de cinco minutos.

```powershell
./scripts/benchmark.ps1 -OutputPath ./benchmarks/results/idle-repeat.json
```
