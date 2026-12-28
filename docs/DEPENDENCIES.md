# Dependencias

Inventario del prototipo Windows, revisado el 28 de diciembre de 2026. La columna de versiones identifica el entorno observado; solo Goose y el protocolo se fijan como base de las pruebas.

| Dependencia | Versión observada | Uso |
| --- | --- | --- |
| Goose y su biblioteca estándar | v2026.6, runtime `7dae532b125a` | Compilación nativa; módulos `std`, `os`, `binary` y `math`. El runtime empleado se enlaza al ejecutable. [Release oficial](https://github.com/aardappel/goose/releases/tag/v2026.6) |
| Visual Studio 2022 Build Tools | MSVC 19.44.35230, toolset 14.44.35207 x64 | Compila y enlaza el C generado y los adaptadores `tcp.c` y `console.c`. Confirmar mediante `goose toolchain`. [Herramientas MSVC](https://learn.microsoft.com/en-us/cpp/build/building-on-the-command-line) |
| Windows SDK y API de Windows | Windows SDK 10.0.26100.0 presente | Cabeceras de Winsock y biblioteca de importación `ws2_32.lib`. En ejecución Windows provee Winsock. [API de Windows Sockets](https://learn.microsoft.com/en-us/windows/win32/winsock/windows-sockets-start-page-2) |
| PowerShell | 7.7.1 | Ejecuta `Test-Pinguin.ps1`; cliente TCP de prueba mediante .NET. [PowerShell](https://github.com/PowerShell/PowerShell) |
| Minecraft Java / Horizon | Java 26.4.1, protocolo 779 | Cliente externo para pruebas; Horizon puede usar la instalación autorizada del jugador. El servidor se ejecuta como un binario nativo. [Protocolo 779](https://protocol.derklaro.dev/) · [Instalación de Horizon](https://playhorizon.dev/docs/install) |
| `registry-779.txt` | Identificadores de Java 26.4.1 | Tabla incluida en el binario por `embed_file`. Los identificadores proceden de la instalación local; el cliente ya posee los datos del paquete conocido. Revisar procedencia de este archivo antes de distribuir. [Nota de licencias](LICENSES.md) |

La receta actual enlaza los adaptadores C locales y los componentes requeridos del toolchain y del sistema. En el entorno consultado aparecen CMake 4.4.4 y paquetes opcionales integrados en el compilador Goose; el servidor no los invoca ni declara paquetes externos. Java y Horizon pertenecen al entorno de interoperabilidad. Rust y Node.js se usaron en microbenchmarks y diagnósticos previos. [Comandos de compilación de Goose](https://github.com/aardappel/goose/blob/v2026.6/docs/command_line.md)

## Candidatos sin incorporar

- **zlib v1.4**, licencia zlib. Primera opción para evaluar compresión de protocolo con un ABI C pequeño y límites de recursos explícitos. [Publicación](https://github.com/madler/zlib/releases/tag/v1.4) · [Licencia](https://zlib.net/zlib_license.html)
- **libdeflate v1.27**, MIT. Candidato para compresión de paquetes completos si mejora el perfil bajo la misma carga e interoperabilidad. [Publicación](https://github.com/ebiggers/libdeflate/releases/tag/v1.27) · [Licencia](https://github.com/ebiggers/libdeflate/blob/v1.27/COPYING)
- **Windows Performance Toolkit**. Herramientas WPR/WPA para pruebas de rendimiento. Se usa externamente y no integra código al ejecutable. [Documentación](https://learn.microsoft.com/en-us/windows-hardware/test/wpt/)

Fijar versión y origen de cada dependencia futura, comprobar sus archivos de licencia y mantener un inventario de lo efectivamente distribuido.
