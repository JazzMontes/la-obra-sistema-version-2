// PROCESO 2 · Notificador (consumidor)
//
// Escucha la cola "solicitudes_servicio". Por cada solicitud (pedido creado) genera una notificación
// y la deja en la cola "notificaciones"; el publicador se la entrega a la app.
// Es un proceso aparte: se puede apagar y prender sin afectar a la app ni al publicador.
const os = require('os');
const amqp = require('amqplib');
const { AMQP_URL, COLA_SOLICITUDES, COLA_NOTIFICACIONES } = require('./config');

const hora = () => new Date().toLocaleTimeString('es-MX');
const log = (...a) => console.log(`[notificador ${hora()}]`, ...a);
const nombre = `notificador@${os.hostname()}#${process.pid}`;
const pesos = n => '$' + Number(n || 0).toFixed(2);

// Arma el texto de la notificación a partir del mensaje
function crearNotificacion(m) {
  const p = m.pedido || {};
  const piezas = (p.productos || []).reduce((t, x) => t + (Number(x.cantidad) || 0), 0);
  const lista = (p.productos || []).slice(0, 3).map(x => `${x.cantidad} ${x.nombre}`).join(', ');
  const texto = `Nueva solicitud: pedido #${p.id ?? '?'}${p.cliente ? ' de ' + p.cliente : ''} · ${piezas} pieza(s) · ${pesos(p.total)}`
    + (lista ? ` (${lista}${(p.productos || []).length > 3 ? '…' : ''})` : '')
    + (p.pago === 'pending' ? ' · por cobrar' : '');
  return { texto, pedido_id: p.id ?? null, usuario: m.usuario ?? null, creada: new Date().toISOString(), procesada_por: nombre };
}

async function iniciar() {
  try {
    const conexion = await amqp.connect(AMQP_URL);
    conexion.on('error', () => {});
    conexion.on('close', () => {
      log('Se perdió la conexión con RabbitMQ. Reintentando en 5 s…');
      setTimeout(iniciar, 5000);
    });
    const canal = await conexion.createChannel();
    await canal.assertQueue(COLA_SOLICITUDES, { durable: true });
    await canal.assertQueue(COLA_NOTIFICACIONES, { durable: true });
    // Un mensaje a la vez: no toma el siguiente hasta terminar (ack) el actual
    await canal.prefetch(1);
    log(`Esperando solicitudes en la cola "${COLA_SOLICITUDES}"…`);

    await canal.consume(COLA_SOLICITUDES, async msg => {
      if (!msg) return;
      try {
        const m = JSON.parse(msg.content.toString());
        log(`📥 Recibí la solicitud del pedido #${m?.pedido?.id ?? '?'}`);
        await new Promise(r => setTimeout(r, 700));   // "trabajo" del proceso (armar la notificación, etc.)
        const n = crearNotificacion(m);
        canal.sendToQueue(COLA_NOTIFICACIONES, Buffer.from(JSON.stringify(n)), { persistent: true, contentType: 'application/json' });
        log('🔔 ' + n.texto);
        canal.ack(msg);   // listo: RabbitMQ ya puede borrar el mensaje
      } catch (e) {
        log('Mensaje inválido, se descarta:', e.message);
        canal.nack(msg, false, false);
      }
    });
  } catch (e) {
    log(`No se pudo conectar a RabbitMQ (${e.code || e.message}). Reintentando en 5 s…`);
    setTimeout(iniciar, 5000);
  }
}

iniciar();
