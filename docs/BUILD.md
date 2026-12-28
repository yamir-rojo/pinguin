# Compilación de Windows

En Windows x64 instala PowerShell 7.2 o posterior y Visual Studio Build Tools 2022 con la carga de trabajo de desarrollo de escritorio con C++ y Windows SDK. Abre PowerShell en la carpeta pinguin.

El archivo `registry-779.txt` se genera en tu equipo. Inicia una instancia desechable del [servidor oficial 26.4.1](https://www.minecraft.net/en-us/download/server) con Java 25 y acepta su EULA si estás de acuerdo. Para importar, configura esa instancia únicamente en loopback con `server-ip=127.0.0.1`, `server-port=25574`, `online-mode=false`, `network-compression-threshold=-1`, `white-list=false` y sin paquetes de datos adicionales. Arráncala y ejecuta el importador desde Pingüin. Puedes cerrar el servidor oficial después de la importación.

```powershell
./scripts/import-registries.ps1 -Port 25574
./scripts/bootstrap.ps1
./scripts/build.ps1 -Profile Release
./scripts/test.ps1 -Profile Release
./scripts/run.ps1 -Profile Release -Port 25575
```

El arranque busca Goose v2026.6 en .tools, LocalAppData y PATH. En ausencia de esa versión descarga el ZIP oficial y contrasta SHA256SUMS antes de extraerlo en .tools. La compilación usa MSVC y modo offline. Cada perfil tiene su propia caché y salida en build. La ejecución requiere las bibliotecas del sistema Windows, sin JVM.

| Perfil | Uso |
| --- | --- |
| Debug | Comprobaciones de desarrollo de Goose con -g |
| Release | -O2 |
| Profile | -O2 más símbolos PDB para diagnóstico |
| ReleaseNative | -O2 y AVX2 en equipos que lo admitan |
| ReleasePortable | -O2, runtime integrado y CRT estático para x64 de base |

`./scripts/package.ps1` crea un ZIP ReleasePortable con ejecutable, README y configuración. Se rechaza sobrescribir un ZIP existente. `./scripts/clean.ps1 -WhatIf` enumera los artefactos seleccionados. Los mundos quedan fuera de la limpieza.

Entorno comprobado el 28 de diciembre de 2026: Windows 11 IoT Enterprise LTSC 26200 x64, PowerShell 7.7.1, MSVC 19.44.35230, SDK 10.0.26100.0 y CMake 4.4.4. Git 2.56.1 está instalado y esta sesión de Goose no lo encuentra en PATH. Clang no se encontró en PATH. La compilación actual prescinde de Git, Clang y CMake.


La suite normal y `-Gameplay` funcionan con una compilación actual. `Test-Migration.ps1` es una prueba histórica opcional y requiere los ejecutables locales de V3 a V6 en sus carpetas originales. Los binarios, mundos y herramientas descargadas quedan fuera del repositorio.
