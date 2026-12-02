-- =====================================================================
-- La Obra v2 · 23 · Versiones de servicios (tarea de la escuela)
--
-- Dos servicios que La Obra comparte con otras apps ("consumidores"), cada uno con
-- DOS versiones que conviven:
--
--   servicio/catalogo.php?version=2   Catálogo de productos
--   servicio/pedidos.php?version=2    Pedidos en curso
--
--   · versión 2 = actual. Cambió la estructura del JSON (ver DOCS/API-VERSIONES.md).
--   · versión 1 = anterior. Sigue funcionando igual que antes (compatibilidad), pero la
--     respuesta trae un aviso: "estás usando una versión anterior".
--   · Sin "version" = se responde la 1, para no romper a las apps viejas que nunca la mandaban.
--   · Cualquier otra versión (3, 0, "abc") = NO compatible: respuesta controlada (400) con las
--     versiones que sí existen. Nunca un error técnico.
--   · Cada llamada queda en la bitácora la_obra_v2.api_version_log (quién, qué versión pidió,
--     cuál se le respondió y qué pasó). Se consulta en servicio/versiones.php.
--
-- No cambia ninguna tabla ni ruta existente: products/index.php y orders/active.php siguen igual.
-- Se puede correr varias veces sin perder datos.
-- =====================================================================
set check_function_bodies = off;

-- ---------- Bitácora de llamadas ----------
create table if not exists la_obra_v2.api_version_log (
  id          bigserial primary key,
  at          timestamp not null default localtimestamp,
  service     text not null,            -- catalogo | pedidos
  consumer    text not null,            -- nombre que mandó la app consumidora
  requested   text,                     -- versión que pidió (null = no mandó)
  served      text,                     -- versión que se le respondió (null = ninguna)
  result      text not null check (result in ('actual','anterior','sin_version','incompatible')),
  message     text,
  user_id     int
);
create index if not exists api_version_log_at on la_obra_v2.api_version_log(at desc);

-- ---------- Qué versiones existen y qué cambió (también está en DOCS/API-VERSIONES.md) ----------
create or replace function la_obra_v2.api_versions()
returns jsonb language sql immutable as $$
  select jsonb_build_object(
    'catalogo', jsonb_build_object(
      'nombre', 'Catálogo de productos',
      'ruta', 'servicio/catalogo.php',
      'actual', '2',
      'versiones', jsonb_build_array(
        jsonb_build_object('version', '2', 'estado', 'actual', 'desde', '2026-12-01', 'cambios', jsonb_build_array(
          'La lista se llama "productos" (antes "products").',
          '"name" ahora es "nombre" y se agregó "descripcion".',
          '"price" (número) ahora es "precio": { monto, moneda, texto }.',
          '"category" (texto) ahora es "categoria": { id, nombre }.',
          '"available" ahora es "disponible".',
          'Nuevo: "tipo" (preparado o reventa) y "salsas": { usa_salsa, max_por_pieza }.',
          'Nuevo: "total" con cuántos productos vienen.')),
        jsonb_build_object('version', '1', 'estado', 'anterior', 'desde', '2026-08-01', 'retiro', '2027-03-01', 'cambios', jsonb_build_array(
          'Formato original: products[] con id, name, price, category y available.',
          'Sigue funcionando, pero cada respuesta trae un aviso de versión anterior.')))),
    'pedidos', jsonb_build_object(
      'nombre', 'Pedidos en curso',
      'ruta', 'servicio/pedidos.php',
      'actual', '2',
      'versiones', jsonb_build_array(
        jsonb_build_object('version', '2', 'estado', 'actual', 'desde', '2026-12-01', 'cambios', jsonb_build_array(
          'La lista se llama "pedidos" (antes "orders").',
          '"customer_name" ahora es "cliente".',
          '"total" (número) ahora es { monto, moneda }.',
          '"status" (un texto) se separó en "estado": { pago, entrega }.',
          '"items" (un texto "2x Hotdog, 1x Papas") ahora es "productos": [ { nombre, cantidad, precio_unitario, salsas, notas } ].',
          'Nuevo: "modo" (comer aquí o para llevar), "creado" y "minutos_esperando".')),
        jsonb_build_object('version', '1', 'estado', 'anterior', 'desde', '2026-08-01', 'retiro', '2027-03-01', 'cambios', jsonb_build_array(
          'Formato original: orders[] con id, customer_name, total, status e items (texto).',
          'Sigue funcionando, pero cada respuesta trae un aviso de versión anterior.')))));
$$;

-- ---------- Bitácora ----------
create or replace function la_obra_v2.api_version_write(p_service text, p_consumer text, p_requested text,
  p_served text, p_result text, p_message text, p_user int)
returns void language sql as $$
  insert into la_obra_v2.api_version_log(service, consumer, requested, served, result, message, user_id)
  values (p_service, p_consumer, p_requested, p_served, p_result, p_message, p_user);
$$;

-- ---------- Decide qué versión responder ----------
-- Devuelve { version, resultado, aviso, consumidor, pedida } o, si no es compatible,
-- { incompatible: true, respuesta: <respuesta 400 lista para regresar> }.
create or replace function la_obra_v2.api_negotiate(p_service text, q jsonb, p_user int)
returns jsonb language plpgsql as $$
declare
  info     jsonb := la_obra_v2.api_versions() -> p_service;
  v_raw    text := nullif(la_obra_v2.jstr(la_obra_v2.qparam(q, 'version')), '');
  v_cons   text := left(coalesce(nullif(la_obra_v2.jstr(la_obra_v2.qparam(q, 'consumidor')), ''), 'sin nombre'), 60);
  v_ver    text;
  v_actual text := info ->> 'actual';
  v_retiro text := (select x ->> 'retiro' from jsonb_array_elements(info -> 'versiones') x where x ->> 'version' = '1');
  v_msg    text;
begin
  -- "2", "v2", "2.0" y "V2" significan lo mismo
  v_ver := regexp_replace(regexp_replace(lower(btrim(coalesce(v_raw, ''))), '^v', ''), '\.0+$', '');

  if v_raw is null then
    v_msg := 'Tu app no indicó qué versión de "' || (info ->> 'nombre') || '" usa, así que se le respondió con la versión 1 (anterior). '
          || 'Actualiza tu app a la versión ' || v_actual || ' antes del ' || v_retiro || '.';
    perform la_obra_v2.api_version_write(p_service, v_cons, null, '1', 'sin_version', v_msg, p_user);
    return jsonb_build_object('version', '1', 'resultado', 'sin_version', 'aviso', v_msg, 'consumidor', v_cons, 'pedida', null);
  end if;

  if v_ver = v_actual then
    perform la_obra_v2.api_version_write(p_service, v_cons, v_raw, v_ver, 'actual', null, p_user);
    return jsonb_build_object('version', v_ver, 'resultado', 'actual', 'aviso', null, 'consumidor', v_cons, 'pedida', v_raw);
  end if;

  if v_ver = '1' then
    v_msg := 'Estás usando la versión 1 de "' || (info ->> 'nombre') || '", que es una versión anterior. '
          || 'Sigue funcionando, pero actualiza tu app a la versión ' || v_actual || ' antes del ' || v_retiro || '.';
    perform la_obra_v2.api_version_write(p_service, v_cons, v_raw, '1', 'anterior', v_msg, p_user);
    return jsonb_build_object('version', '1', 'resultado', 'anterior', 'aviso', v_msg, 'consumidor', v_cons, 'pedida', v_raw);
  end if;

  v_msg := 'Tu app pidió la versión "' || v_raw || '" de "' || (info ->> 'nombre') || '", que no existe. '
        || 'Las versiones disponibles son la ' || v_actual || ' (actual) y la 1 (anterior).';
  perform la_obra_v2.api_version_write(p_service, v_cons, v_raw, null, 'incompatible', v_msg, p_user);
  -- Se REGRESA (no se lanza error) para que la bitácora sí se guarde
  return jsonb_build_object('incompatible', true, 'respuesta', jsonb_build_object('status', 400, 'body', jsonb_build_object(
    'success', false,
    'codigo', 'VERSION_NO_COMPATIBLE',
    'message', v_msg,
    'version_pedida', v_raw,
    'versiones_disponibles', jsonb_build_array(v_actual, '1'),
    'version_actual', v_actual,
    'documentacion', 'DOCS/API-VERSIONES.md')));
end $$;

-- Datos de versión que acompañan a toda respuesta correcta
create or replace function la_obra_v2.api_meta(p_service text, n jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object(
    'servicio', p_service,
    'consumidor', n ->> 'consumidor',
    'version_pedida', n -> 'pedida',
    'version_respondida', n ->> 'version',
    'version_actual', la_obra_v2.api_versions() -> p_service ->> 'actual',
    'estado', case when n ->> 'resultado' = 'actual' then 'actual' else 'anterior' end,
    'aviso', n -> 'aviso',
    'documentacion', 'DOCS/API-VERSIONES.md');
$$;

-- ---------- Servicio 1: Catálogo de productos ----------
create or replace function la_obra_v2.ep_servicio__catalogo(m text, q jsonb, b jsonb, t text)
returns jsonb language plpgsql as $$
declare u la_obra_v2.users; n jsonb; v_list jsonb;
begin
  perform la_obra_v2.method(m, 'GET');
  u := la_obra_v2.auth_long(t);
  n := la_obra_v2.api_negotiate('catalogo', q, u.id);
  if (n ->> 'incompatible')::boolean is true then return n -> 'respuesta'; end if;

  if n ->> 'version' = '1' then
    -- Versión 1 (anterior): exactamente el formato de siempre, más el aviso
    select coalesce(jsonb_agg(jsonb_build_object(
             'id', p.id, 'name', p.name, 'price', p.price::float8, 'category', c.name, 'available', p.is_available)
           order by c.name, p.name), '[]')
      into v_list
      from la_obra_v2.products p join la_obra_v2.categories c on c.id = p.category_id
     where p.status = 'active';
    return la_obra_v2.ok(200, 'Productos', jsonb_build_object(
      'products', v_list, 'deprecated', true, 'aviso', n -> 'aviso', 'api', la_obra_v2.api_meta('catalogo', n)));
  end if;

  -- Versión 2 (actual): nueva estructura
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', p.id,
           'nombre', p.name,
           'descripcion', p.description,
           'categoria', jsonb_build_object('id', c.id, 'nombre', c.name),
           'precio', jsonb_build_object('monto', p.price::float8, 'moneda', 'MXN', 'texto', '$' || to_char(p.price, 'FM999,990.00')),
           'disponible', p.is_available,
           'tipo', case p.type when 'resale' then 'reventa' else 'preparado' end,
           'salsas', jsonb_build_object('usa_salsa', coalesce(p.uses_sauce, false), 'max_por_pieza', 3))
         order by c.name, p.name), '[]')
    into v_list
    from la_obra_v2.products p join la_obra_v2.categories c on c.id = p.category_id
   where p.status = 'active';
  return la_obra_v2.ok(200, 'Catálogo de productos', jsonb_build_object(
    'productos', v_list, 'total', jsonb_array_length(v_list), 'api', la_obra_v2.api_meta('catalogo', n)));
end $$;

-- ---------- Servicio 2: Pedidos en curso ----------
create or replace function la_obra_v2.ep_servicio__pedidos(m text, q jsonb, b jsonb, t text)
returns jsonb language plpgsql as $$
declare u la_obra_v2.users; n jsonb; v_list jsonb;
begin
  perform la_obra_v2.method(m, 'GET');
  u := la_obra_v2.auth_long(t);
  n := la_obra_v2.api_negotiate('pedidos', q, u.id);
  if (n ->> 'incompatible')::boolean is true then return n -> 'respuesta'; end if;

  if n ->> 'version' = '1' then
    select coalesce(jsonb_agg(jsonb_build_object(
             'id', o.id,
             'customer_name', coalesce(o.customer_name, ''),
             'total', o.total::float8,
             'status', case when o.payment_status = 'pending' then 'pendiente de pago' else 'pendiente de entrega' end,
             'items', (select coalesce(string_agg(oi.quantity::text || 'x ' || p.name, ', ' order by oi.id), '')
                         from la_obra_v2.order_items oi join la_obra_v2.products p on p.id = oi.product_id where oi.order_id = o.id))
           order by o.created_at, o.id), '[]')
      into v_list
      from la_obra_v2.orders o
     where o.order_status = 'confirmed' and (o.payment_status = 'pending' or o.delivery_status = 'pending');
    return la_obra_v2.ok(200, 'Pedidos en curso', jsonb_build_object(
      'orders', v_list, 'deprecated', true, 'aviso', n -> 'aviso', 'api', la_obra_v2.api_meta('pedidos', n)));
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
           'id', o.id,
           'cliente', coalesce(o.customer_name, ''),
           'total', jsonb_build_object('monto', o.total::float8, 'moneda', 'MXN'),
           'estado', jsonb_build_object(
             'pago', case when o.payment_status = 'pending' then 'pendiente' else 'pagado' end,
             'entrega', case when o.delivery_status = 'pending' then 'pendiente' else 'entregado' end),
           'modo', case o.delivery_mode when 'takeaway' then 'para llevar' else 'comer aquí' end,
           'productos', (select coalesce(jsonb_agg(jsonb_build_object(
                             'nombre', p.name, 'cantidad', oi.quantity, 'precio_unitario', oi.unit_price::float8,
                             'salsas', la_obra_v2.sauces_norm(oi.sauces), 'notas', coalesce(oi.notes, '[]'::jsonb)) order by oi.id), '[]')
                           from la_obra_v2.order_items oi join la_obra_v2.products p on p.id = oi.product_id where oi.order_id = o.id),
           'creado', o.created_at,
           'minutos_esperando', greatest(0, floor(extract(epoch from (localtimestamp - o.created_at)) / 60))::int)
         order by o.created_at, o.id), '[]')
    into v_list
    from la_obra_v2.orders o
   where o.order_status = 'confirmed' and (o.payment_status = 'pending' or o.delivery_status = 'pending');
  return la_obra_v2.ok(200, 'Pedidos en curso', jsonb_build_object(
    'pedidos', v_list, 'total_pedidos', jsonb_array_length(v_list), 'api', la_obra_v2.api_meta('pedidos', n)));
end $$;

-- ---------- Versiones, cambios y bitácora (para la pantalla "Versiones de servicios") ----------
create or replace function la_obra_v2.ep_servicio__versiones(m text, q jsonb, b jsonb, t text)
returns jsonb language plpgsql as $$
begin
  perform la_obra_v2.method(m, 'GET');
  perform la_obra_v2.auth_long(t, true);
  return la_obra_v2.ok(200, 'Versiones de servicios', jsonb_build_object(
    'servicios', la_obra_v2.api_versions(),
    'resumen', (select coalesce(jsonb_object_agg(result, n), '{}') from (
                  select result, count(*) n from la_obra_v2.api_version_log group by result) s),
    'bitacora', (select coalesce(jsonb_agg(jsonb_build_object(
                   'id', l.id, 'fecha', l.at, 'servicio', l.service, 'consumidor', l.consumer, 'pedida', l.requested,
                   'respondida', l.served, 'resultado', l.result, 'mensaje', l.message, 'usuario', us.name) order by l.id desc), '[]')
                 from (select * from la_obra_v2.api_version_log order by id desc limit 80) l
                 left join la_obra_v2.users us on us.id = l.user_id)));
end $$;

-- Vaciar la bitácora (para empezar limpia la demostración). Solo administrador.
create or replace function la_obra_v2.ep_servicio__limpiar_bitacora(m text, q jsonb, b jsonb, t text)
returns jsonb language plpgsql as $$
begin
  perform la_obra_v2.method(m, 'POST');
  perform la_obra_v2.auth_long(t, true);
  delete from la_obra_v2.api_version_log;
  return la_obra_v2.ok(200, 'Bitácora vacía');
end $$;

-- ---------- Permisos (igual que el resto: solo la función pública entra al esquema) ----------
revoke all on table la_obra_v2.api_version_log from public;
revoke all on function la_obra_v2.ep_servicio__catalogo(text, jsonb, jsonb, text) from public;
revoke all on function la_obra_v2.ep_servicio__pedidos(text, jsonb, jsonb, text) from public;
revoke all on function la_obra_v2.ep_servicio__versiones(text, jsonb, jsonb, text) from public;
revoke all on function la_obra_v2.ep_servicio__limpiar_bitacora(text, jsonb, jsonb, text) from public;
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on table la_obra_v2.api_version_log from anon, authenticated';
    execute 'revoke all on all functions in schema la_obra_v2 from anon, authenticated';
    execute 'revoke all on all sequences in schema la_obra_v2 from anon, authenticated';
  end if;
end $$;
notify pgrst, 'reload schema';

select 'Versiones de servicios listas: servicio/catalogo.php y servicio/pedidos.php (versiones 1 y 2)' as resultado;
