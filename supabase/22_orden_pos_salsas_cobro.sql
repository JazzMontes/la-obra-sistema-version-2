-- =====================================================================
-- La Obra v2 · 22 · Orden del punto de venta, hasta 3 salsas por pieza y cobro al editar
-- Se puede volver a correr: no borra datos (solo agrega tablas/columnas y actualiza funciones).
--
--  1. Orden del punto de venta: los productos y las categorías se acomodan arrastrando
--     (manteniendo presionado). El orden se guarda en pos_layout y es el mismo en todos los equipos.
--  2. Salsa por pieza: cada pieza puede llevar hasta 3 salsas (BBQ, Búfalo, Mango habanero o Sin salsa).
--     order_items.sauces = [{"sauces": ["bbq","bufalo"], "quantity": 1}, {"sauces": ["sin"], "quantity": 2}]
--     (lo guardado antes como {"sauce": "bbq", "quantity": 2} se sigue entendiendo).
--     Con varias salsas, lo propio de cada salsa en la receta se reparte entre ellas (mitad y mitad, tercios).
--  3. Cobro al editar un pedido ya pagado: solo se cuadra la DIFERENCIA.
--     · Subió el total → se cobra solo lo que falta, con el método que se elija (puede ser otro).
--     · Bajó el total  → se regresa solo la diferencia.
--     Lo cobrado o regresado con otro método queda en payment_parts; payment_lines junta todo por método
--     (corte de caja, saldos de cuentas y reportes).
-- =====================================================================

-- ---------- 1. Orden del punto de venta ----------
create table if not exists la_obra_v2.pos_layout (
  id               int primary key default 1 check (id = 1),
  product_order    int[] not null default '{}',
  category_order   int[] not null default '{}',
  updated_at       timestamp not null default localtimestamp,
  updated_by       int null
);

create or replace function la_obra_v2.ep_pos__layout(m text, q jsonb, b jsonb, t text)
returns jsonb language plpgsql as $$
declare r la_obra_v2.pos_layout;
begin
  perform la_obra_v2.method(m, 'GET');
  perform la_obra_v2.auth(t);
  select * into r from la_obra_v2.pos_layout where id = 1;
  return la_obra_v2.ok(200, 'Orden del punto de venta', jsonb_build_object('layout', jsonb_build_object(
    'products', to_jsonb(coalesce(r.product_order, '{}'::int[])),
    'categories', to_jsonb(coalesce(r.category_order, '{}'::int[])),
    'updated_at', la_obra_v2.fmt_ts(r.updated_at))));
end $$;

-- Guarda el orden. Si solo viene "products" o solo "categories", lo otro se conserva.
create or replace function la_obra_v2.ep_pos__save_layout(m text, q jsonb, b jsonb, t text)
returns jsonb language plpgsql as $$
declare u la_obra_v2.users; v_p int[]; v_c int[]; x jsonb;
begin
  perform la_obra_v2.method(m, 'PUT');
  u := la_obra_v2.auth(t);
  b := la_obra_v2.body(b);
  insert into la_obra_v2.pos_layout(id) values (1) on conflict (id) do nothing;
  select product_order, category_order into v_p, v_c from la_obra_v2.pos_layout where id = 1;
  if b ? 'products' then
    if jsonb_typeof(b -> 'products') <> 'array' or jsonb_array_length(b -> 'products') > 2000 then perform la_obra_v2.fail(422, 'Orden de productos inválido'); end if;
    v_p := '{}';
    for x in select e from jsonb_array_elements(b -> 'products') a(e) loop
      if not la_obra_v2.is_int(x) then perform la_obra_v2.fail(422, 'Orden de productos inválido'); end if;
      if not (la_obra_v2.num(x)::int = any(v_p)) then v_p := v_p || la_obra_v2.num(x)::int; end if;
    end loop;
  end if;
  if b ? 'categories' then
    if jsonb_typeof(b -> 'categories') <> 'array' or jsonb_array_length(b -> 'categories') > 500 then perform la_obra_v2.fail(422, 'Orden de categorías inválido'); end if;
    v_c := '{}';
    for x in select e from jsonb_array_elements(b -> 'categories') a(e) loop
      if not la_obra_v2.is_int(x) then perform la_obra_v2.fail(422, 'Orden de categorías inválido'); end if;
      if not (la_obra_v2.num(x)::int = any(v_c)) then v_c := v_c || la_obra_v2.num(x)::int; end if;
    end loop;
  end if;
  update la_obra_v2.pos_layout set product_order = v_p, category_order = v_c, updated_at = localtimestamp, updated_by = u.id where id = 1;
  return la_obra_v2.ok(200, 'Orden guardado');
end $$;

-- ---------- 2. Hasta 3 salsas por pieza ----------
-- Lista limpia: [{"sauces": [..máx 3, sin repetir, en orden BBQ, Búfalo, Mango, Sin..], "quantity": n}], juntando combinaciones iguales.
-- Acepta lo anterior ({"sauce": "bbq", "quantity": 2}).
create or replace function la_obra_v2.sauces_norm(p jsonb)
returns jsonb language plpgsql immutable as $$
declare x jsonb; v_keys text[]; v_q int; v_combo text; v_map jsonb := '{}'; v_order text[] := '{}'; r jsonb := '[]'; k text;
begin
  if jsonb_typeof(p) is distinct from 'array' then return '[]'::jsonb; end if;
  for x in select e from jsonb_array_elements(p) a(e) loop
    continue when jsonb_typeof(x) <> 'object';
    if jsonb_typeof(x -> 'sauces') = 'array' then
      select coalesce(array_agg(distinct lower(btrim(s))), '{}') into v_keys
        from jsonb_array_elements_text(x -> 'sauces') a(s) where lower(btrim(s)) = any(la_obra_v2.sauce_keys());
    elsif x ? 'sauce' then
      v_keys := case when lower(btrim(coalesce(x ->> 'sauce', ''))) = any(la_obra_v2.sauce_keys()) then array[lower(btrim(x ->> 'sauce'))] else '{}' end;
    else
      v_keys := '{}';
    end if;
    -- En el orden de siempre y máximo 3
    select coalesce(array_agg(k2 order by array_position(la_obra_v2.sauce_keys(), k2)), '{}') into v_keys
      from (select k2 from unnest(v_keys) k2 order by array_position(la_obra_v2.sauce_keys(), k2) limit 3) s;
    v_q := case when coalesce(x ->> 'quantity', '') ~ '^\s*\d{1,4}(\.0+)?\s*$' then floor((x ->> 'quantity')::numeric)::int else 1 end;
    continue when cardinality(v_keys) = 0 or v_q <= 0;
    v_combo := array_to_string(v_keys, '+');
    if not (v_map ? v_combo) then v_order := v_order || v_combo; v_map := v_map || jsonb_build_object(v_combo, 0); end if;
    v_map := jsonb_set(v_map, array[v_combo], to_jsonb((v_map ->> v_combo)::int + v_q));
  end loop;
  foreach k in array v_order loop
    r := r || jsonb_build_array(jsonb_build_object('sauces', to_jsonb(string_to_array(k, '+')), 'quantity', (v_map ->> k)::int));
  end loop;
  return r;
end $$;

-- "1 BBQ + Búfalo · 2 Sin salsa"
create or replace function la_obra_v2.sauces_text(p jsonb)
returns text language sql immutable as $$
  select coalesce(string_agg((x ->> 'quantity') || ' ' ||
           (select string_agg(la_obra_v2.sauce_name(s), ' + ' order by o) from jsonb_array_elements_text(x -> 'sauces') with ordinality b(s, o)),
         ' · ' order by n), '')
    from jsonb_array_elements(la_obra_v2.sauces_norm(p)) with ordinality a(x, n);
$$;

-- Guarda la salsa de cada pieza que viene en items[] (llave "sauces"). Un producto sin esa llave conserva la que tenía.
create or replace function la_obra_v2.order_apply_sauces(p_order int, p_items jsonb)
returns void language plpgsql as $$
declare r record; it jsonb; v_list jsonb; v_has boolean; v_left int; v_q int; v_out jsonb; e jsonb;
begin
  for r in select oi.id, oi.product_id, oi.quantity, oi.sauces, coalesce(p.uses_sauce, false) as uses_sauce
             from la_obra_v2.order_items oi join la_obra_v2.products p on p.id = oi.product_id where oi.order_id = p_order loop
    v_has := false;
    v_list := '[]'::jsonb;
    if jsonb_typeof(p_items) = 'array' then
      for it in select x from jsonb_array_elements(p_items) a(x) loop
        if jsonb_typeof(it) = 'object' and it ? 'sauces' and coalesce(la_obra_v2.jtext(it -> 'product_id'), '') ~ '^\s*\d{1,9}\s*$'
           and btrim(la_obra_v2.jtext(it -> 'product_id'))::int = r.product_id then
          v_has := true;
          v_list := v_list || coalesce(case when jsonb_typeof(it -> 'sauces') = 'array' then it -> 'sauces' end, '[]'::jsonb);
        end if;
      end loop;
    end if;
    if not v_has then v_list := coalesce(r.sauces, '[]'::jsonb); end if;
    if not r.uses_sauce then v_list := '[]'::jsonb; end if;

    -- Se recorta a la cantidad del producto (desde la primera combinación)
    v_out := '[]'::jsonb; v_left := r.quantity;
    for e in select x from jsonb_array_elements(la_obra_v2.sauces_norm(v_list)) a(x) loop
      exit when v_left <= 0;
      v_q := least((e ->> 'quantity')::int, v_left);
      v_left := v_left - v_q;
      v_out := v_out || jsonb_build_array(jsonb_set(e, '{quantity}', to_jsonb(v_q)));
    end loop;
    update la_obra_v2.order_items set sauces = nullif(v_out, '[]'::jsonb)
     where id = r.id and sauces is distinct from nullif(v_out, '[]'::jsonb);
  end loop;
end $$;

-- Insumos de UNA pieza con estas salsas: lo de siempre + lo propio de cada salsa repartido entre ellas.
-- Sin salsas elegidas → el promedio (igual que antes).
create or replace function la_obra_v2.inv_product_parts_combo(p_product int, p_mode text, p_sauces text[])
returns table(input_id int, qty numeric) language sql stable as $$
  select * from la_obra_v2.inv_product_parts_sauce(p_product, p_mode, null)
   where coalesce(cardinality(p_sauces), 0) = 0
  union all
  select x.input_id, sum(x.qty) from (
    select pp.input_id, pp.qty from la_obra_v2.inv_product_parts_sauce(p_product, p_mode, '-') pp   -- '-' = solo lo de siempre
    union all
    select pp.input_id, pp.qty / cardinality(p_sauces)
      from unnest(p_sauces) s(k)
      cross join lateral (
        select a.input_id, a.qty - coalesce(c.qty, 0) as qty
          from la_obra_v2.inv_product_parts_sauce(p_product, p_mode, s.k) a
          left join la_obra_v2.inv_product_parts_sauce(p_product, p_mode, '-') c on c.input_id = a.input_id
      ) pp
     where pp.qty <> 0
  ) x
  where coalesce(cardinality(p_sauces), 0) > 0
  group by x.input_id;
$$;

-- Al entregar: cada pieza descuenta lo de sus salsas; las piezas sin salsa elegida, el promedio
create or replace function la_obra_v2.inv_consume_order(p_order int, p_user int)
returns void language plpgsql as $$
declare o record; r record; v_mode text;
begin
  select id, delivery_mode into o from la_obra_v2.orders where id = p_order;
  if o.id is null then return; end if;
  if exists(select 1 from la_obra_v2.inventory_movements where reference_type = 'order' and reference_id = p_order and movement_type = 'sale') then return; end if;
  v_mode := coalesce(nullif(o.delivery_mode, ''), 'local');
  for r in
    with norm as (
      select oi.product_id, oi.quantity, la_obra_v2.sauces_norm(oi.sauces) as s from la_obra_v2.order_items oi where oi.order_id = p_order
    ), pieces as (
      select n.product_id, array(select jsonb_array_elements_text(x -> 'sauces')) as sauces, (x ->> 'quantity')::int as q
        from norm n cross join lateral jsonb_array_elements(n.s) a(x)
      union all
      select n.product_id, '{}'::text[], n.quantity - coalesce((select sum((x ->> 'quantity')::int) from jsonb_array_elements(n.s) a(x)), 0)
        from norm n
    )
    select pp.input_id, sum(pp.qty * pc.q) as qty
      from pieces pc cross join lateral la_obra_v2.inv_product_parts_combo(pc.product_id, v_mode, pc.sauces) pp
     where pc.q > 0
     group by pp.input_id order by pp.input_id
  loop
    perform la_obra_v2.inv_record(r.input_id, 'sale', -r.qty, la_obra_v2.input_cost(r.input_id), 'order', p_order, null, p_user);
  end loop;
end $$;

-- Costo de UNA pieza con estas salsas (lo propio de cada salsa repartido entre ellas)
create or replace function la_obra_v2.product_cost_combo(p_product int, p_mode text, p_sauces text[])
returns numeric language plpgsql stable as $$
declare v_base numeric; v_sum numeric := 0; v_c numeric; k text;
begin
  if coalesce(cardinality(p_sauces), 0) = 0 then
    return (la_obra_v2.product_cost_sauce(p_product, p_mode, null) ->> 'standard_cost')::numeric;
  end if;
  v_base := (la_obra_v2.product_cost_sauce(p_product, p_mode, '-') ->> 'standard_cost')::numeric;
  if v_base is null then return null; end if;
  foreach k in array p_sauces loop
    v_c := (la_obra_v2.product_cost_sauce(p_product, p_mode, k) ->> 'standard_cost')::numeric;
    if v_c is null then return null; end if;
    v_sum := v_sum + (v_c - v_base);
  end loop;
  return v_base + v_sum / cardinality(p_sauces);
end $$;

-- Costo estándar por pieza de una línea del pedido, según las salsas elegidas
create or replace function la_obra_v2.order_line_cost(p_product int, p_mode text, p_sauces jsonb, p_qty int)
returns numeric language plpgsql stable as $$
declare s jsonb; v_sum numeric := 0; v_left int := p_qty; v_c numeric; v_q int;
begin
  if coalesce(p_qty, 0) <= 0 then return null; end if;
  for s in select x from jsonb_array_elements(la_obra_v2.sauces_norm(p_sauces)) a(x) loop
    v_q := least((s ->> 'quantity')::int, v_left);
    continue when v_q <= 0;
    v_c := la_obra_v2.product_cost_combo(p_product, p_mode, array(select jsonb_array_elements_text(s -> 'sauces')));
    if v_c is null then return null; end if;
    v_sum := v_sum + v_c * v_q;
    v_left := v_left - v_q;
  end loop;
  if v_left > 0 then
    v_c := la_obra_v2.product_cost_combo(p_product, p_mode, '{}');
    if v_c is null then return null; end if;
    v_sum := v_sum + v_c * v_left;
  end if;
  return round(v_sum / p_qty, 4);
end $$;

-- Lo guardado con el formato anterior se pasa al nuevo (mismo significado: una salsa por pieza)
update la_obra_v2.order_items set sauces = nullif(la_obra_v2.sauces_norm(sauces), '[]'::jsonb)
 where sauces is not null and sauces::text like '%"sauce":%';

create or replace function la_obra_v2.order_items_json(p_order int)
returns jsonb language sql stable as $$
  select coalesce(jsonb_agg(jsonb_build_object('product_id', oi.product_id, 'name', p.name, 'quantity', oi.quantity,
    'unit_price', oi.unit_price::float8, 'subtotal', oi.subtotal::float8,
    'notes', coalesce(oi.notes, '[]'::jsonb), 'sauces', la_obra_v2.sauces_norm(oi.sauces),
    'uses_sauce', coalesce(p.uses_sauce, false), 'type', p.type) order by oi.id), '[]')
  from la_obra_v2.order_items oi join la_obra_v2.products p on p.id = oi.product_id where oi.order_id = p_order;
$$;

-- ---------- 3. Cobro de diferencias con otro método ----------
-- amount > 0: se cobró aparte con ese método · amount < 0: se regresó con ese método
create table if not exists la_obra_v2.payment_parts (
  id                serial primary key,
  order_id          int not null references la_obra_v2.orders(id) on update cascade on delete restrict,
  payment_method_id int not null references la_obra_v2.payment_methods(id) on update cascade on delete restrict,
  amount            numeric(10,2) not null,
  cash_received     numeric(10,2) null,
  change_amount     numeric(10,2) null,
  commission_amount numeric(10,2) null,
  paid_at           timestamp not null default localtimestamp,
  user_id           int null
);
create index if not exists ix_payment_parts_order on la_obra_v2.payment_parts(order_id);

-- Todo lo cobrado por método: el cobro principal (menos lo que se cobró/regresó con otro método) + las partes
create or replace view la_obra_v2.payment_lines as
  select p.order_id, p.payment_method_id,
         p.amount - coalesce((select sum(x.amount) from la_obra_v2.payment_parts x where x.order_id = p.order_id), 0) as amount,
         p.commission_amount, p.paid_at, 'main'::text as kind
    from la_obra_v2.payments p
  union all
  select x.order_id, x.payment_method_id, x.amount, x.commission_amount, x.paid_at, 'part'::text
    from la_obra_v2.payment_parts x
    join la_obra_v2.payments p on p.order_id = x.order_id;

-- Partes de un pedido para mostrarlas: [{method, amount, at}]
create or replace function la_obra_v2.order_payment_parts(p_order int)
returns jsonb language sql stable as $$
  select coalesce(jsonb_agg(jsonb_build_object('payment_method_id', x.payment_method_id, 'payment_method', pm.name, 'amount', x.amount::float8,
           'cash_received', x.cash_received::float8, 'change_amount', x.change_amount::float8, 'paid_at', la_obra_v2.fmt_ts(x.paid_at)) order by x.id), '[]')
    from la_obra_v2.payment_parts x join la_obra_v2.payment_methods pm on pm.id = x.payment_method_id where x.order_id = p_order;
$$;

-- Lo que queda en el cobro principal: su comisión se calcula sobre lo que realmente entró por ese método
create or replace function la_obra_v2.payment_fix_main_commission(p_order int)
returns void language sql as $$
  update la_obra_v2.payments p set commission_amount = la_obra_v2.payment_commission(p.payment_method_id,
           p.amount - coalesce((select sum(x.amount) from la_obra_v2.payment_parts x where x.order_id = p.order_id), 0))
   where p.order_id = p_order;
$$;

-- Respaldos: también el orden del punto de venta y las partes de cobro
create or replace function la_obra_v2.backup_tables()
returns text[] language sql immutable as $$
  select array['users','sessions','money_accounts','money_settings','categories','payment_methods','inputs','input_units','products',
               'preparations','preparation_inputs','recipes','product_components','orders','order_items','payments','payment_parts','purchases',
               'purchase_items','purchase_payments','purchase_history','expenses','expense_history','waste_records','inventory_movements',
               'order_test_invoices','work_location','attendance','notes','money_movements','money_reserves','money_debts','errands','pos_layout'];
$$;

-- (de 21: al quitar el cobro ya no dice que se regresó dinero)
create or replace function la_obra_v2.order_edit_summary(a jsonb, z jsonb, adj jsonb default null)
returns text language plpgsql immutable as $$
declare parts text[] := '{}'; r record; pz jsonb := z -> 'payment'; v_t text; v_m text;
begin
  for r in
    select coalesce(x.pid, y.pid) as pid, coalesce(y.name, x.name) as name, coalesce(x.qty, 0) as q0, coalesce(y.qty, 0) as q1, x.ord as o0, y.ord as o1,
           coalesce(x.notes, '[]'::jsonb) as n0, coalesce(y.notes, '[]'::jsonb) as n1,
           coalesce(x.sauces, '[]'::jsonb) as s0, coalesce(y.sauces, '[]'::jsonb) as s1
      from (select (e ->> 'product_id')::int as pid, e ->> 'name' as name, (e ->> 'quantity')::int as qty, n as ord, e -> 'notes' as notes, e -> 'sauces' as sauces
              from jsonb_array_elements(coalesce(a -> 'items', '[]')) with ordinality s(e, n)) x
      full join (select (e ->> 'product_id')::int as pid, e ->> 'name' as name, (e ->> 'quantity')::int as qty, n as ord, e -> 'notes' as notes, e -> 'sauces' as sauces
              from jsonb_array_elements(coalesce(z -> 'items', '[]')) with ordinality s(e, n)) y on y.pid = x.pid
     order by (x.ord is null), x.ord, y.ord
  loop
    if r.q0 = 0 and r.q1 > 0 then parts := parts || ('Agregó ' || r.q1 || '× ' || r.name);
    elsif r.q1 = 0 and r.q0 > 0 then parts := parts || ('Quitó ' || r.q0 || '× ' || r.name);
    elsif r.q0 <> r.q1 then parts := parts || (r.name || ': ' || r.q0 || ' → ' || r.q1);
    end if;
    -- Preferencias por pieza ("1 sin tomate")
    if r.q1 > 0 and r.n0 is distinct from r.n1 then
      parts := parts || ('Preferencias de ' || r.name || ': ' || coalesce(nullif(la_obra_v2.notes_text(r.n1), ''), 'ninguna'));
    end if;
    -- Salsa por pieza ("2 BBQ · 1 Búfalo")
    if r.q1 > 0 and r.s0 is distinct from r.s1 then
      parts := parts || ('Salsa de ' || r.name || ': ' || coalesce(nullif(la_obra_v2.sauces_text(r.s1), ''), 'sin elegir'));
    end if;
  end loop;
  if coalesce(a -> 'extras', '[]'::jsonb) is distinct from coalesce(z -> 'extras', '[]'::jsonb) then
    parts := parts || ('Cargos extra: ' || coalesce(nullif(la_obra_v2.extras_text(z -> 'extras'), ''), 'ninguno'));
  end if;
  if (a ->> 'delivery_mode') is distinct from (z ->> 'delivery_mode') then
    parts := parts || ('Ahora ' || case when z ->> 'delivery_mode' = 'takeaway' then 'para llevar' else 'para comer aquí' end);
  end if;
  if coalesce(a ->> 'customer_name', '') is distinct from coalesce(z ->> 'customer_name', '') then
    parts := parts || ('Cliente: ' || coalesce(nullif(a ->> 'customer_name', ''), '—') || ' → ' || coalesce(nullif(z ->> 'customer_name', ''), '—'));
  end if;
  if (a ->> 'total')::numeric is distinct from (z ->> 'total')::numeric then
    parts := parts || ('Total: ' || la_obra_v2.fmt_money((a ->> 'total')::numeric) || ' → ' || la_obra_v2.fmt_money((z ->> 'total')::numeric));
  end if;

  if adj is not null then
    v_t := adj ->> 'type';
    v_m := adj ->> 'method';
    if v_t = 'refund' then
      parts := parts || ('Se regresaron ' || la_obra_v2.fmt_money((adj ->> 'amount')::numeric) || ' al cliente (' || v_m || ')');
    elsif v_t = 'charge' then
      parts := parts || ('Cobró ' || la_obra_v2.fmt_money((adj ->> 'amount')::numeric) || ' más (' || v_m || ')'
        || case when adj ? 'received' then
             case when (adj ->> 'change')::numeric > 0
                  then ': pagó con ' || la_obra_v2.fmt_money((adj ->> 'received')::numeric) || ', cambio ' || la_obra_v2.fmt_money((adj ->> 'change')::numeric)
                  else ': pago exacto' end
           else '' end);
    elsif v_t in ('new', 'method_change') then
      parts := parts || (case when v_t = 'method_change'
                                then 'Cambió el cobro de ' || (adj ->> 'method_before') || ' a ' || v_m || ': se regresaron '
                                     || la_obra_v2.fmt_money((adj ->> 'refund')::numeric) || ' (' || (adj ->> 'method_before') || ') y se cobraron '
                                     || la_obra_v2.fmt_money((adj ->> 'amount')::numeric) || ' (' || v_m || ')'
                                else 'Cobrado con ' || v_m || ' ' || la_obra_v2.fmt_money((adj ->> 'amount')::numeric) end
        || case when adj ? 'received' then
             case when (adj ->> 'change')::numeric > 0
                  then ': pagó con ' || la_obra_v2.fmt_money((adj ->> 'received')::numeric) || ', cambio ' || la_obra_v2.fmt_money((adj ->> 'change')::numeric)
                  else ': pago exacto' end
           else '' end);
    elsif v_t = 'removed' then
      parts := parts || ('Se quitó el cobro de ' || la_obra_v2.fmt_money((adj ->> 'amount')::numeric) || ' (' || v_m || '): no había pagado; queda por cobrar');
    end if;
  end if;
  if cardinality(parts) = 0 then return null; end if;
  return array_to_string(parts, ' · ');
end $$;

-- (de 21: el cobro al editar solo cuadra la diferencia, con el método que se elija)
create or replace function la_obra_v2.ep_orders__edit(m text, q jsonb, b jsonb, t text)
returns jsonb language plpgsql as $$
declare u la_obra_v2.users; v_id int; o record; v_mode text; v_customer text; v_reason text; it jsonb; v_pid int; v_q int;
        v_lines jsonb := '{}'; k text; pr record; v_before jsonb; v_after jsonb; v_summary text; v_total numeric;
        v_pay jsonb; v_has_pay boolean; pm record; cur record; v_cash numeric; v_change numeric; v_cash_j jsonb;
        v_adj jsonb; v_diff numeric; v_received numeric; v_is_cash boolean; v_extras jsonb; v_old_sauces jsonb; v_max_item int;
begin
  perform la_obra_v2.method(m, 'POST');
  u := la_obra_v2.auth_long(t);
  b := la_obra_v2.body(b);
  v_id := la_obra_v2.positive_id(b -> 'order_id', 'El id del pedido no es válido');
  select id, order_status, delivery_status, delivery_mode, customer_name, extras into o from la_obra_v2.orders where id = v_id for update;
  if o.id is null then perform la_obra_v2.fail(404, 'Pedido no encontrado'); end if;
  if o.order_status = 'cancelled' then perform la_obra_v2.fail(409, 'El pedido está cancelado'); end if;
  if o.order_status <> 'confirmed' then perform la_obra_v2.fail(409, 'El pedido aún no está confirmado'); end if;
  if o.delivery_status = 'delivered' then perform la_obra_v2.fail(409, 'El pedido ya se entregó; ya no se puede editar'); end if;

  -- Modalidad y cliente (si no vienen, se conservan)
  v_mode := o.delivery_mode;
  if b ? 'delivery_mode' and la_obra_v2.jtext(b -> 'delivery_mode') is not null then v_mode := la_obra_v2.jtext(b -> 'delivery_mode'); end if;
  if v_mode not in ('local','takeaway') then perform la_obra_v2.fail(422, 'Modalidad inválida'); end if;
  v_customer := o.customer_name;
  if b ? 'customer_name' then v_customer := nullif(la_obra_v2.jstr(b -> 'customer_name'), ''); end if;
  if char_length(coalesce(v_customer, '')) > 80 then perform la_obra_v2.fail(422, 'Nombre del cliente demasiado largo'); end if;
  v_reason := nullif(la_obra_v2.jstr(b -> 'reason'), '');
  if char_length(coalesce(v_reason, '')) > 255 then perform la_obra_v2.fail(422, 'El motivo es demasiado largo'); end if;

  -- Productos (se juntan repetidos)
  if jsonb_typeof(b -> 'items') is distinct from 'array' or jsonb_array_length(b -> 'items') = 0 then
    perform la_obra_v2.fail(422, 'El pedido debe tener al menos un producto; si ya no lo quieren, cancélalo');
  end if;
  for it in select * from jsonb_array_elements(b -> 'items') loop
    v_pid := la_obra_v2.positive_id(it -> 'product_id');
    if not la_obra_v2.is_int(it -> 'quantity') or la_obra_v2.num(it -> 'quantity') <= 0 or la_obra_v2.num(it -> 'quantity') > 999 then
      perform la_obra_v2.fail(422, 'Cantidad inválida');
    end if;
    v_q := la_obra_v2.num(it -> 'quantity');
    v_lines := jsonb_set(v_lines, array[v_pid::text], to_jsonb(coalesce((v_lines ->> v_pid::text)::int, 0) + v_q));
  end loop;
  -- Solo se exige que esté disponible lo que se agrega; lo que ya estaba se respeta
  for k in select key from jsonb_each(v_lines) loop
    if not exists(select 1 from la_obra_v2.order_items where order_id = v_id and product_id = k::int) then
      select id, name, price, status, is_available into pr from la_obra_v2.products where id = k::int;
      if pr.id is null then perform la_obra_v2.fail(404, 'Producto no encontrado'); end if;
      if pr.status <> 'active' or not pr.is_available then perform la_obra_v2.fail(409, pr.name || ' no está disponible'); end if;
    end if;
  end loop;

  -- Cargos extra: si vienen se reemplazan; si no, se conservan
  v_extras := o.extras;
  if b ? 'extras' then v_extras := la_obra_v2.extras_clean(b -> 'extras'); end if;

  v_before := la_obra_v2.order_snapshot(v_id);
  select coalesce(jsonb_object_agg(id::text, coalesce(sauces, '[]'::jsonb)), '{}'::jsonb), coalesce(max(id), 0)
    into v_old_sauces, v_max_item from la_obra_v2.order_items where order_id = v_id;

  -- Quitar, cambiar cantidad y agregar
  delete from la_obra_v2.order_items where order_id = v_id and not (v_lines ? product_id::text);
  for k, v_q in select e.key, e.value::int from jsonb_each_text(v_lines) e loop
    if exists(select 1 from la_obra_v2.order_items where order_id = v_id and product_id = k::int) then
      update la_obra_v2.order_items set quantity = v_q, subtotal = round(unit_price * v_q, 2)
       where order_id = v_id and product_id = k::int and quantity <> v_q;
    else
      select price into pr from la_obra_v2.products where id = k::int;
      insert into la_obra_v2.order_items(order_id, product_id, quantity, unit_price, subtotal, standard_unit_cost)
      values (v_id, k::int, v_q, pr.price, round(pr.price * v_q, 2), (la_obra_v2.product_cost(k::int, v_mode) ->> 'standard_cost')::numeric);
    end if;
  end loop;
  -- Si cambió la modalidad, el costo estándar de cada línea se vuelve a calcular (empaques para llevar, etc.)
  if v_mode is distinct from o.delivery_mode then
    update la_obra_v2.order_items oi set standard_unit_cost = (la_obra_v2.product_cost(oi.product_id, v_mode) ->> 'standard_cost')::numeric
     where oi.order_id = v_id;
  end if;
  -- Preferencias por pieza: se cambian solo si vienen; si no, se conservan (recortadas a la nueva cantidad)
  perform la_obra_v2.order_apply_notes(v_id, b -> 'items');
  -- Salsa por pieza: igual que las preferencias. Si cambió la salsa (o la línea es nueva), se recalcula su costo
  perform la_obra_v2.order_apply_sauces(v_id, b -> 'items');
  update la_obra_v2.order_items oi set standard_unit_cost = la_obra_v2.order_line_cost(oi.product_id, v_mode, oi.sauces, oi.quantity)
   where oi.order_id = v_id and (oi.sauces is not null or (v_old_sauces -> oi.id::text) <> '[]'::jsonb)
     and (oi.id > v_max_item or coalesce(oi.sauces, '[]'::jsonb) is distinct from (v_old_sauces -> oi.id::text) or v_mode is distinct from o.delivery_mode);
  select round(coalesce(sum(subtotal), 0) + la_obra_v2.extras_total(v_extras), 2) into v_total from la_obra_v2.order_items where order_id = v_id;
  update la_obra_v2.orders set extras = v_extras, total = v_total, delivery_mode = v_mode, customer_name = v_customer where id = v_id;

  -- Cobro. Si ya estaba pagado, solo se cuadra la DIFERENCIA contra lo que ya se había cobrado:
  --   · el total subió → se cobra solo lo que falta, con el método que se elija
  --       (mismo método: se suma al cobro; otro método: queda como parte aparte en payment_parts)
  --   · el total bajó  → se regresa solo la diferencia (por el método que se elija; normalmente el mismo)
  --   · no cambió      → el cobro queda igual
  --   · antes por cobrar y ahora "ya pagó" → se cobra el total completo
  --   · payment = null → se quita el cobro (no te había pagado)
  -- En payments siempre queda amount = nuevo total; lo que entró por otro método está en payment_parts.
  v_has_pay := b ? 'payment';
  v_pay := b -> 'payment';
  select p.id, p.payment_method_id, p.amount, p.cash_received, p.change_amount, pm2.name into cur
    from la_obra_v2.payments p join la_obra_v2.payment_methods pm2 on pm2.id = p.payment_method_id where p.order_id = v_id;
  if v_has_pay and (v_pay is null or jsonb_typeof(v_pay) = 'null') then
    if cur.id is not null then
      v_adj := jsonb_build_object('type', 'removed', 'amount', cur.amount, 'method', cur.name);
      delete from la_obra_v2.payment_parts where order_id = v_id;
      delete from la_obra_v2.payments where order_id = v_id;
    end if;
    update la_obra_v2.orders set payment_status = 'pending' where id = v_id;
  elsif v_has_pay or cur.id is not null then
    if v_has_pay then
      if jsonb_typeof(v_pay) <> 'object' then perform la_obra_v2.fail(422, 'Datos de pago inválidos'); end if;
      if la_obra_v2.not_empty(v_pay -> 'payment_method_id') then
        select id, name, status into pm from la_obra_v2.payment_methods where id = la_obra_v2.positive_id(v_pay -> 'payment_method_id', 'Elige el método de pago');
        if pm.id is null then perform la_obra_v2.fail(404, 'Método de pago no encontrado'); end if;
        -- Un método que ya se desactivó solo se acepta si es el que ya tenía el cobro
        if pm.status <> 'active' and pm.id is distinct from cur.payment_method_id then perform la_obra_v2.fail(409, 'El método de pago está inactivo'); end if;
      elsif cur.id is not null then
        select id, name, status into pm from la_obra_v2.payment_methods where id = cur.payment_method_id;
      else
        perform la_obra_v2.fail(422, 'Elige el método de pago');
      end if;
    else
      v_pay := '{}'::jsonb;
      select id, name, status into pm from la_obra_v2.payment_methods where id = cur.payment_method_id;
    end if;
    v_is_cash := lower(btrim(pm.name)) = 'efectivo';
    v_cash := null; v_change := null;

    if cur.id is not null then
      v_diff := round(v_total - cur.amount, 2);
      -- Lo del cobro principal (efectivo recibido y cambio) se queda como estaba, salvo que la diferencia sea con ese mismo método
      v_cash := cur.cash_received; v_change := cur.change_amount;
      if v_diff > 0 then
        -- Falta cobrar la diferencia
        v_adj := jsonb_build_object('type', 'charge', 'amount', v_diff, 'method', pm.name);
        v_received := null;
        if v_is_cash then
          v_cash_j := coalesce(nullif(v_pay -> 'difference_received', 'null'::jsonb), to_jsonb(v_diff));
          if not la_obra_v2.is_num(v_cash_j) or la_obra_v2.num(v_cash_j) < v_diff then
            perform la_obra_v2.fail(422, 'Con lo que pagó no alcanza la diferencia (' || la_obra_v2.fmt_money(v_diff) || ')');
          end if;
          v_received := round(la_obra_v2.num(v_cash_j), 2);
          v_adj := v_adj || jsonb_build_object('received', v_received, 'change', round(v_received - v_diff, 2));
        end if;
        if pm.id = cur.payment_method_id then
          if v_is_cash then
            v_change := round(v_received - v_diff, 2);
            v_cash := v_total + v_change;
          end if;
        else
          v_adj := v_adj || jsonb_build_object('method_before', cur.name);
          insert into la_obra_v2.payment_parts(order_id, payment_method_id, amount, cash_received, change_amount, commission_amount, user_id)
          values (v_id, pm.id, v_diff, v_received, case when v_received is not null then round(v_received - v_diff, 2) end,
                  la_obra_v2.payment_commission(pm.id, v_diff), u.id);
        end if;
      elsif v_diff < 0 then
        -- Bajó el total: se regresa solo la diferencia
        v_adj := jsonb_build_object('type', 'refund', 'amount', -v_diff, 'method', pm.name);
        if pm.id = cur.payment_method_id then
          if v_is_cash then v_cash := v_total; v_change := 0; end if;
        else
          insert into la_obra_v2.payment_parts(order_id, payment_method_id, amount, user_id)
          values (v_id, pm.id, v_diff, u.id);
        end if;
      end if;
      update la_obra_v2.payments set amount = v_total, cash_received = v_cash, change_amount = v_change where id = cur.id;
      perform la_obra_v2.payment_fix_main_commission(v_id);
    else
      -- Antes por cobrar: se cobra el total completo
      v_adj := jsonb_build_object('type', 'new', 'amount', v_total, 'method', pm.name);
      if v_is_cash then
        v_cash_j := coalesce(nullif(v_pay -> 'cash_received', 'null'::jsonb), to_jsonb(v_total));
        if not la_obra_v2.is_num(v_cash_j) or la_obra_v2.num(v_cash_j) < v_total then
          perform la_obra_v2.fail(422, 'El efectivo recibido debe cubrir el total (' || la_obra_v2.fmt_money(v_total) || ')');
        end if;
        v_cash := round(la_obra_v2.num(v_cash_j), 2);
        v_change := round(v_cash - v_total, 2);
        v_adj := v_adj || jsonb_build_object('received', v_cash, 'change', v_change);
      end if;
      insert into la_obra_v2.payments(order_id, payment_method_id, amount, cash_received, change_amount, commission_amount)
      values (v_id, pm.id, v_total, v_cash, v_change, la_obra_v2.payment_commission(pm.id, v_total));
    end if;
    update la_obra_v2.orders set payment_status = 'paid' where id = v_id;
  end if;

  v_after := la_obra_v2.order_snapshot(v_id);
  v_summary := la_obra_v2.order_edit_summary(v_before, v_after, v_adj);
  if v_summary is null then perform la_obra_v2.fail(422, 'No hiciste ningún cambio'); end if;

  insert into la_obra_v2.order_edits(order_id, user_id, summary, reason, before_data, after_data, payment_adjustment)
  values (v_id, u.id, v_summary, v_reason, v_before, v_after, v_adj);
  update la_obra_v2.orders set edited_at = localtimestamp, edit_count = edit_count + 1 where id = v_id;

  return la_obra_v2.ok(200, 'Pedido actualizado', jsonb_build_object(
    'order', jsonb_build_object('id', v_id, 'total', v_total::float8, 'payment_status', v_after ->> 'payment_status',
      'change_amount', coalesce((v_adj ->> 'change')::numeric, v_change)::float8),
    'edit', jsonb_build_object('summary', v_summary, 'payment_adjustment', v_adj)));
end $$;

-- (de 21: también las partes del cobro con otro método)
create or replace function la_obra_v2.ep_orders__active(m text, q jsonb, b jsonb, t text)
returns jsonb language plpgsql as $$
begin
  perform la_obra_v2.method(m, 'GET');
  perform la_obra_v2.auth_long(t);
  return la_obra_v2.ok(200, 'Pedidos en curso', jsonb_build_object('orders', (
    select coalesce(jsonb_agg(jsonb_build_object('id', o.id, 'total', o.total::float8, 'order_status', o.order_status, 'payment_status', o.payment_status,
      'delivery_status', o.delivery_status, 'delivery_mode', o.delivery_mode, 'customer_name', o.customer_name, 'created_at', o.created_at,
      'confirmed_at', o.confirmed_at, 'user_name', u.name, 'edited_at', o.edited_at, 'edit_count', o.edit_count,
      'payment_method_id', p.payment_method_id, 'payment_method', pm.name, 'cash_received', p.cash_received::float8,
      'change_amount', p.change_amount::float8, 'items', la_obra_v2.order_items_json(o.id), 'extras', coalesce(o.extras, '[]'::jsonb), 'payment_parts', la_obra_v2.order_payment_parts(o.id)) order by o.created_at, o.id), '[]')
    from la_obra_v2.orders o join la_obra_v2.users u on u.id = o.user_id
    left join la_obra_v2.payments p on p.order_id = o.id left join la_obra_v2.payment_methods pm on pm.id = p.payment_method_id
    where o.order_status = 'confirmed' and (o.payment_status = 'pending' or o.delivery_status = 'pending'))));
end $$;

-- (de 21: también las partes del cobro con otro método)
create or replace function la_obra_v2.ep_sales__index(m text, q jsonb, b jsonb, t text)
returns jsonb language plpgsql as $$
declare u la_obra_v2.users; v_ps text := la_obra_v2.jtext(la_obra_v2.qparam(q, 'payment_status')); v_ds text := la_obra_v2.jtext(la_obra_v2.qparam(q, 'delivery_status'));
        v_os text := la_obra_v2.jtext(la_obra_v2.qparam(q, 'order_status')); v_pm int; v_date date;
begin
  perform la_obra_v2.method(m, 'GET');
  u := la_obra_v2.auth_long(t);
  if v_ps is not null and v_ps not in ('pending','paid') then perform la_obra_v2.fail(422, 'Filtro payment_status inválido'); end if;
  if v_ds is not null and v_ds not in ('pending','delivered') then perform la_obra_v2.fail(422, 'Filtro delivery_status inválido'); end if;
  if v_os is not null and v_os not in ('open','confirmed','cancelled') then perform la_obra_v2.fail(422, 'Filtro order_status inválido'); end if;
  if la_obra_v2.qparam(q, 'payment_method_id') is not null then
    if not la_obra_v2.int_arg(q -> 'payment_method_id') then perform la_obra_v2.fail(422, 'Filtro payment_method_id inválido'); end if;
    v_pm := la_obra_v2.num(q -> 'payment_method_id');
  end if;
  if u.role <> 'employee' and la_obra_v2.qparam(q, 'date') is not null then
    v_date := la_obra_v2.dateval(q -> 'date', 'Filtro date inválido');
  end if;
  return la_obra_v2.ok(200, 'Ventas', jsonb_build_object('scope', case when u.role = 'employee' then 'today_own' else 'all' end, 'sales', (
    select coalesce(jsonb_agg(jsonb_build_object('id', o.id, 'user_id', o.user_id, 'user_name', us.name, 'delivery_mode', o.delivery_mode,
      'customer_name', o.customer_name, 'created_at', o.created_at, 'confirmed_at', o.confirmed_at, 'delivered_at', o.delivered_at,
      'cancelled_at', o.cancelled_at, 'total', o.total::float8, 'order_status', o.order_status, 'payment_status', o.payment_status,
      'delivery_status', o.delivery_status, 'payment_method_id', pm.id, 'payment_method', pm.name, 'paid_at', p.paid_at,
      'commission_amount', p.commission_amount::float8, 'cash_received', p.cash_received::float8, 'change_amount', p.change_amount::float8,
      'edited_at', o.edited_at, 'edit_count', o.edit_count,
      'items', la_obra_v2.order_items_json(o.id), 'extras', coalesce(o.extras, '[]'::jsonb), 'payment_parts', la_obra_v2.order_payment_parts(o.id)) order by o.created_at desc, o.id desc), '[]')
    from la_obra_v2.orders o join la_obra_v2.users us on us.id = o.user_id
    left join la_obra_v2.payments p on p.order_id = o.id left join la_obra_v2.payment_methods pm on pm.id = p.payment_method_id
    where (v_ps is null or o.payment_status = v_ps) and (v_ds is null or o.delivery_status = v_ds) and (v_os is null or o.order_status = v_os)
      and (v_pm is null or p.payment_method_id = v_pm)
      and (u.role <> 'employee' or (o.user_id = u.id and o.created_at::date = current_date))
      and (v_date is null or o.created_at::date = v_date))));
end $$;

-- (de 21: también las partes del cobro con otro método)
create or replace function la_obra_v2.ep_sales__show(m text, q jsonb, b jsonb, t text)
returns jsonb language plpgsql as $$
declare u la_obra_v2.users; v_id int; o record;
begin
  perform la_obra_v2.method(m, 'GET');
  u := la_obra_v2.auth_long(t);
  if not la_obra_v2.int_arg(q -> 'id') then perform la_obra_v2.fail(422, 'El id no es válido'); end if;
  v_id := la_obra_v2.num(q -> 'id');
  select o2.*, us.name as user_name, p.id as payment_id, p.amount, p.cash_received, p.change_amount, p.paid_at, p.commission_amount, pm.id as pm_id, pm.name as pm_name
    into o from la_obra_v2.orders o2 join la_obra_v2.users us on us.id = o2.user_id
    left join la_obra_v2.payments p on p.order_id = o2.id left join la_obra_v2.payment_methods pm on pm.id = p.payment_method_id where o2.id = v_id;
  if o.id is null then perform la_obra_v2.fail(404, 'Venta o pedido no encontrado'); end if;
  if u.role = 'employee' and (o.user_id <> u.id or o.created_at::date <> current_date) then perform la_obra_v2.fail(403, 'Solo puedes consultar tus pedidos del día'); end if;
  return la_obra_v2.ok(200, 'Venta', jsonb_build_object('sale', jsonb_build_object('id', o.id, 'user', jsonb_build_object('id', o.user_id, 'name', o.user_name),
    'order_status', o.order_status, 'payment_status', o.payment_status, 'delivery_status', o.delivery_status, 'total', o.total::float8,
    'created_at', o.created_at, 'confirmed_at', o.confirmed_at, 'delivered_at', o.delivered_at, 'cancelled_at', o.cancelled_at,
    'edited_at', o.edited_at, 'edit_count', o.edit_count, 'edits', la_obra_v2.order_edits_json(o.id),
    'items', la_obra_v2.order_items_json(o.id), 'extras', coalesce(o.extras, '[]'::jsonb), 'payment_parts', la_obra_v2.order_payment_parts(o.id),
    'payment', case when o.payment_id is null then null else jsonb_build_object('id', o.payment_id, 'payment_method_id', o.pm_id, 'payment_method', o.pm_name,
      'amount', o.amount::float8, 'cash_received', o.cash_received::float8, 'change_amount', o.change_amount::float8, 'paid_at', o.paid_at,
      'commission_amount', o.commission_amount::float8) end)));
end $$;

-- (de 21: por método cuenta también lo cobrado/regresado con otro método al editar)
create or replace function la_obra_v2.cash_cut_calc(p_date date)
returns jsonb language plpgsql stable as $$
declare v_fund numeric; v_methods jsonb; v_total numeric; v_cash numeric; v_exp numeric; v_pending record; v_count int;
        v_cash_acc int := la_obra_v2.money_cash_account(); v_moves numeric; v_resale jsonb; v_extras numeric;
begin
  select coalesce((select amount from la_obra_v2.cash_openings where business_date = p_date), 0) into v_fund;

  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'orders', orders, 'amount', amount::float8,
           'commission', commission::float8, 'cash', is_cash) order by is_cash desc, amount desc, id), '[]'),
         coalesce(sum(amount), 0), coalesce(sum(amount) filter (where is_cash), 0), coalesce(sum(orders), 0)
    into v_methods, v_total, v_cash, v_count
    from (
      select pm.id, pm.name, lower(btrim(pm.name)) = 'efectivo' as is_cash,
             count(distinct s.order_id)::int orders, coalesce(sum(s.amount), 0) amount, coalesce(sum(s.commission_amount), 0) commission
        from la_obra_v2.payment_methods pm
        left join (
          select pay.payment_method_id, pay.order_id, pay.amount, pay.commission_amount
            from la_obra_v2.payment_lines pay join la_obra_v2.orders o on o.id = pay.order_id
           where o.order_status <> 'cancelled' and o.payment_status = 'paid' and pay.paid_at::date = p_date
        ) s on s.payment_method_id = pm.id
       group by pm.id, pm.name, pm.status
      having pm.status = 'active' or count(s.order_id) > 0
    ) m;

  select coalesce(sum(amount), 0) into v_exp from la_obra_v2.expenses
   where status = 'active' and created_at::date = p_date and coalesce(account_id, v_cash_acc) is not distinct from v_cash_acc;

  select coalesce(sum(amount), 0) into v_moves from la_obra_v2.money_movements
   where account_id = v_cash_acc and status = 'active' and kind <> 'adjust' and moved_at::date = p_date;

  select count(*)::int n, coalesce(sum(total), 0) amount into v_pending
    from la_obra_v2.orders where order_status <> 'cancelled' and payment_status = 'pending' and created_at::date = p_date;

  -- Reventa: de lo que entró por estos productos, cuánto repone lo que costaron y cuánto es diferencia
  select jsonb_build_object(
           'sold', round(coalesce(sum(x.sold), 0), 2)::float8,
           'cost', round(coalesce(sum(x.cost), 0), 2)::float8,
           'difference', round(coalesce(sum(x.sold), 0) - coalesce(sum(x.cost), 0), 2)::float8,
           'missing_cost', coalesce(bool_or(x.cost is null), false),
           'items', coalesce(jsonb_agg(jsonb_build_object('product_id', x.product_id, 'name', x.name, 'quantity', x.qty, 'sold', round(x.sold, 2)::float8,
                      'cost', round(x.cost, 2)::float8, 'difference', case when x.cost is null then null else round(x.sold - x.cost, 2)::float8 end)
                      order by x.sold desc, x.name) filter (where x.product_id is not null), '[]'::jsonb))
    into v_resale
    from (
      select oi.product_id, p.name, sum(oi.quantity)::int as qty, sum(oi.subtotal) as sold,
             case when bool_or(coalesce(oi.standard_unit_cost, (la_obra_v2.product_cost(oi.product_id, o.delivery_mode) ->> 'standard_cost')::numeric) is null) then null
                  else sum(oi.quantity * coalesce(oi.standard_unit_cost, (la_obra_v2.product_cost(oi.product_id, o.delivery_mode) ->> 'standard_cost')::numeric)) end as cost
        from la_obra_v2.order_items oi
        join la_obra_v2.orders o on o.id = oi.order_id
        join la_obra_v2.payments pay on pay.order_id = o.id
        join la_obra_v2.products p on p.id = oi.product_id
       where p.type = 'resale' and o.order_status <> 'cancelled' and o.payment_status = 'paid' and pay.paid_at::date = p_date
       group by oi.product_id, p.name
    ) x;

  select coalesce(sum(la_obra_v2.extras_total(o.extras)), 0) into v_extras
    from la_obra_v2.orders o join la_obra_v2.payments pay on pay.order_id = o.id
   where o.order_status <> 'cancelled' and o.payment_status = 'paid' and pay.paid_at::date = p_date and o.extras is not null;

  return jsonb_build_object(
    'resale', v_resale,
    'extras_total', round(v_extras, 2)::float8,
    'date', p_date,
    'fund', round(v_fund, 2)::float8,
    'opening', la_obra_v2.cash_opening_json(p_date),
    'methods', v_methods,
    'paid_orders', v_count,
    'total_sales', round(v_total, 2)::float8,
    'cash_sales', round(v_cash, 2)::float8,
    'non_cash_sales', round(v_total - v_cash, 2)::float8,
    'expenses', round(v_exp, 2)::float8,
    'expenses_list', (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'amount', e.amount::float8, 'reason', e.reason,
                        'user_name', u.name, 'created_at', e.created_at, 'status', e.status) order by e.created_at, e.id), '[]')
                        from la_obra_v2.expenses e join la_obra_v2.users u on u.id = e.user_id
                       where e.status = 'active' and e.created_at::date = p_date
                         and coalesce(e.account_id, v_cash_acc) is not distinct from v_cash_acc),
    'cash_moves', round(v_moves, 2)::float8,
    'cash_moves_list', (select coalesce(jsonb_agg(jsonb_build_object('id', mv.id, 'amount', mv.amount::float8, 'reason', mv.reason,
                          'user_name', u.name, 'created_at', mv.moved_at) order by mv.moved_at, mv.id), '[]')
                          from la_obra_v2.money_movements mv join la_obra_v2.users u on u.id = mv.user_id
                         where mv.account_id = v_cash_acc and mv.status = 'active' and mv.kind <> 'adjust' and mv.moved_at::date = p_date),
    'cash_from_sales', round(v_cash - v_exp + v_moves, 2)::float8,
    'expected_cash', round(v_fund + v_cash - v_exp + v_moves, 2)::float8,
    'pending_orders', v_pending.n,
    'pending_amount', round(v_pending.amount, 2)::float8);
end $$;

-- (por método: payment_lines)
create or replace function la_obra_v2.money_balance(p_account int)
returns numeric language plpgsql stable as $$
declare a la_obra_v2.money_accounts; v_mov numeric; v_sales numeric; v_exp numeric; v_pur numeric;
begin
  select * into a from la_obra_v2.money_accounts where id = p_account;
  if a.id is null then return 0; end if;
  select coalesce(sum(amount), 0) into v_mov from la_obra_v2.money_movements where account_id = a.id and status = 'active';
  select coalesce(sum(pay.amount - coalesce(pay.commission_amount, 0)), 0) into v_sales
    from la_obra_v2.payment_lines pay join la_obra_v2.orders o on o.id = pay.order_id
   where o.order_status <> 'cancelled' and o.payment_status = 'paid' and pay.paid_at >= a.tracking_since
     and la_obra_v2.money_method_account(pay.payment_method_id) = a.id;
  select coalesce(sum(amount), 0) into v_exp from la_obra_v2.expenses
   where status = 'active' and created_at >= a.tracking_since
     and coalesce(account_id, la_obra_v2.money_cash_account()) = a.id;
  select coalesce(sum(r.amount), 0) into v_pur from la_obra_v2.purchase_pay_rows() r
   where r.created_at >= a.tracking_since and la_obra_v2.money_method_account(r.payment_method_id) = a.id;
  return round(v_mov + v_sales - v_exp - v_pur, 2);
end $$;

-- (por método: payment_lines)
create or replace function la_obra_v2.money_account_history(p_account int, p_limit int default 80)
returns jsonb language plpgsql stable as $$
declare a la_obra_v2.money_accounts; r jsonb;
begin
  select * into a from la_obra_v2.money_accounts where id = p_account;
  select coalesce(jsonb_agg(x order by x ->> 'at' desc), '[]') into r from (
    select x from (
      select jsonb_build_object('type', 'movement', 'id', mv.id, 'kind', mv.kind, 'amount', mv.amount::float8, 'reason', mv.reason,
               'at', to_char(mv.moved_at, 'YYYY-MM-DD"T"HH24:MI:SS'), 'user_name', u.name, 'status', mv.status,
               'cancel_reason', mv.cancel_reason, 'group_id', mv.group_id, 'manual', mv.ref_type is null) x
        from la_obra_v2.money_movements mv join la_obra_v2.users u on u.id = mv.user_id where mv.account_id = a.id
      union all
      select jsonb_build_object('type', 'sales', 'amount', sum(pay.amount - coalesce(pay.commission_amount, 0))::float8,
               'reason', 'Ventas del día (' || count(*) || ')', 'at', to_char(max(pay.paid_at), 'YYYY-MM-DD"T"HH24:MI:SS'), 'status', 'active')
        from la_obra_v2.payment_lines pay join la_obra_v2.orders o on o.id = pay.order_id
       where o.order_status <> 'cancelled' and o.payment_status = 'paid' and pay.paid_at >= a.tracking_since
         and la_obra_v2.money_method_account(pay.payment_method_id) = a.id
       group by pay.paid_at::date
      union all
      select jsonb_build_object('type', 'expense', 'id', e.id, 'amount', (-e.amount)::float8, 'reason', 'Gasto: ' || e.reason,
               'at', to_char(e.created_at, 'YYYY-MM-DD"T"HH24:MI:SS'), 'status', 'active')
        from la_obra_v2.expenses e
       where e.status = 'active' and e.created_at >= a.tracking_since and coalesce(e.account_id, la_obra_v2.money_cash_account()) = a.id
      union all
      select jsonb_build_object('type', 'purchase', 'id', p.purchase_id, 'amount', (-p.amount)::float8,
               'reason', 'Compra' || coalesce(' en ' || nullif(p.supplier, ''), ''),
               'at', to_char(p.created_at, 'YYYY-MM-DD"T"HH24:MI:SS'), 'status', 'active')
        from la_obra_v2.purchase_pay_rows() p
       where p.created_at >= a.tracking_since and la_obra_v2.money_method_account(p.payment_method_id) = a.id
    ) all_rows order by x ->> 'at' desc limit p_limit
  ) lim;
  return r;
end $$;

-- (por método: payment_lines)
create or replace function la_obra_v2.ep_reports__payment_methods(m text, q jsonb, b jsonb, t text)
returns jsonb language plpgsql as $$
declare r record;
begin
  perform la_obra_v2.method(m, 'GET');
  perform la_obra_v2.report_auth(t);
  select * into r from la_obra_v2.report_range(q);
  return la_obra_v2.ok(200, 'Reporte', jsonb_build_object('from', r.o_from, 'to', r.o_to, 'data', (
    select coalesce(jsonb_agg(jsonb_build_object('method_id', id::float8, 'name', name, 'amount', amount::float8, 'orders', orders::float8,
             'commission', commission::float8) order by amount desc, id), '[]') from (
      select pm.id, pm.name, sum(pay.amount) amount, count(distinct pay.order_id) orders, coalesce(sum(pay.commission_amount), 0) commission
        from la_obra_v2.payment_lines pay join la_obra_v2.orders o on o.id = pay.order_id join la_obra_v2.payment_methods pm on pm.id = pay.payment_method_id
       where o.order_status = 'confirmed' and o.payment_status = 'paid' and pay.paid_at >= r.o_from and pay.paid_at < r.o_to + 1
       group by pm.id, pm.name) s)));
end $$;

-- (por método: payment_lines)
create or replace function la_obra_v2.ep_reports__summary(m text, q jsonb, b jsonb, t text)
returns jsonb language plpgsql as $$
declare v_from date; v_to date; tt record; cs record; v_purch numeric; v_exp numeric; v_waste numeric; canc record; v_sales numeric; v_cos numeric;
        v_methods jsonb; v_cash_sales numeric := 0; v_cash_purch numeric; v_fees numeric;
begin
  perform la_obra_v2.method(m, 'GET');
  perform la_obra_v2.auth(t, true);
  v_from := la_obra_v2.dateval(coalesce(q -> 'from', to_jsonb(to_char(current_date, 'YYYY-MM-DD'))));
  v_to := la_obra_v2.dateval(coalesce(q -> 'to', to_jsonb(to_char(current_date, 'YYYY-MM-DD'))));
  if v_from > v_to then perform la_obra_v2.fail(422, 'La fecha inicial no puede ser mayor que la final'); end if;
  if v_to - v_from > 366 then perform la_obra_v2.fail(422, 'El periodo máximo es de un año'); end if;

  create temporary table if not exists lo_paid(id int primary key) on commit drop;
  truncate lo_paid;
  insert into lo_paid select o.id from la_obra_v2.orders o
   where o.order_status = 'confirmed' and o.payment_status = 'paid' and o.created_at::date between v_from and v_to;

  select count(*) orders, coalesce(sum(o.total), 0) sales into tt from la_obra_v2.orders o join lo_paid p on p.id = o.id;
  select coalesce(sum(oi.quantity * oi.standard_unit_cost), 0) cost, count(*) filter (where oi.standard_unit_cost is null) no_cost
    into cs from la_obra_v2.order_items oi join lo_paid p on p.id = oi.order_id;
  select coalesce(sum(total), 0) into v_purch from la_obra_v2.purchases where purchase_date between v_from and v_to;
  select coalesce(sum(amount), 0) into v_exp from la_obra_v2.expenses where status = 'active' and created_at::date between v_from and v_to;
  select coalesce(sum(estimated_total_cost), 0) into v_waste from la_obra_v2.waste_records where waste_date between v_from and v_to;
  select count(*) n, coalesce(sum(total), 0) tot into canc from la_obra_v2.orders o where o.order_status = 'cancelled' and o.created_at::date between v_from and v_to;
  v_sales := tt.sales; v_cos := cs.cost;

  select coalesce(sum(pay.commission_amount), 0) into v_fees from la_obra_v2.payment_lines pay join lo_paid p on p.id = pay.order_id;
  select coalesce(jsonb_agg(jsonb_build_object('name', name, 'orders', orders::float8, 'amount', amount::float8, 'commission', commission::float8) order by amount desc, id), '[]') into v_methods from (
    select pm.id, pm.name, count(distinct pay.order_id) orders, sum(pay.amount) amount, coalesce(sum(pay.commission_amount), 0) commission
      from la_obra_v2.payment_lines pay join lo_paid p on p.id = pay.order_id join la_obra_v2.payment_methods pm on pm.id = pay.payment_method_id
     group by pm.id, pm.name) s;
  select coalesce((select (x ->> 'amount')::numeric from jsonb_array_elements(v_methods) x where lower(btrim(x ->> 'name')) = 'efectivo' limit 1), 0) into v_cash_sales;
  select coalesce(sum(p.total), 0) into v_cash_purch from la_obra_v2.purchases p join la_obra_v2.payment_methods pm on pm.id = p.payment_method_id
   where lower(pm.name) = 'efectivo' and p.purchase_date between v_from and v_to;

  return la_obra_v2.ok(200, 'Reporte generado', jsonb_build_object('report', jsonb_build_object(
    'from', v_from, 'to', v_to,
    'totals', jsonb_build_object('sales', round(v_sales, 2)::float8, 'orders', tt.orders,
      'average_ticket', case when tt.orders > 0 then round(v_sales / tt.orders, 2)::float8 else 0 end,
      'cost_of_sales', round(v_cos, 2)::float8, 'gross_profit', round(v_sales - v_cos, 2)::float8,
      'gross_margin', case when v_sales > 0 then round((v_sales - v_cos) / v_sales * 100, 1)::float8 else null end,
      'lines_without_cost', cs.no_cost, 'purchases', round(v_purch, 2)::float8, 'expenses', round(v_exp, 2)::float8,
      'waste', round(v_waste, 2)::float8, 'cancelled_orders', canc.n, 'cancelled_amount', round(canc.tot, 2)::float8,
      -- Comisiones de la terminal (tarjeta): lo que se queda el banco de las ventas cobradas
      'card_fees', round(v_fees, 2)::float8, 'net_sales', round(v_sales - v_fees, 2)::float8,
      'profit_after_fees', round(v_sales - v_cos - v_fees, 2)::float8),
    'daily', (select coalesce(jsonb_agg(jsonb_build_object('day', day, 'orders', orders::float8, 'sales', sales::float8) order by day), '[]') from (
        select o.created_at::date as day, count(*) orders, sum(o.total) sales from la_obra_v2.orders o join lo_paid p on p.id = o.id group by o.created_at::date) s),
    'products', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'quantity', quantity::float8, 'revenue', revenue::float8, 'cost', cost::float8) order by revenue desc, id), '[]') from (
        select pr.id, pr.name, sum(oi.quantity) quantity, sum(oi.subtotal) revenue, sum(oi.quantity * coalesce(oi.standard_unit_cost, 0)) cost
          from la_obra_v2.order_items oi join lo_paid p on p.id = oi.order_id join la_obra_v2.products pr on pr.id = oi.product_id group by pr.id, pr.name) s),
    'categories', (select coalesce(jsonb_agg(jsonb_build_object('name', name, 'quantity', quantity::float8, 'revenue', revenue::float8) order by revenue desc, id), '[]') from (
        select c.id, c.name, sum(oi.quantity) quantity, sum(oi.subtotal) revenue
          from la_obra_v2.order_items oi join lo_paid p on p.id = oi.order_id join la_obra_v2.products pr on pr.id = oi.product_id
          join la_obra_v2.categories c on c.id = pr.category_id group by c.id, c.name) s),
    'payment_methods', v_methods,
    'cash_cut', jsonb_build_object('cash_sales', round(v_cash_sales, 2)::float8, 'cash_purchases', round(v_cash_purch, 2)::float8,
      'expenses', round(v_exp, 2)::float8, 'expected_cash', round(v_cash_sales - v_cash_purch - v_exp, 2)::float8))));
end $$;

-- ---------- Permisos ----------
revoke all on all tables in schema la_obra_v2 from public;
revoke all on all functions in schema la_obra_v2 from public;
revoke all on all sequences in schema la_obra_v2 from public;
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on all tables in schema la_obra_v2 from anon, authenticated';
    execute 'revoke all on all functions in schema la_obra_v2 from anon, authenticated';
    execute 'revoke all on all sequences in schema la_obra_v2 from anon, authenticated';
  end if;
end $$;
notify pgrst, 'reload schema';

select 'Orden del punto de venta, salsas combinadas y cobro de diferencias listos' as resultado;
