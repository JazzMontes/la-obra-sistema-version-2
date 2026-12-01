# La Obra · RabbitMQ (solicitud de servicio → notificación)

Cuando en el **punto de venta** se crea un pedido (la "solicitud de servicio"), la app manda un mensaje a RabbitMQ.
**Otro proceso** lo recibe y genera una notificación, que regresa a la app y aparece como aviso 🔔.

```
App (punto de venta) ──POST /solicitudes──▶ publicador.js ──▶ [cola solicitudes_servicio] ──▶ notificador.js
App (aviso 🔔)       ◀─GET /notificaciones── publicador.js ◀── [cola notificaciones]       ◀──────┘
```

| Archivo | Qué hace |
|---|---|
| `publicador.js` | **Proceso 1.** Recibe de la app el pedido creado y lo **publica** en la cola `solicitudes_servicio`. También entrega a la app las notificaciones. |
| `notificador.js` | **Proceso 2.** **Consume** la cola `solicitudes_servicio`, arma la notificación ("Nueva solicitud: pedido #131 de Mariana · 3 piezas · $250") y la deja en la cola `notificaciones`. |
| `config.js` | Dirección de RabbitMQ (`AMQP_URL`), puerto (3001) y nombres de las colas. |
| `iniciar.js` | `npm start` enciende los dos procesos juntos. |
| `docker-compose.yml` | RabbitMQ con su panel web, en tu computadora. |

## 1. Encender RabbitMQ (elige una opción)

**Opción A · Docker Desktop (recomendada)**
```bash
cd servicios/rabbitmq
docker compose up -d
```
Panel de RabbitMQ: http://localhost:15672 (usuario `guest`, contraseña `guest`).

**Opción B · Sin Docker: RabbitMQ en la nube (CloudAMQP, plan gratis "Little Lemur")**
1. Crea una cuenta en cloudamqp.com y una instancia gratis.
2. Copia su **AMQP URL** (empieza con `amqps://`).
3. Antes de `npm start`, en PowerShell: `$env:AMQP_URL="amqps://...tu url..."`
   (en cmd: `set AMQP_URL=amqps://...`). El panel está en el botón "RabbitMQ Manager" de CloudAMQP.

## 2. Encender los dos procesos
Necesitas Node.js 18 o más nuevo.
```bash
cd servicios/rabbitmq
npm install
npm start
```
Para que se note que son **dos procesos distintos**, también puedes abrir dos terminales:
`npm run publicador` en una y `npm run notificador` en otra.

## 3. Conectar la app
1. Abre La Obra en la computadora (navegador) con un usuario administrador.
2. Menú → **Escuela → Servicios (monitor)** → tarjeta **Mensajes (RabbitMQ)**.
3. Deja la dirección `http://localhost:3001`, marca **Usar RabbitMQ en este equipo** y toca **Guardar y conectar**.
4. Debe decir **Conectado a RabbitMQ**.

> La app publicada en GitHub Pages sí puede hablar con `http://localhost:3001` desde Chrome o Edge en la misma computadora.
> En el celular (APK) "localhost" es el propio celular, así que la demostración se hace en la computadora.

## 4. Demostración (para el video)
1. **Funciona:** haz una venta en el punto de venta → en la terminal se ve `📨 Mensaje publicado`, luego
   `📥 Recibí la solicitud` y `🔔 Nueva solicitud: pedido #…`; en la app aparece el aviso 🔔 y queda en la lista
   "Notificaciones que generó el otro proceso". También puedes usar **Enviar solicitud de prueba**.
2. **La cola guarda los mensajes:** apaga el notificador (Ctrl + C en su terminal) y haz 2 o 3 ventas.
   En el panel de RabbitMQ (pestaña *Queues*) la cola `solicitudes_servicio` tiene mensajes **esperando** (también se ve en la app).
3. **Se procesan al volver:** enciende otra vez el notificador (`npm run notificador`): toma los mensajes pendientes uno por uno
   y llegan las notificaciones. La venta nunca se detuvo: el punto de venta no depende del notificador.
4. Si apagas también el publicador, la venta se guarda igual; en **Servicios** queda anotado
   "No se pudo publicar el mensaje; la venta sí se guardó".

## Detalles que puedes mencionar
- Las colas son **durables** y los mensajes **persistentes**: si RabbitMQ se reinicia, no se pierden.
- El notificador usa **prefetch(1)** y **ack**: toma un mensaje a la vez y RabbitMQ solo lo borra cuando terminó.
  Si el notificador se cae a la mitad, el mensaje vuelve a la cola.
- Si RabbitMQ no está encendido, los dos procesos se reintentan conectar cada 5 s.
