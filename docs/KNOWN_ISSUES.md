# Límites de V3

- Solo loopback. Sin autenticación oficial, cifrado, compresión ni permisos remotos. Una identidad local puede ser suplantada. La revisión de distribución sigue abierta.
- Horizon solo validó el prototipo anterior. La sesión V3 tiene pruebas TCP y requiere validación visual en clientes reales.
- La gravedad del jugador depende en parte de la predicción del cliente. Hay pruebas de colisión y daño, sin simulación completa de vuelo, salto, posturas y fluidos. El agua es estática, la luz del cielo vertical y el clima manual.
- Se implementó un subconjunto de objetos, clics y recetas. Sin hornos, armadura funcional, XP ni criaturas. El barril en el origen es fijo. La cuadrícula de mesa se conserva por jugador si no hay espacio para devolver ingredientes.
- Posición, salud, hambre, hora y clima se reinician entre sesiones o arranques. Los mundos son propios y no importan Anvil. La caché de terreno se limita a 12 columnas. La tabla de cambios y las cuentas se copian en cada transacción. Faltan pruebas largas con esta carga.
