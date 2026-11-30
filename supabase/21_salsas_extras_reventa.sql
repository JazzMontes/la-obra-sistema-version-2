-- =====================================================================
-- La Obra v2 · 21 · Salsas, cargos extra y diferencia de reventa
-- Se puede volver a correr: no borra datos (solo agrega columnas y actualiza funciones).
--
--  1. Cargos extra en la cuenta (no por producto): orders.extras = [{"concept": "Envío", "amount": 20}]
--     El total del pedido = productos + cargos extra.
--  2. Salsa por pieza en los productos que la llevan (Macizas, Hotdog 3/4, Inge, Boneless):
--     order_items.sauces = [{"sauce": "bbq", "quantity": 2}, {"sauce": "sin", "quantity": 1}]
--     Salsas: bbq = BBQ · bufalo = Búfalo · mango = Mango habanero · sin = Sin salsa
--  3. Recetas según la salsa: product_components.sauce (null = siempre; 'bbq' = solo con BBQ, …)
--     Al entregar, se descuenta del inventario lo de la salsa que se eligió en cada pieza.
--  4. Corte de caja: cuánto de lo que entró por productos de reventa es diferencia (ganancia)
--     y cuánto repone lo que costaron.
-- =====================================================================

-- ---------- Columnas nuevas (todas opcionales: lo que ya existe queda igual) ----------
alter table la_obra_v2.orders add column if not exists extras jsonb null;
alter table la_obra_v2.order_items add column if not exists sauces jsonb null;
alter table la_obra_v2.product_components add column if not exists sauce text null;
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'product_components_sauce_check') then
    alter table la_obra_v2.product_components add constraint product_components_sauce_check
      check (sauce is null or sauce in ('bbq','bufalo','mango','sin'));
  end if;
  -- Solo la primera vez: se marcan los productos del menú que llevan salsa a elegir
  if not exists (select 1 from information_schema.columns
                  where table_schema = 'la_obra_v2' and table_name = 'products' and column_name = 'uses_sauce') then
    alter table la_obra_v2.products add column uses_sauce boolean null default false;
    update la_obra_v2.products set uses_sauce = true
     where name ~* '(maciza|boneless|3\s*/\s*4|\minge\M)' or description ~* 'salsa a elegir';
  end if;
end $$;

-- ---------- Salsas ----------
create or replace function la_obra_v2.sauce_keys()
returns text[] language sql immutable as $$ select array['bbq','bufalo','mango','sin']; $$;

create or replace function la_obra_v2.sauce_name(k text)
returns text language sql immutable as $$
  select case k when 'bbq' then 'BBQ' when 'bufalo' then 'Búfalo' when 'mango' then 'Mango habanero' when 'sin' then 'Sin salsa' else k end;
$$;

-- "2 BBQ · 1 Sin salsa"
create or replace function la_obra_v2.sauces_text(p jsonb)
returns text language sql immutable as $$
  select coalesce(string_agg((x ->> 'quantity') || ' ' || la_obra_v2.sauce_name(x ->> 'sauce'), ' · ' order by n), '')
    from jsonb_array_elements(case when jsonb_typeof(p) = 'array' then p else '[]'::jsonb end) with ordinality a(x, n);
$$;

-- Guarda la salsa de cada pieza que viene en items[] (llave "sauces"). Un producto sin esa llave conserva la que tenía.
-- Solo aplica a productos que llevan salsa; junta repetidas y recorta a la cantidad del producto.
create or replace function la_obra_v2.order_apply_sauces(p_order int, p_items jsonb)
returns void language plpgsql as $$
declare r record; it jsonb; s jsonb; v_list jsonb; v_has boolean; v_key text; v_q int; v_left int; v_out jsonb; e record;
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
          if jsonb_typeof(it -> 'sauces') = 'array' then
            for s in select x from jsonb_array_elements(it -> 'sauces') a(x) loop
              continue when jsonb_typeof(s) <> 'object';
              v_key := lower(btrim(coalesce(s ->> 'sauce', '')));
              v_q := case when coalesce(la_obra_v2.jtext(s -> 'quantity'), '') ~ '^\s*\d{1,4}\s*$' then btrim(la_obra_v2.jtext(s -> 'quantity'))::int else 1 end;
              if v_key = any(la_obra_v2.sauce_keys()) and v_q > 0 then
                v_list := v_list || jsonb_build_array(jsonb_build_object('sauce', v_key, 'quantity', v_q));
              end if;
            end loop;
          end if;
        end if;
      end loop;
    end if;
    if not v_has then v_list := coalesce(r.sauces, '[]'::jsonb); end if;
    if not r.uses_sauce then v_list := '[]'::jsonb; end if;

    v_out := '[]'::jsonb; v_left := r.quantity;
    for e in
      select x ->> 'sauce' as sauce, sum((x ->> 'quantity')::int) as q
        from jsonb_array_elements(v_list) with ordinality a(x, ord)
       group by x ->> 'sauce' order by array_position(la_obra_v2.sauce_keys(), x ->> 'sauce')
    loop
      exit when v_left <= 0;
      v_q := least(e.q, v_left);
      v_left := v_left - v_q;
      v_out := v_out || jsonb_build_array(jsonb_build_object('sauce', e.sauce, 'quantity', v_q));
    end loop;
    update la_obra_v2.order_items set sauces = nullif(v_out, '[]'::jsonb)
     where id = r.id and sauces is distinct from nullif(v_out, '[]'::jsonb);
  end loop;
end $$;

-- ---------- Cargos extra ----------
-- Valida la lista que manda la app: [{concept, amount}] → lista limpia (o null si no hay)
create or replace function la_obra_v2.extras_clean(v jsonb)
returns jsonb language plpgsql as $$
declare x jsonb; v_c text; v_out jsonb := '[]'::jsonb;
begin
  if v is null or jsonb_typeof(v) = 'null' then return null; end if;
  if jsonb_typeof(v) <> 'array' then perform la_obra_v2.fail(422, 'Cargos extra inválidos'); end if;
  if jsonb_array_length(v) > 15 then perform la_obra_v2.fail(422, 'Son demasiados cargos extra (máximo 15)'); end if;
  for x in select e from jsonb_array_elements(v) a(e) loop
    if jsonb_typeof(x) <> 'object' then perform la_obra_v2.fail(422, 'Cargo extra inválido'); end if;
    v_c := left(btrim(regexp_replace(coalesce(la_obra_v2.jtext(x -> 'concept'), ''), '\s+', ' ', 'g')), 80);
    if v_c = '' then perform la_obra_v2.fail(422, 'Escribe qué es cada cargo extra'); end if;
    if not la_obra_v2.is_num(x -> 'amount') or la_obra_v2.num(x -> 'amount') <= 0 or la_obra_v2.num(x -> 'amount') > 99999 then
      perform la_obra_v2.fail(422, 'Indica cuánto se cobra de "' || v_c || '"');
    end if;
    v_out := v_out || jsonb_build_array(jsonb_build_object('concept', v_c, 'amount', round(la_obra_v2.num(x -> 'amount'), 2)));
  end loop;
  return nullif(v_out, '[]'::jsonb);
end $$;

create or replace function la_obra_v2.extras_total(v jsonb)
returns numeric language sql immutable as $$
  select coalesce(round(sum((x ->> 'amount')::numeric), 2), 0)
    from jsonb_array_elements(case when jsonb_typeof(v) = 'array' then v else '[]'::jsonb end) a(x);
$$;

-- "Envío $20.00 · Desechables $5.00"
create or replace function la_obra_v2.extras_text(v jsonb)
returns text language sql immutable as $$
  select coalesce(string_agg((x ->> 'concept') || ' ' || la_obra_v2.fmt_money((x ->> 'amount')::numeric), ' · ' order by n), '')
    from jsonb_array_elements(case when jsonb_typeof(v) = 'array' then v else '[]'::jsonb end) with ordinality a(x, n);
$$;

-- El total siempre es productos + cargos extra
create or replace function la_obra_v2.order_recalc(p_order int)
returns void language sql as $$
  update la_obra_v2.orders set total = round((select coalesce(sum(subtotal), 0) from la_obra_v2.order_items where order_id = p_order)
                                             + la_obra_v2.extras_total(extras), 2)
   where id = p_order;
$$;

-- ---------- Costo y receta según la salsa ----------
-- p_sauce: 'bbq' / 'bufalo' / 'mango' / 'sin' = lo que lleva con esa salsa.
--          null = promedio entre las salsas que tienen ingredientes propios (para el catálogo y piezas sin salsa elegida).
create or replace function la_obra_v2.product_cost_sauce(p_id int, p_mode text, p_sauce text)
returns jsonb language plpgsql stable as $$
declare pr record; c record; v_total numeric := 0; v_missing jsonb := '[]'; v_detail jsonb := '[]'; v_cost numeric; v_prep jsonb;
        v_name text; v_n int := 0; v_complete boolean; v_profit numeric; v_ns int; v_w numeric;
begin
  select id, name, price into pr from la_obra_v2.products where id = p_id;
  if pr.id is null then return null; end if;
  select count(distinct pc.sauce) into v_ns from la_obra_v2.product_components pc
   where pc.product_id = p_id and pc.delivery_mode in ('always', p_mode) and pc.sauce is not null;
  for c in select pc.*, i.name as input_name, i.unit as input_unit, p2.name as preparation_name
             from la_obra_v2.product_components pc
             left join la_obra_v2.inputs i on i.id = pc.input_id
             left join la_obra_v2.preparations p2 on p2.id = pc.preparation_id
            where pc.product_id = p_id and pc.delivery_mode in ('always', p_mode)
              and (pc.sauce is null or p_sauce is null or pc.sauce = p_sauce)
            order by pc.id loop
    v_n := v_n + 1;
    v_prep := null;
    v_w := case when c.sauce is null or p_sauce is not null then 1 else 1.0 / greatest(v_ns, 1) end;
    if c.input_id is not null then
      v_cost := la_obra_v2.input_cost(c.input_id); v_name := c.input_name;
    else
      v_prep := la_obra_v2.preparation_cost(c.preparation_id);
      v_cost := (v_prep ->> 'unit_cost')::numeric; v_name := c.preparation_name;
    end if;
    if v_cost is null then v_missing := v_missing || to_jsonb(v_name); else v_total := v_total + c.quantity * v_cost * v_w; end if;
    v_detail := v_detail || jsonb_build_object(
      'name', v_name || case when c.sauce is not null then ' (con ' || la_obra_v2.sauce_name(c.sauce) || ')' else '' end,
      'type', case when c.input_id is not null then 'input' else 'preparation' end,
      'quantity', c.quantity, 'unit', case when c.input_id is not null then c.input_unit else coalesce(v_prep ->> 'yield_unit', '') end,
      'unit_cost', v_cost, 'cost', case when v_cost is null then null else v_cost * c.quantity * v_w end,
      'estimated', c.is_estimated, 'delivery_mode', c.delivery_mode, 'sauce', c.sauce);
  end loop;
  v_complete := jsonb_array_length(v_missing) = 0 and v_n > 0;
  v_profit := case when v_complete then pr.price - v_total else null end;
  return jsonb_build_object('product_id', pr.id, 'name', pr.name, 'delivery_mode', p_mode, 'sale_price', pr.price, 'sauce', p_sauce,
    'standard_cost', case when v_complete then round(v_total, 4) else null end,
    'gross_profit', case when v_profit is null then null else round(v_profit, 4) end,
    'gross_margin', case when v_profit is null or pr.price = 0 then null else round(v_profit / pr.price * 100, 2) end,
    'missing_prices', v_missing, 'components', v_detail, 'complete', v_complete);
end $$;

-- Igual que antes (mismos campos) + uses_sauce, type y, si lleva salsa, el costo con cada una (by_sauce)
create or replace function la_obra_v2.product_cost(p_id int, p_mode text default 'local')
returns jsonb language plpgsql stable as $$
declare r jsonb; pr record; v_by jsonb := '[]'; k text; x jsonb;
begin
  r := la_obra_v2.product_cost_sauce(p_id, p_mode, null);
  if r is null then return null; end if;
  select coalesce(uses_sauce, false) as uses_sauce, type into pr from la_obra_v2.products where id = p_id;
  if pr.uses_sauce or exists(select 1 from la_obra_v2.product_components where product_id = p_id and sauce is not null) then
    foreach k in array la_obra_v2.sauce_keys() loop
      x := la_obra_v2.product_cost_sauce(p_id, p_mode, k);
      v_by := v_by || jsonb_build_object('sauce', k, 'name', la_obra_v2.sauce_name(k), 'standard_cost', x -> 'standard_cost', 'complete', x -> 'complete');
    end loop;
  end if;
  return r || jsonb_build_object('uses_sauce', pr.uses_sauce, 'type', pr.type, 'by_sauce', v_by);
end $$;

-- Insumos por unidad de producto (receta + preparaciones), según modalidad y salsa (null = promedio, igual que el costo)
create or replace function la_obra_v2.inv_product_parts_sauce(p_product int, p_mode text, p_sauce text)
returns table(input_id int, qty numeric) language sql stable as $$
  with ns as (
    select greatest(count(distinct pc.sauce), 1) as n from la_obra_v2.product_components pc
     where pc.product_id = p_product and pc.delivery_mode in ('always', p_mode) and pc.sauce is not null
  ), comps as (
    select pc.*, case when pc.sauce is null or p_sauce is not null then 1 else 1.0 / ns.n end as w
      from la_obra_v2.product_components pc cross join ns
     where pc.product_id = p_product and pc.delivery_mode in ('always', p_mode)
       and (pc.sauce is null or p_sauce is null or pc.sauce = p_sauce)
  )
  select x.input_id, sum(x.qty) from (
    select c.input_id, c.quantity * c.w as qty from comps c where c.input_id is not null
    union all
    select pi.input_id, pi.quantity / pr.yield_quantity * c.quantity * c.w
      from comps c
      join la_obra_v2.preparations pr on pr.id = c.preparation_id and pr.yield_quantity > 0
      join la_obra_v2.preparation_inputs pi on pi.preparation_id = pr.id
     where c.input_id is null
  ) x group by x.input_id;
$$;

create or replace function la_obra_v2.inv_product_parts(p_product int, p_mode text default 'local')
returns table(input_id int, qty numeric) language sql stable as $$
  select * from la_obra_v2.inv_product_parts_sauce(p_product, p_mode, null);
$$;

-- Al entregar: cada pieza descuenta lo de su salsa; las piezas sin salsa elegida, el promedio
create or replace function la_obra_v2.inv_consume_order(p_order int, p_user int)
returns void language plpgsql as $$
declare o record; r record; v_mode text;
begin
  select id, delivery_mode into o from la_obra_v2.orders where id = p_order;
  if o.id is null then return; end if;
  if exists(select 1 from la_obra_v2.inventory_movements where reference_type = 'order' and reference_id = p_order and movement_type = 'sale') then return; end if;
  v_mode := coalesce(nullif(o.delivery_mode, ''), 'local');
  for r in
    with pieces as (
      select oi.product_id, (s ->> 'sauce') as sauce, (s ->> 'quantity')::int as q
        from la_obra_v2.order_items oi cross join lateral jsonb_array_elements(coalesce(oi.sauces, '[]'::jsonb)) a(s)
       where oi.order_id = p_order
      union all
      select oi.product_id, null, oi.quantity - coalesce((select sum((s ->> 'quantity')::int) from jsonb_array_elements(coalesce(oi.sauces, '[]'::jsonb)) a(s)), 0)
        from la_obra_v2.order_items oi where oi.order_id = p_order
    )
    select pp.input_id, sum(pp.qty * pc.q) as qty
      from pieces pc cross join lateral la_obra_v2.inv_product_parts_sauce(pc.product_id, v_mode, pc.sauce) pp
     where pc.q > 0
     group by pp.input_id order by pp.input_id
  loop
    perform la_obra_v2.inv_record(r.input_id, 'sale', -r.qty, la_obra_v2.input_cost(r.input_id), 'order', p_order, null, p_user);
  end loop;
end $$;

-- Costo estándar por pieza de una línea del pedido, según las salsas elegidas
create or replace function la_obra_v2.order_line_cost(p_product int, p_mode text, p_sauces jsonb, p_qty int)
returns numeric language plpgsql stable as $$
declare s jsonb; v_sum numeric := 0; v_left int := p_qty; v_c numeric;
begin
  if coalesce(p_qty, 0) <= 0 then return null; end if;
  for s in select x from jsonb_array_elements(case when jsonb_typeof(p_sauces) = 'array' then p_sauces else '[]'::jsonb end) a(x) loop
    v_c := (la_obra_v2.product_cost_sauce(p_product, p_mode, s ->> 'sauce') ->> 'standard_cost')::numeric;
    if v_c is null then return null; end if;
    v_sum := v_sum + v_c * (s ->> 'quantity')::int;
    v_left := v_left - (s ->> 'quantity')::int;
  end loop;
  if v_left > 0 then
    v_c := (la_obra_v2.product_cost_sauce(p_product, p_mode, null) ->> 'standard_cost')::numeric;
    if v_c is null then return null; end if;
    v_sum := v_sum + v_c * v_left;
  end if;
  return round(v_sum / p_qty, 4);
end $$;

-- ---------- Productos: dicen si llevan salsa ----------
create or replace function la_obra_v2.product_json(p_id int)
returns jsonb language sql stable as $$
  select jsonb_build_object('id', p.id, 'name', p.name, 'description', p.description,
    'category', jsonb_build_object('id', c.id, 'name', c.name), 'type', p.type, 'price', p.price::float8,
    'is_available', p.is_available, 'status', p.status, 'image_path', p.image_path, 'uses_sauce', coalesce(p.uses_sauce, false))
  from la_obra_v2.products p join la_obra_v2.categories c on c.id = p.category_id where p.id = p_id;
$$;

-- Receta: ahora también "uses_sauce" del producto y "sauce" en cada componente
create or replace function la_obra_v2.ep_products__components(m text, q jsonb, b jsonb, t text)
returns jsonb language plpgsql as $$
declare v_id int;
begin
  perform la_obra_v2.method(m, 'GET');
  perform la_obra_v2.auth(t);
  v_id := la_obra_v2.positive_id(q -> 'product_id');
  if not exists(select 1 from la_obra_v2.products where id = v_id) then perform la_obra_v2.fail(404, 'Producto no encontrado'); end if;
  return la_obra_v2.ok(200, 'Composición consultada', jsonb_build_object(
    'uses_sauce', (select coalesce(uses_sauce, false) from la_obra_v2.products where id = v_id),
    'sauces', (select jsonb_agg(jsonb_build_object('key', k, 'name', la_obra_v2.sauce_name(k))) from unnest(la_obra_v2.sauce_keys()) k),
    'components', (select coalesce(jsonb_agg(to_jsonb(pc) order by pc.id), '[]') from la_obra_v2.product_components pc where pc.product_id = v_id)));
end $$;

create or replace function la_obra_v2.ep_products__save_components(m text, q jsonb, b jsonb, t text)
returns jsonb language plpgsql as $$
declare v_id int; it jsonb; v_in boolean; v_pr boolean; v_mode text; v_sid int; v_n bigint; v_qty numeric; v_uid int; v_uqty numeric;
        v_sauce text; v_uses boolean;
begin
  perform la_obra_v2.method(m, 'PUT');
  perform la_obra_v2.auth(t, true);
  b := la_obra_v2.body(b);
  v_id := la_obra_v2.positive_id(b -> 'product_id');
  if not exists(select 1 from la_obra_v2.products where id = v_id) then perform la_obra_v2.fail(404, 'Producto no encontrado'); end if;
  if (b -> 'components') is null or jsonb_typeof(b -> 'components') not in ('array','object') then perform la_obra_v2.fail(422, 'Componentes inválidos'); end if;
  if jsonb_typeof(b -> 'components') = 'object' then b := jsonb_set(b, '{components}', (select coalesce(jsonb_agg(v), '[]') from jsonb_each(b -> 'components') e(k, v))); end if;
  -- ¿Lleva salsa a elegir? (si no viene, se conserva)
  select coalesce(uses_sauce, false) into v_uses from la_obra_v2.products where id = v_id;
  if b ? 'uses_sauce' then v_uses := coalesce(la_obra_v2.to_bool(b -> 'uses_sauce'), v_uses); end if;
  for it in select * from jsonb_array_elements(b -> 'components') loop
    if jsonb_typeof(it) <> 'object' then perform la_obra_v2.fail(422, 'Componente inválido'); end if;
    v_in := la_obra_v2.not_empty(it -> 'input_id'); v_pr := la_obra_v2.not_empty(it -> 'preparation_id');
    v_mode := coalesce(la_obra_v2.jtext(it -> 'delivery_mode'), 'always');
    if v_in = v_pr or not la_obra_v2.is_num(it -> 'quantity') or la_obra_v2.num(it -> 'quantity') <= 0 or v_mode not in ('always','local','takeaway') then
      perform la_obra_v2.fail(422, 'Componente inválido');
    end if;
    v_sauce := nullif(lower(btrim(coalesce(la_obra_v2.jtext(it -> 'sauce'), ''))), '');
    if v_sauce is not null and not (v_sauce = any(la_obra_v2.sauce_keys())) then perform la_obra_v2.fail(422, 'Salsa inválida'); end if;
    v_sid := la_obra_v2.positive_id(case when v_in then it -> 'input_id' else it -> 'preparation_id' end);
    if (v_in and not exists(select 1 from la_obra_v2.inputs where id = v_sid)) or (v_pr and not exists(select 1 from la_obra_v2.preparations where id = v_sid)) then
      perform la_obra_v2.fail(422, 'Componente inexistente');
    end if;
    if v_in then perform la_obra_v2.item_quantity(v_sid, it);
    elsif la_obra_v2.not_empty(it -> 'unit_id') then perform la_obra_v2.fail(422, 'Las preparaciones se capturan en su unidad de rendimiento');
    end if;
  end loop;
  delete from la_obra_v2.product_components where product_id = v_id;
  for it, v_n in select c, n from jsonb_array_elements(b -> 'components') with ordinality x(c, n) order by n loop
    v_in := la_obra_v2.not_empty(it -> 'input_id');
    if v_in then
      select o_qty, o_unit_id, o_unit_qty into v_qty, v_uid, v_uqty from la_obra_v2.item_quantity(la_obra_v2.num(it -> 'input_id')::int, it);
    else
      v_qty := round(la_obra_v2.num(it -> 'quantity'), 3); v_uid := null; v_uqty := null;
    end if;
    -- Si el producto no lleva salsa, todo es "siempre"
    v_sauce := case when v_uses then nullif(lower(btrim(coalesce(la_obra_v2.jtext(it -> 'sauce'), ''))), '') end;
    insert into la_obra_v2.product_components(product_id, input_id, preparation_id, quantity, is_estimated, delivery_mode, unit_id, unit_quantity, sauce)
    values (v_id,
            case when v_in then la_obra_v2.num(it -> 'input_id')::int end,
            case when la_obra_v2.not_empty(it -> 'preparation_id') then la_obra_v2.num(it -> 'preparation_id')::int end,
            v_qty,
            la_obra_v2.not_empty(it -> 'is_estimated'),
            coalesce(la_obra_v2.jtext(it -> 'delivery_mode'), 'always'),
            v_uid, v_uqty, v_sauce);
  end loop;
  update la_obra_v2.products set uses_sauce = v_uses where id = v_id and uses_sauce is distinct from v_uses;
  return la_obra_v2.ok(200, 'Composición guardada');
end $$;

-- ---------- Pedidos ----------
create or replace function la_obra_v2.order_items_json(p_order int)
returns jsonb language sql stable as $$
  select coalesce(jsonb_agg(jsonb_build_object('product_id', oi.product_id, 'name', p.name, 'quantity', oi.quantity,
    'unit_price', oi.unit_price::float8, 'subtotal', oi.subtotal::float8,
    'notes', coalesce(oi.notes, '[]'::jsonb), 'sauces', coalesce(oi.sauces, '[]'::jsonb),
    'uses_sauce', coalesce(p.uses_sauce, false), 'type', p.type) order by oi.id), '[]')
  from la_obra_v2.order_items oi join la_obra_v2.products p on p.id = oi.product_id where oi.order_id = p_order;
$$;

-- Foto del pedido para comparar antes / después (ahora con cargos extra)
create or replace function la_obra_v2.order_snapshot(p_order int)
returns jsonb language sql stable as $$
  select jsonb_build_object('total', o.total::float8, 'delivery_mode', o.delivery_mode, 'customer_name', o.customer_name,
    'payment_status', o.payment_status, 'items', la_obra_v2.order_items_json(o.id), 'extras', coalesce(o.extras, '[]'::jsonb),
    'payment', (select jsonb_build_object('payment_method_id', p.payment_method_id, 'payment_method', pm.name, 'amount', p.amount::float8,
                  'cash_received', p.cash_received::float8, 'change_amount', p.change_amount::float8)
                  from la_obra_v2.payments p join la_obra_v2.payment_methods pm on pm.id = p.payment_method_id where p.order_id = o.id))
  from la_obra_v2.orders o where o.id = p_order;
$$;

-- (de 14_correo_notas_preferencias.sql, con cargos extra y salsas)
create or replace function la_obra_v2.ep_orders__checkout(m text, q jsonb, b jsonb, t text)
returns jsonb language plpgsql as $$
declare u la_obra_v2.users; v_mode text; v_customer text; it jsonb; v_pid int; v_q int; v_lines jsonb := '{}'; k text;
        pr record; v_payment jsonb; pm record; v_deliver boolean; v_order int; v_total numeric := 0; v_sub numeric;
        v_cash numeric; v_change numeric; v_cash_j jsonb; v_fee numeric; v_extras jsonb;
begin
  perform la_obra_v2.method(m, 'POST');
  u := la_obra_v2.auth(t);
  b := la_obra_v2.body(b);
  v_mode := coalesce(la_obra_v2.jtext(b -> 'delivery_mode'), 'local');
  if (b -> 'delivery_mode') is not null and jsonb_typeof(b -> 'delivery_mode') = 'null' then v_mode := 'local'; end if;
  if v_mode not in ('local','takeaway') then perform la_obra_v2.fail(422, 'Modalidad inválida'); end if;
  v_customer := la_obra_v2.jstr(b -> 'customer_name');
  if char_length(v_customer) > 80 then perform la_obra_v2.fail(422, 'Nombre del cliente demasiado largo'); end if;
  if jsonb_typeof(b -> 'items') is distinct from 'array' or jsonb_array_length(b -> 'items') = 0 then perform la_obra_v2.fail(422, 'Agrega al menos un producto'); end if;
  for it in select * from jsonb_array_elements(b -> 'items') loop
    v_pid := la_obra_v2.positive_id(it -> 'product_id');
    if not la_obra_v2.is_int(it -> 'quantity') or la_obra_v2.num(it -> 'quantity') <= 0 or la_obra_v2.num(it -> 'quantity') > 999 then
      perform la_obra_v2.fail(422, 'Cantidad inválida');
    end if;
    v_q := la_obra_v2.num(it -> 'quantity');
    v_lines := jsonb_set(v_lines, array[v_pid::text], to_jsonb(coalesce((v_lines ->> v_pid::text)::int, 0) + v_q));
  end loop;
  for k in select key from jsonb_each(v_lines) loop
    select id, name, price, status, is_available into pr from la_obra_v2.products where id = k::int;
    if pr.id is null then perform la_obra_v2.fail(404, 'Producto no encontrado'); end if;
    if pr.status <> 'active' or not pr.is_available then perform la_obra_v2.fail(409, pr.name || ' no está disponible'); end if;
  end loop;
  v_payment := b -> 'payment';
  if v_payment is not null and jsonb_typeof(v_payment) <> 'null' then
    select id, name into pm from la_obra_v2.payment_methods where id = la_obra_v2.positive_id(v_payment -> 'payment_method_id') and status = 'active';
    if pm.id is null then perform la_obra_v2.fail(404, 'Método de pago no encontrado o inactivo'); end if;
  else
    v_payment := null;
  end if;
  v_deliver := la_obra_v2.not_empty(b -> 'deliver_now');
  -- Cargos extra de la cuenta (no son de un producto)
  v_extras := la_obra_v2.extras_clean(b -> 'extras');

  insert into la_obra_v2.orders(user_id, order_status, payment_status, delivery_status, delivery_mode, customer_name, total)
  values (u.id, 'open', 'pending', 'pending', v_mode, nullif(v_customer, ''), 0) returning id into v_order;
  -- En el orden en que llegaron los productos
  for k, v_q in select e.key, e.value::int from jsonb_each_text(v_lines) e
                 order by (select min(n) from jsonb_array_elements(b -> 'items') with ordinality a(x, n) where la_obra_v2.jtext(x -> 'product_id')::int = e.key::int) loop
    select price into pr from la_obra_v2.products where id = k::int;
    v_sub := round(pr.price * v_q, 2);
    v_total := v_total + v_sub;
    insert into la_obra_v2.order_items(order_id, product_id, quantity, unit_price, subtotal, standard_unit_cost)
    values (v_order, k::int, v_q, pr.price, v_sub, (la_obra_v2.product_cost(k::int, v_mode) ->> 'standard_cost')::numeric);
  end loop;
  v_total := round(v_total + la_obra_v2.extras_total(v_extras), 2);
  -- Preferencias por pieza ("1 sin tomate"): ver 14_correo_notas_preferencias.sql
  perform la_obra_v2.order_apply_notes(v_order, b -> 'items');
  -- Salsa de cada pieza (BBQ, Búfalo, Mango habanero o sin salsa) y su costo según la receta de esa salsa
  perform la_obra_v2.order_apply_sauces(v_order, b -> 'items');
  update la_obra_v2.order_items oi set standard_unit_cost = la_obra_v2.order_line_cost(oi.product_id, v_mode, oi.sauces, oi.quantity)
   where oi.order_id = v_order and oi.sauces is not null;
  update la_obra_v2.orders set extras = v_extras, total = v_total, order_status = 'confirmed', confirmed_at = localtimestamp where id = v_order;
  v_change := null;
  if v_payment is not null then
    v_cash := null;
    if lower(btrim(pm.name)) = 'efectivo' then
      v_cash_j := coalesce(nullif(v_payment -> 'cash_received', 'null'::jsonb), to_jsonb(v_total));
      if not la_obra_v2.is_num(v_cash_j) or la_obra_v2.num(v_cash_j) < v_total then
        perform la_obra_v2.fail(422, 'El efectivo recibido debe cubrir el total ($' || to_char(v_total, 'FM999,999,990.00') || ')');
      end if;
      v_cash := la_obra_v2.num(v_cash_j);
      v_change := round(v_cash - v_total, 2);
    end if;
    v_fee := la_obra_v2.payment_commission(pm.id, v_total);
    insert into la_obra_v2.payments(order_id, payment_method_id, amount, cash_received, change_amount, commission_amount)
    values (v_order, pm.id, v_total, round(v_cash, 2), v_change, v_fee);
    update la_obra_v2.orders set payment_status = 'paid' where id = v_order;
  end if;
  if v_deliver then
    update la_obra_v2.orders set delivery_status = 'delivered', delivered_at = localtimestamp where id = v_order;
    perform la_obra_v2.inv_consume_order(v_order, u.id);
  end if;
  return la_obra_v2.ok(201, 'Venta registrada', jsonb_build_object('order', jsonb_build_object('id', v_order, 'total', v_total::float8,
    'change_amount', v_change::float8, 'commission_amount', v_fee::float8, 'payment_status', case when v_payment is not null then 'paid' else 'pending' end,
    'delivery_status', case when v_deliver then 'delivered' else 'pending' end)));
end $$;

-- (de 12_editar_pedidos.sql)

-- (de 14_correo_notas_preferencias.sql, con cargos extra y salsas)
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
      parts := parts || ('Se quitó el cobro: se regresaron ' || la_obra_v2.fmt_money((adj ->> 'amount')::numeric) || ' al cliente (' || v_m || '); queda por cobrar');
    end if;
  end if;
  if cardinality(parts) = 0 then return null; end if;
  return array_to_string(parts, ' · ');
end $$;

-- (de 12_editar_pedidos.sql)

-- (de 14_correo_notas_preferencias.sql, con cargos extra y salsas)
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

  -- Cobro. Se cuadra contra lo que ya se había cobrado:
  --   · mismo método y el total bajó  → se regresa la diferencia al cliente
  --   · mismo método y el total subió → se cobra la diferencia (en efectivo: con cuánto pagó y su cambio)
  --   · otro método                   → se regresa el cobro anterior y se cobra el nuevo total completo
  --   · antes por cobrar              → se cobra el total completo
  --   · payment = null                → se quita el cobro y se regresa lo cobrado
  -- En payments siempre queda amount = nuevo total y, en efectivo, cash_received − change_amount = amount.
  v_has_pay := b ? 'payment';
  v_pay := b -> 'payment';
  select p.id, p.payment_method_id, p.amount, p.cash_received, p.change_amount, pm2.name into cur
    from la_obra_v2.payments p join la_obra_v2.payment_methods pm2 on pm2.id = p.payment_method_id where p.order_id = v_id;
  if v_has_pay and (v_pay is null or jsonb_typeof(v_pay) = 'null') then
    if cur.id is not null then
      v_adj := jsonb_build_object('type', 'removed', 'amount', cur.amount, 'method', cur.name);
      delete from la_obra_v2.payments where order_id = v_id;
    end if;
    update la_obra_v2.orders set payment_status = 'pending' where id = v_id;
  elsif v_has_pay or cur.id is not null then
    if v_has_pay then
      if jsonb_typeof(v_pay) <> 'object' then perform la_obra_v2.fail(422, 'Datos de pago inválidos'); end if;
      select id, name, status into pm from la_obra_v2.payment_methods where id = la_obra_v2.positive_id(v_pay -> 'payment_method_id', 'Elige el método de pago');
      if pm.id is null then perform la_obra_v2.fail(404, 'Método de pago no encontrado'); end if;
      -- Un método que ya se desactivó solo se acepta si es el que ya tenía el cobro
      if pm.status <> 'active' and pm.id is distinct from cur.payment_method_id then perform la_obra_v2.fail(409, 'El método de pago está inactivo'); end if;
    else
      v_pay := '{}'::jsonb;
      select id, name, status into pm from la_obra_v2.payment_methods where id = cur.payment_method_id;
    end if;
    v_is_cash := lower(btrim(pm.name)) = 'efectivo';
    v_cash := null; v_change := null;

    if cur.id is not null and pm.id = cur.payment_method_id then
      -- Mismo método: solo se cuadra la diferencia
      v_diff := v_total - cur.amount;
      if v_diff > 0 then
        v_adj := jsonb_build_object('type', 'charge', 'amount', v_diff, 'method', pm.name);
        if v_is_cash then
          v_cash_j := coalesce(nullif(v_pay -> 'difference_received', 'null'::jsonb), to_jsonb(v_diff));
          if not la_obra_v2.is_num(v_cash_j) or la_obra_v2.num(v_cash_j) < v_diff then
            perform la_obra_v2.fail(422, 'Con lo que pagó no alcanza la diferencia (' || la_obra_v2.fmt_money(v_diff) || ')');
          end if;
          v_received := round(la_obra_v2.num(v_cash_j), 2);
          v_change := round(v_received - v_diff, 2);
          v_cash := v_total + v_change;
          v_adj := v_adj || jsonb_build_object('received', v_received, 'change', v_change);
        end if;
      elsif v_diff < 0 then
        v_adj := jsonb_build_object('type', 'refund', 'amount', -v_diff, 'method', pm.name);
        if v_is_cash then v_cash := v_total; v_change := 0; end if;
      else
        v_cash := cur.cash_received; v_change := cur.change_amount;
      end if;
    else
      -- Cobro nuevo (o con otro método): el nuevo total completo
      v_adj := jsonb_build_object('type', case when cur.id is null then 'new' else 'method_change' end, 'amount', v_total, 'method', pm.name);
      if cur.id is not null then v_adj := v_adj || jsonb_build_object('method_before', cur.name, 'refund', cur.amount); end if;
      if v_is_cash then
        v_cash_j := coalesce(nullif(v_pay -> 'cash_received', 'null'::jsonb), to_jsonb(v_total));
        if not la_obra_v2.is_num(v_cash_j) or la_obra_v2.num(v_cash_j) < v_total then
          perform la_obra_v2.fail(422, 'El efectivo recibido debe cubrir el nuevo total (' || la_obra_v2.fmt_money(v_total) || ')');
        end if;
        v_cash := round(la_obra_v2.num(v_cash_j), 2);
        v_change := round(v_cash - v_total, 2);
        v_adj := v_adj || jsonb_build_object('received', v_cash, 'change', v_change);
      end if;
    end if;

    if cur.id is not null then
      update la_obra_v2.payments set payment_method_id = pm.id, amount = v_total, cash_received = v_cash, change_amount = v_change,
             commission_amount = la_obra_v2.payment_commission(pm.id, v_total)
       where id = cur.id;
    else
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
      'change_amount', v_change::float8),
    'edit', jsonb_build_object('summary', v_summary, 'payment_adjustment', v_adj)));
end $$;

-- (de 12_editar_pedidos.sql: ahora incluyen los cargos extra)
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
      'change_amount', p.change_amount::float8, 'items', la_obra_v2.order_items_json(o.id), 'extras', coalesce(o.extras, '[]'::jsonb)) order by o.created_at, o.id), '[]')
    from la_obra_v2.orders o join la_obra_v2.users u on u.id = o.user_id
    left join la_obra_v2.payments p on p.order_id = o.id left join la_obra_v2.payment_methods pm on pm.id = p.payment_method_id
    where o.order_status = 'confirmed' and (o.payment_status = 'pending' or o.delivery_status = 'pending'))));
end $$;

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
      'items', la_obra_v2.order_items_json(o.id), 'extras', coalesce(o.extras, '[]'::jsonb)) order by o.created_at desc, o.id desc), '[]')
    from la_obra_v2.orders o join la_obra_v2.users us on us.id = o.user_id
    left join la_obra_v2.payments p on p.order_id = o.id left join la_obra_v2.payment_methods pm on pm.id = p.payment_method_id
    where (v_ps is null or o.payment_status = v_ps) and (v_ds is null or o.delivery_status = v_ds) and (v_os is null or o.order_status = v_os)
      and (v_pm is null or p.payment_method_id = v_pm)
      and (u.role <> 'employee' or (o.user_id = u.id and o.created_at::date = current_date))
      and (v_date is null or o.created_at::date = v_date))));
end $$;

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
    'items', la_obra_v2.order_items_json(o.id), 'extras', coalesce(o.extras, '[]'::jsonb),
    'payment', case when o.payment_id is null then null else jsonb_build_object('id', o.payment_id, 'payment_method_id', o.pm_id, 'payment_method', o.pm_name,
      'amount', o.amount::float8, 'cash_received', o.cash_received::float8, 'change_amount', o.change_amount::float8, 'paid_at', o.paid_at,
      'commission_amount', o.commission_amount::float8) end)));
end $$;

-- (de 15_dinero_reparto_encargos.sql: ahora dice la diferencia de reventa y los cargos extra)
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
             count(s.order_id)::int orders, coalesce(sum(s.amount), 0) amount, coalesce(sum(s.commission_amount), 0) commission
        from la_obra_v2.payment_methods pm
        left join (
          select pay.payment_method_id, pay.order_id, pay.amount, pay.commission_amount
            from la_obra_v2.payments pay join la_obra_v2.orders o on o.id = pay.order_id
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

-- ---------- Permisos: las funciones nuevas tampoco se pueden llamar con la clave pública ----------
revoke all on all tables in schema la_obra_v2 from public;
revoke all on all functions in schema la_obra_v2 from public;
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on all tables in schema la_obra_v2 from anon, authenticated';
    execute 'revoke all on all functions in schema la_obra_v2 from anon, authenticated';
    execute 'revoke all on all sequences in schema la_obra_v2 from anon, authenticated';
  end if;
end $$;
notify pgrst, 'reload schema';

select 'Salsas, cargos extra y reventa listos · productos con salsa: '
       || (select count(*) from la_obra_v2.products where uses_sauce) as resultado;
