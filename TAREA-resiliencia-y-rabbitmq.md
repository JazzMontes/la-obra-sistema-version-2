# La Obra · Dashboards por servicio, RabbitMQ, Timeout, Retry y Callback

Todo se ve y se prueba en la app: menú **Escuela → Servicios (monitor)** (solo administrador).

## Dashboards por servicio
Pantalla `src/app/pages/services/`. Arriba hay un cuadro por servicio (estado, peticiones, % correctas, tiempo promedio);
al tocarlo se abre **su dashboard**:
- La **política** del servicio: tiempo máximo, reintentos y servicio alternativo.
- Indicadores: peticiones, % que respondieron bien, tiempo promedio, tiempos agotados, reintentos, veces que usó el alternativo.
- **Gráfica** del tiempo de respuesta de las últimas 40 peticiones, con la línea del tiempo máximo y el color de lo que pasó
  (a tiempo, con reintento, alternativo, tiempo agotado / falla). Al pasar el mouse sobre una barra se ve el detalle.
- **Qué pasó**: bitácora de eventos ("Tiempo agotado: no respondió en 8 s", "Reintento 2 de 3 en 1.6 s"…).
- **Probar ahora** y **Simular** (Normal / Lento / Falla temporal / Caído, se apaga sola en 15 min) para la demostración.

Servicios medidos: Catálogo de productos, Pedidos en curso, Corte de caja, Registrar venta, Notas, Reportes y Mensajes (RabbitMQ).
Las mediciones se hacen en `src/app/services/resilience.ts` (toda petición de la app pasa por ahí).

## 1. Timeout (tiempo máximo de espera)
| Servicio | Tiempo máximo |
|---|---|
| Catálogo de productos (`products/index.php`) | 8 s |
| Pedidos en curso (`orders/active.php`) | 8 s |
| Corte de caja (`cash/cut.php`) | 10 s |

- `ResilienceService.attempt()` hace una carrera entre la petición y un reloj (`Promise.race`). Si el reloj gana,
  **cancela la petición** (`AbortController`, también dentro de `supabase-bridge.ts`) y deja de esperar.
- Si responde a tiempo, la pantalla sigue normal.
- Si no, se muestra un **mensaje claro**: "Corte de caja tardó más de 10 s en responder. Revisa tu conexión e inténtalo de nuevo."
- **Sin errores técnicos**: el mensaje es un `ServiceError` amigable y para estos servicios ya no se abre la ventana de
  diagnóstico técnico (`api-diagnostics.ts`).
- Demostración: Servicios → Corte de caja → Simular **Lento** → Probar ahora.

## 2. Retry (reintentos automáticos)
- Servicio: **Pedidos en curso**.
- Detecta la falla: tiempo agotado, sin red o error 5xx del servidor (`isTransient`). Errores de la app (datos inválidos,
  sin permiso) no se reintentan.
- Hasta **3 reintentos**, esperando 0.8 s, 1.6 s y 3.2 s (espera exponencial). Mientras tanto se muestra "Reintentando… (2 de 3)".
- Si un reintento funciona, los pedidos se muestran normalmente (queda en la gráfica como "con reintento").
- Si se agotan, mensaje controlado: "Pedidos en curso no está disponible por ahora (se intentó 4 veces). Inténtalo de nuevo en un momento."
- Solo se reintentan consultas (GET): cobrar o guardar nunca se repite solo, para no registrar algo dos veces.
- Demostración: Servicios → Pedidos en curso → Simular **Falla temporal** (fallan 2 intentos y el 3.º funciona) o **Caído**.

## 3. Callback (servicio alternativo)
- Servicio principal: **Catálogo de productos** en Supabase.
- Servicio alternativo: **`CatalogoRespaldoService`**, que atiende la misma solicitud con la copia del último catálogo
  correcto guardada en el equipo (se actualiza cada vez que el principal responde bien; no depende de internet).
- Si el principal falla (o se agota su tiempo), se llama **automáticamente** al alternativo; el punto de venta sigue
  vendiendo y se avisa: "El catálogo no respondió; se muestra la copia guardada del 30 nov, 12:14 p. m."
- Si **los dos fallan**: "No se pudo cargar el catálogo de productos ni su copia de respaldo. Revisa tu conexión…"
- Demostración: Servicios → Catálogo → Simular **Caído** → Probar ahora (responde el alternativo). Luego
  "borra la copia de respaldo" → Probar ahora (fallan los dos).

## RabbitMQ
Al crear un pedido en el punto de venta, la app publica un mensaje; **otro proceso** lo consume y genera una notificación.
Código y pasos en `servicios/rabbitmq/LEEME.md` (publicador.js = proceso 1, notificador.js = proceso 2).
En la app: `src/app/services/event-bus.ts` (publica y recibe) y el dashboard **Mensajes (RabbitMQ)** en Servicios.

## Archivos
- `src/app/services/resilience.ts` — Timeout, Retry, Callback, simulación y mediciones.
- `src/app/services/api.ts` — toda petición pasa por la política de su servicio.
- `src/app/services/supabase-bridge.ts` — cancela la petición a Supabase cuando se deja de esperar.
- `src/app/services/api-diagnostics.ts` — sin ventana técnica para estos servicios.
- `src/app/services/event-bus.ts` — RabbitMQ desde la app.
- `src/app/pages/services/` — dashboards por servicio.
- `servicios/rabbitmq/` — RabbitMQ (Docker), publicador y notificador.
