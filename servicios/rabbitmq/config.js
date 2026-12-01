// Configuración compartida por los dos procesos.
// Se puede cambiar con variables de entorno (por ejemplo, para usar RabbitMQ en la nube de CloudAMQP):
//   set AMQP_URL=amqps://usuario:clave@xxxx.rmq.cloudamqp.com/usuario    (Windows, cmd)
//   $env:AMQP_URL="amqps://..."                                          (Windows, PowerShell)
module.exports = {
  AMQP_URL: process.env.AMQP_URL || 'amqp://guest:guest@localhost:5672',
  PUERTO: Number(process.env.PUERTO || 3001),
  // Cola donde la app deja cada solicitud de servicio (pedido creado)
  COLA_SOLICITUDES: 'solicitudes_servicio',
  // Cola donde el notificador deja las notificaciones que genera
  COLA_NOTIFICACIONES: 'notificaciones',
};
