<p align="center"><img src="assets/pinguin.png" width="128" height="128" alt="Pingüino pixel art de perfil sobre fondo azul"></p>

<h1 align="center">Pingüin</h1>

<p align="center"><strong>Un servidor de Minecraft Java escrito en Goose.</strong><br>
Supervivencia multijugador en Windows x64 · 10 MiB de RAM con un jugador en la prueba local.</p>

<p align="center"><a href="docs/BUILD.md">Compilar</a> · <a href="docs/PLAYING.md">Jugar</a> · <a href="ROADMAP.md">Contribuir</a> · <a href="LICENSE">Apache 2.0</a></p>

Explora cuevas, mina hierro, construye una casa, cultiva y automatiza hornos con tolvas. El mundo y los inventarios se conservan al reiniciar.

### ¿Cuánta RAM usa?

| Servidor | RAM en reposo | RAM con 1 jugador | CPU con 1 jugador |
| --- | ---: | ---: | ---: |
| **Pingüin V9 · Goose** | **5,7 MiB** | **10,4 MiB** | **0,16 %** |
| Pumpkin 0.3.1 · Rust | 33,7 MiB | 110,7 MiB | 4,53 % |
| Vanilla 26.4.1 · Java | 666,4 MiB | 826,2 MiB | 14,82 % |

Una prueba por servidor en el mismo PC. Jugador quieto en el spawn y CPU como porcentaje de un núcleo lógico. Pingüin envió 9 columnas de chunks. Pumpkin y Vanilla enviaron 49 y ofrecen más mecánicas. [Método y datos](docs/BENCHMARKS.md#comparación-local-de-v9).

### Empieza aquí

1. Sigue la [guía de compilación](docs/BUILD.md) para preparar Goose y generar los registros de protocolo en tu equipo.
2. Ejecuta `./scripts/build.ps1 -Profile ReleasePortable`.
3. Prueba la supervivencia con `./scripts/package.ps1 -Preset daylight -Tag local`. Extrae el ZIP y conecta a `127.0.0.1:25573`.

**Experimental.** Java 26.4 y 26.4.1 probados por TCP con clientes de integración. Solo localhost. Faltan autenticación oficial, dimensiones y gran parte del contenido de Vanilla.

¿Quieres continuar el proyecto? La [arquitectura](docs/ARCHITECTURE.md), las [pruebas](docs/TESTING.md) y la [hoja de ruta](ROADMAP.md) tienen los puntos de entrada.

<sub>Proyecto independiente. Sin afiliación con Mojang ni Microsoft.</sub>
