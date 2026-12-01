// PROCESO 1 · Publicador (puente entre la app y RabbitMQ)
//
//  · POST /solicitudes      La app avisa que se creó un pedido → se publica un mensaje en la cola "solicitudes_servicio".
//  · GET  /notificaciones   La app pregunta por las notificaciones nuevas (las genera el notificador, PROCESO 2).
//  · GET  /salud            Estado: ¿está conectado a RabbitMQ? ¿cuántos mensajes hay esperando en cada cola?
//
// El publicador NO genera la notificación: solo deja el mensaje en la cola. Si el notificador está apagado,
// los mensajes se quedan guardados en RabbitMQ y se procesan cuando vuelva a encender (eso es lo que se demuestra).
const http = require('http');
const amqp = require('amqplib');
const { AMQP_URL, PUERTO, COLA_SOLICITUDES, COLA_NOTIFICACIONES } = require('./config');

let canal = null;          // canal de RabbitMQ (null mientras no hay conexión)
let publicados = 0;
let siguienteId = 1;
const notificaciones = []; // últimas 100 notificaciones recibidas del notificador

const hora = () => new Date().toLocaleTimeString('es-MX');
const log = (...a) => console.log(`[publicador ${hora()}]`, ...a);

async function conectar() {
  try {
    const conexion = await amqp.connect(AMQP_URL);
    conexion.on('error', () => {});
    conexion.on('close', () => {
      canal = null;
      log('Se perdió la conexión con RabbitMQ. Reintentando en 5 s…');
      setTimeout(conectar, 5000);
    });
    const ch = await conexion.createChannel();
    // durable: las colas sobreviven si RabbitMQ se reinicia
    await ch.assertQueue(COLA_SOLICITUDES, { durable: true });
    await ch.assertQueue(COLA_NOTIFICACIONES, { durable: true });
    // Escucha las notificaciones que genera el notificador
    await ch.consume(COLA_NOTIFICACIONES, msg => {
      if (!msg) return;
      try {
        const n = JSON.parse(msg.content.toString());
        n.id = siguienteId++;
        notificaciones.push(n);
        if (notificaciones.length > 100) notificaciones.shift();
        log('🔔 Notificación lista para la app:', n.texto);
      } catch {
        log('Se ignoró una notificación con formato inválido');
      }
      ch.ack(msg);
    });
    canal = ch;
    log(`Conectado a RabbitMQ (${AMQP_URL.replace(/\/\/[^@]*@/, '//***@')})`);
  } catch (e) {
    canal = null;
    log(`No se pudo conectar a RabbitMQ (${e.code || e.message}). ¿Está encendido? Reintentando en 5 s…`);
    setTimeout(conectar, 5000);
  }
}

async function estadoColas() {
  if (!canal) return null;
  try {
    const [a, b] = await Promise.all([canal.checkQueue(COLA_SOLICITUDES), canal.checkQueue(COLA_NOTIFICACIONES)]);
    return { [COLA_SOLICITUDES]: a.messageCount, [COLA_NOTIFICACIONES]: b.messageCount };
  } catch {
    return null;
  }
}

// ---------- HTTP (la app web corre en otro dominio: se permite CORS) ----------
function responder(res, status, datos) {
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
    'Access-Control-Allow-Headers': 'Content-Type',
    // Chrome pide este permiso cuando una página de internet (GitHub Pages) llama a localhost
    'Access-Control-Allow-Private-Network': 'true',
  });
  res.end(datos === undefined ? '' : JSON.stringify(datos));
}

function leerCuerpo(req) {
  return new Promise((resolve, reject) => {
    let texto = '';
    req.on('data', c => {
      texto += c;
      if (texto.length > 100000) reject(new Error('Mensaje demasiado grande'));
    });
    req.on('end', () => {
      try {
        resolve(texto ? JSON.parse(texto) : {});
      } catch {
        reject(new Error('El mensaje no es JSON'));
      }
    });
    req.on('error', reject);
  });
}

const servidor = http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://localhost');
  if (req.method === 'OPTIONS') return responder(res, 204);

  if (req.method === 'GET' && url.pathname === '/salud') {
    return responder(res, 200, { ok: true, rabbitmq: { conectado: !!canal, colas: await estadoColas() }, publicados });
  }

  if (req.method === 'POST' && url.pathname === '/solicitudes') {
    if (!canal) return responder(res, 503, { ok: false, mensaje: 'Sin conexión con RabbitMQ' });
    let mensaje;
    try {
      mensaje = await leerCuerpo(req);
    } catch (e) {
      return responder(res, 400, { ok: false, mensaje: e.message });
    }
    mensaje.recibido = new Date().toISOString();
    // persistent: el mensaje se guarda en disco hasta que alguien lo procese
    canal.sendToQueue(COLA_SOLICITUDES, Buffer.from(JSON.stringify(mensaje)), { persistent: true, contentType: 'application/json' });
    publicados++;
    log(`📨 Mensaje publicado en "${COLA_SOLICITUDES}": pedido #${mensaje?.pedido?.id ?? '?'}`);
    return responder(res, 202, { ok: true, cola: COLA_SOLICITUDES, publicados });
  }

  if (req.method === 'GET' && url.pathname === '/notificaciones') {
    const desde = Number(url.searchParams.get('desde')) || 0;
    return responder(res, 200, {
      ok: true,
      rabbitmq: { conectado: !!canal, colas: await estadoColas() },
      notificaciones: notificaciones.filter(n => n.id > desde),
    });
  }

  responder(res, 404, { ok: false, mensaje: 'Ruta no encontrada' });
});

servidor.listen(PUERTO, () => {
  log(`Escuchando en http://localhost:${PUERTO}  (la app se conecta aquí)`);
  conectar();
});
