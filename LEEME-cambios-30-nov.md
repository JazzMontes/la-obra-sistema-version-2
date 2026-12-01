# Cambios del 30 de noviembre

## Qué correr en Supabase (en este orden, una sola vez cada uno)
SQL Editor → New query → pega el archivo → Run.

1. `supabase/21_salsas_extras_reventa.sql` (si todavía no lo corriste)
2. `supabase/22_orden_pos_salsas_cobro.sql`

- Ninguno borra nada: solo agregan tablas/columnas y actualizan funciones. Tus pedidos, ventas, recetas y cobros se quedan igual.
- Las salsas guardadas con el 21 (una por pieza) se pasan solas al formato nuevo, con el mismo significado.
- `instalar_todo.sql` (y su .zip) ya incluye el 21 y el 22, por si algún día instalas desde cero.

## Tarea: dashboards por servicio, RabbitMQ, Timeout, Retry y Callback (sin cambios en Supabase)
Todo está explicado en `TAREA-resiliencia-y-rabbitmq.md`. En la app: menú **Escuela → Servicios (monitor)**.
RabbitMQ: `servicios/rabbitmq/LEEME.md` (Docker o CloudAMQP + `npm install` y `npm start`).

## Tercera ronda (sin cambios en Supabase)
1. **Tarjetas del punto de venta**: foto de 88 px (100 px en celular) para que el número de piezas y los botones − / + no se encimen.
2. **Notas → Pegar lista**: pegas la lista tal cual (* Erick, * Jazz…) y se acomoda sola: una lista por persona, cada renglón con su
   insumo, cantidad, unidad y aproximado; "$60 pesos" se toma como precio de cada uno; "80 queso blanco" como $80 de queso;
   los comentarios ("ahí cerca de la frutería") quedan en los detalles de la nota. Antes de crearlas se revisan y se pueden cambiar.

## Segunda ronda (22)
1. **Acomodar el punto de venta**: mantén presionado un producto o una categoría (medio segundo) y arrástralo a donde quieras.
   El orden se guarda para todos los equipos (si no hay conexión, queda en el equipo y se sube después). En "Recientes" no se acomoda.
2. **Hasta 3 salsas por pieza** (BBQ, Búfalo, Mango habanero o Sin salsa). Con varias piezas, cada una tiene su renglón;
   "Igual en todas" copia la de la primera. En la receta, lo de cada salsa se reparte entre las que lleve (mitad y mitad, tercios).
3. **Pedidos en curso**: letra más grande y, al tocar una tarjeta, se abre en grande con salsas, preferencias y cargos extra
   (desde ahí: Editar, Cobrar o Entregar).
4. **Cobro al editar un pedido**: primero pregunta "¿Ya te había pagado?".
   - Si ya pagó y la cuenta **subió**: solo pide cobrar la diferencia y preguntas **cómo te la paga** (puede ser otro método;
     en el corte quedan separados, ej. $125 transferencia + $500 efectivo).
   - Si la cuenta **bajó**: te dice cuánto regresar (y por qué método).
   - Ya nunca pide regresar todo lo cobrado para volver a cobrarlo.
   - "No, aún no me paga": quita el cobro y el pedido queda por cobrar.

## Primera ronda (21)
Cargos extra en la cuenta · preferencias que se quitan/ponen al tocarlas · preferencias solo escritas · recetas según la salsa ·
diferencia de reventa (producto y corte de caja) · fotos de producto a la mitad de alto · descripciones al editar un pedido.

Archivos nuevos: `src/app/shared/line-prefs.component.ts`, `src/app/shared/extras-editor.component.ts`,
`src/app/shared/sortable.directive.ts`, `src/app/pages/notes/paste-list.ts`, `supabase/21_salsas_extras_reventa.sql`, `supabase/22_orden_pos_salsas_cobro.sql`.
No se tocaron los archivos de conexión con GitHub Pages ni con Supabase.
