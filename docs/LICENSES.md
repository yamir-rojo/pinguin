# Licencias y procedencia

Revisión del 28 de diciembre de 2026.

## Pingüin

El código original de Pingüin se publica bajo [Apache 2.0](../LICENSE). Las dependencias, los datos y las marcas de terceros conservan sus propias condiciones.

## Referencias y componentes

| Componente | Licencia o condiciones verificadas | Relación con Pingüin |
| --- | --- | --- |
| Goose v2026.6 | Apache-2.0 en el repositorio. Los componentes de terceros tienen sus propios avisos. | Toolchain y runtime enlazado. Incluir los avisos que correspondan a lo que se distribuye. [Licencia de Goose](https://github.com/aardappel/goose/blob/v2026.6/LICENSE) |
| Pumpkin | Servidor GPLv3. Los crates de API para plugins identificados por sus autores ofrecen MIT o Apache-2.0. Datos y recursos con condiciones separadas. | Referencia de arquitectura y benchmarks. [Licencias de Pumpkin](https://github.com/Pumpkin-MC/Pumpkin#license--attribution) |
| Paper | GPLv3 como base, con contribuciones que pueden tener licencia MIT y avisos por archivo. | Referencia de arquitectura y perfilado. [Licencia de Paper](https://github.com/PaperMC/Paper/blob/main/LICENSE.md) |
| Folia | GPLv3 para sus parches de API y servidor según `PATCHES-LICENSE`, con excepciones y componentes heredados según su origen. | Referencia de propiedad y planificación por regiones. [Licencia de parches](https://github.com/PaperMC/Folia/blob/ver/26.3.x/PATCHES-LICENSE) · [Notas del repositorio](https://github.com/PaperMC/Folia/tree/ver/26.3.x#license) |
| Horizon | El repositorio principal especifica LGPL-3.0-or-later para el código actual. El código anterior al cambio sigue disponible bajo MIT según sus autores. El repositorio separado de distribución del servidor conserva su propio aviso MIT. | Cliente externo y referencia de formatos. La licencia del repositorio de distribución no reemplaza la de los binarios y fuentes de origen. [Licencia de Horizon](https://github.com/horizon-rust/horizon/blob/main/CONTRIBUTING.md#licence) · [Repositorio de distribución](https://github.com/horizon-rust/horizon-server#license) |
| mc-protocol | MIT para el repositorio de la herramienta de inspección. | Referencia de los tipos y campos de protocolo 779. [Licencia](https://github.com/derklaro/mc-protocol/blob/main/license.txt) |
| PowerShell | MIT en el repositorio oficial. | Herramienta externa de pruebas. [Licencia](https://github.com/PowerShell/PowerShell/blob/master/LICENSE.txt) |
| zlib y libdeflate | zlib y MIT, respectivamente. | Candidatos de compresión sin incorporar. [zlib](https://zlib.net/zlib_license.html) · [libdeflate](https://github.com/ebiggers/libdeflate/blob/v1.27/COPYING) |
| Microsoft Build Tools y Windows SDK | Términos del SDK y de las herramientas Microsoft. | Dependencias de compilación. Winsock en el sistema operativo provee la API de ejecución. Revisar los términos del redistribuible si se incluye alguno con el instalador. [Redistribución de archivos de Visual C++](https://learn.microsoft.com/en-us/cpp/windows/redistributing-visual-cpp-files) |
| Minecraft Java y datos vanilla | EULA y Usage Guidelines de Minecraft. | Cliente adquirido por el usuario y procedencia de identificadores de protocolo. [EULA](https://www.minecraft.net/en-us/eula) · [Usage Guidelines](https://www.minecraft.net/en-us/usage-guidelines) |

## Publicación y marca

- Mantener código de implementación y recursos originales. Los proyectos de referencia sirven para estudiar comportamientos y hacer pruebas comparables. Una incorporación de código o datos de terceros necesita una revisión por componente, con versión, origen, licencia y avisos.
- Identificar Pingüin como proyecto independiente. Usar la marca Minecraft para describir la compatibilidad y evitar logos, arte y una presentación que sugiera aprobación oficial. Antes de publicar o monetizar un servicio, revisar los apartados de marca y servidores. [Usage Guidelines](https://www.minecraft.net/en-us/usage-guidelines)
- Conservar el cliente, los archivos JAR, los recursos y los datos de Mojang en la instalación autorizada del jugador. El archivo local `registry-779.txt` se obtiene por protocolo con `scripts/import-registries.ps1` y queda excluido del repositorio. El código y la documentación públicos se distribuyen por separado. [EULA](https://www.minecraft.net/en-us/eula)
