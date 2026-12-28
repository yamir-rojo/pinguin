# Decisiones

- **Solo loopback.** La identidad del cliente aún carece de verificación en línea. El adaptador liga explícitamente la interfaz local.
- **Un único propietario del mundo.** Un bucle con sockets sin bloqueo conserva el orden de cambios. Cada sesión tiene entrada, salida, plazos e identidad propios.
- **Escritura atómica.** Cada edición escribe un archivo nuevo y sustituye el anterior tras el éxito. La lista completa se recorre y copia en cada cambio. Medir latencia antes de elegir un índice por región.
- **Medición externa.** La sonda usa el proceso real y valida Status y Pong. La memoria privada residente y la memoria comprometida son métricas diferentes.
- **Integración local con Graphify.** El adaptador identifica sintaxis de Goose sin modificar la instalación global. Node.js es opcional para desarrollo. La compilación del servidor es independiente.
- **Concurrencia medida.** Goose v2026.6, especificación §11.2, copia argumentos y globales por trabajador. qlimit acota las colas tipadas. El guardado separado evita bloquear la red durante la escritura. El primer identificador de trabajador es cero. Se usa −1 para indicar ausencia. Aplazar regiones y generación paralela hasta medir un cuello de botella y definir transferencias.
- **Presupuesto de pruebas.** 128 jugadores y 8 ranuras de margen para negociación y estado. Este límite operativo no define la capacidad física.
