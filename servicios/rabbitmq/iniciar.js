// "npm start": enciende los dos procesos (publicador y notificador) en la misma ventana.
// Para la demostración también se pueden abrir en dos ventanas: "npm run publicador" y "npm run notificador".
const { spawn } = require('child_process');
const path = require('path');

for (const archivo of ['publicador.js', 'notificador.js']) {
  const p = spawn(process.execPath, [path.join(__dirname, archivo)], { stdio: 'inherit' });
  p.on('exit', code => console.log(`${archivo} terminó (código ${code})`));
}
