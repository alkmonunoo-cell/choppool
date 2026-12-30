-- ChopPool update 69: menu sections ("Starters", "Rice meals", "Soups"). Optional per dish; customers see the dishes under headings.
-- Menu photos fill them in. Safe to run more than once.

alter table menu_items add column if not exists section text;


create or replace function vendor_set_menu(p_token text, p_items jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare k kitchens; it jsonb; v_pos int; o menu_items; a jsonb; v_add jsonb; v_new jsonb; v_price numeric; v_orig jsonb; v_id uuid; v_name text; n_new int;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  for it, v_pos in select e, x.i::int from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) with ordinality x(e, i) loop
    o := null;
    if nullif(it ->> 'id', '') is not null then select * into o from menu_items where id = (it ->> 'id')::uuid and kitchen_id = k.id; end if;
    v_name := left(trim(coalesce(it ->> 'name', '')), 60);
    v_price := greatest(0, coalesce(nullif(it ->> 'price', '')::numeric, 0));
    -- extras
    v_add := null;
    if jsonb_typeof(it -> 'addons') = 'array' then
      v_add := '[]'::jsonb;
      for a in select * from jsonb_array_elements(it -> 'addons') loop
        continue when char_length(trim(coalesce(a ->> 'name', ''))) < 2;
        v_new := jsonb_build_object('name', left(trim(a ->> 'name'), 40), 'price', greatest(0, coalesce(nullif(a ->> 'price', '')::numeric, 0))) || addon_group_of(a);
        if coalesce((a ->> 'off')::boolean, false) then v_new := v_new || '{"off": true}'; end if;
        v_orig := null;
        if o.id is not null and a ? 'orig_name' then
          select e into v_orig from jsonb_array_elements(o.addons) e
           where e ->> 'name' = a ->> 'orig_name' and coalesce(nullif(e ->> 'price', '')::numeric, 0) = coalesce(nullif(a ->> 'orig_price', '')::numeric, 0) limit 1;
        end if;
        if v_orig is not null then
          if coalesce((v_orig ->> 'pending')::boolean, false) then v_new := v_new || '{"pending": true}'; end if;   -- still waiting
          if (v_new ->> 'price')::numeric > coalesce(nullif(v_orig ->> 'price', '')::numeric, 0) and not coalesce((v_orig ->> 'pending')::boolean, false) then
            perform price_request_add(k.id, o.id, 'extra', v_new ->> 'name', (v_orig ->> 'price')::numeric, (v_new ->> 'price')::numeric);
            v_new := jsonb_set(v_new, '{price}', v_orig -> 'price');
          end if;
        elsif (v_new ->> 'price')::numeric > 0 then
          v_new := v_new || '{"pending": true}';
          if o.id is not null and not exists (select 1 from price_requests where item_id = o.id and kind = 'new_dish' and status = 'pending') then
            perform price_request_add(k.id, o.id, 'new_extra', v_new ->> 'name', null, (v_new ->> 'price')::numeric); end if;
        end if;
        v_add := v_add || jsonb_build_array(v_new);
      end loop;
    end if;
    perform menu_check_groups(v_add);
    if o.id is not null then
      if exists (select 1 from price_requests where item_id = o.id and kind = 'new_dish' and status = 'pending') then
        -- a new dish still waiting: it stays hidden; its request follows the vendor's latest name and price
        update price_requests set name = coalesce(nullif(v_name, ''), name), new_price = case when v_price > 0 then v_price else new_price end
         where item_id = o.id and kind = 'new_dish' and status = 'pending';
        update menu_items set name = coalesce(nullif(v_name, ''), name), price = case when v_price > 0 then v_price else price end,
          addons = coalesce((select jsonb_agg(e - 'pending') from jsonb_array_elements(v_add) e), addons), active = false, sort_order = v_pos,
          section = case when it ? 'section' then nullif(left(trim(coalesce(it ->> 'section', '')), 30), '') else section end where id = o.id;
        continue;
      end if;
      if v_price > o.price then perform price_request_add(k.id, o.id, 'dish', coalesce(nullif(v_name, ''), o.name), o.price, v_price); v_price := o.price; end if;
      update menu_items set name = coalesce(nullif(v_name, ''), name), price = case when v_price > 0 then v_price else price end,
        addons = coalesce(v_add, addons), active = coalesce((it ->> 'active')::boolean, true), sort_order = v_pos,
        section = case when it ? 'section' then nullif(left(trim(coalesce(it ->> 'section', '')), 30), '') else section end
      where id = o.id;
    elsif char_length(v_name) >= 2 and v_price > 0 then
      -- a new dish waits (hidden) for the owner; its new paid extras are approved with it
      insert into menu_items (kitchen_id, name, price, addons, active, sort_order, section) values (k.id, v_name, v_price,
        coalesce((select jsonb_agg(e - 'pending') from jsonb_array_elements(coalesce(v_add, '[]'::jsonb)) e), '[]'::jsonb), false, v_pos, nullif(left(trim(coalesce(it ->> 'section', '')), 30), ''))
      returning id into v_id;
      perform price_request_add(k.id, v_id, 'new_dish', v_name, null, v_price);
    end if;
  end loop;
end $$;

create or replace function vendor_setup_save(p_token text, p_data jsonb, p_items jsonb, p_submit boolean) returns json
language plpgsql security definer set search_path = public as $$
declare k kitchens; it jsonb; a jsonb; v_add jsonb; v_name text; v_price numeric; n int := 0;
  v_wa text := regexp_replace(coalesce(p_data ->> 'whatsapp', ''), '\D', '', 'g');
  v_momo text := regexp_replace(coalesce(p_data ->> 'payout_momo', ''), '\D', '', 'g');
  v_days int[];
begin
  select * into k from kitchens where token = p_token and not coalesce(archived, false) for update;
  if not found then raise exception 'This link is not valid. Ask ChopPool for a new one.'; end if;
  if k.setup_status is null then raise exception 'Your page is already live. Open your vendor page to make changes.'; end if;
  if v_wa <> '' and v_wa !~ '^0\d{9}$' then raise exception 'Enter a 10-digit WhatsApp number starting with 0.'; end if;
  if v_momo <> '' and v_momo !~ '^0\d{9}$' then raise exception 'Enter a 10-digit mobile money number starting with 0.'; end if;
  if jsonb_typeof(p_data -> 'auto_days') = 'array' then
    select array_agg(distinct d::int order by d::int) into v_days from jsonb_array_elements_text(p_data -> 'auto_days') d where d ~ '^[0-6]$';
  end if;
  update kitchens set
    public_name = coalesce(nullif(left(trim(coalesce(p_data ->> 'name', '')), 60), ''), public_name),
    tagline = nullif(left(trim(coalesce(p_data ->> 'tagline', '')), 120), ''),
    owner_name = nullif(left(trim(coalesce(p_data ->> 'owner_name', '')), 60), ''),
    whatsapp = coalesce(nullif(v_wa, ''), whatsapp),
    address = nullif(left(trim(coalesce(p_data ->> 'address', '')), 120), ''),
    lat = coalesce(nullif(p_data ->> 'lat', '')::double precision, lat),
    lng = coalesce(nullif(p_data ->> 'lng', '')::double precision, lng),
    auto_days = coalesce(v_days, auto_days),
    capacity = greatest(1, least(500, coalesce(nullif(p_data ->> 'capacity', '')::int, capacity))),
    payout_momo = nullif(v_momo, ''),
    payout_network = nullif(left(coalesce(p_data ->> 'payout_network', ''), 20), '')
  where id = k.id;
  -- The menu: replaced as a whole (nothing has been ordered from a vendor that isn't live)
  if jsonb_typeof(p_items) = 'array' then
    delete from menu_items where kitchen_id = k.id and not exists (select 1 from orders o where o.item_id = menu_items.id);
    for it in select * from jsonb_array_elements(p_items) loop
      v_name := left(trim(coalesce(it ->> 'name', '')), 60);
      v_price := coalesce(nullif(it ->> 'price', '')::numeric, 0);
      continue when char_length(v_name) < 2 or v_price <= 0;
      v_add := '[]'::jsonb;
      if jsonb_typeof(it -> 'addons') = 'array' then
        for a in select * from jsonb_array_elements(it -> 'addons') loop
          continue when char_length(trim(coalesce(a ->> 'name', ''))) < 2;
          v_add := v_add || jsonb_build_array(jsonb_build_object('name', left(trim(a ->> 'name'), 40), 'price', greatest(0, coalesce(nullif(a ->> 'price', '')::numeric, 0)))
            || case when coalesce((a ->> 'off')::boolean, false) then '{"off": true}'::jsonb else '{}'::jsonb end || addon_group_of(a));
        end loop;
      end if;
      perform menu_check_groups(v_add);
      insert into menu_items (kitchen_id, name, price, addons, icon, active, sort_order, section) values (k.id, v_name, round(v_price, 2), v_add, nullif(it ->> 'icon', ''), true, n + 1, nullif(left(trim(coalesce(it ->> 'section', '')), 30), ''));
      n := n + 1;
    end loop;
  else
    select count(*) into n from menu_items where kitchen_id = k.id;
  end if;
  select * into k from kitchens where id = k.id;
  if p_submit then
    if char_length(coalesce(k.public_name, '')) < 2 then raise exception 'Add your business name.'; end if;
    if k.whatsapp is null then raise exception 'Add your WhatsApp number.'; end if;
    if k.lat is null then raise exception 'Show where you cook on the map.'; end if;
    if n = 0 then raise exception 'Add at least one dish with its price.'; end if;
    if k.payout_momo is null then raise exception 'Add the mobile money number we pay you on.'; end if;
    update kitchens set setup_status = 'submitted', setup_submitted_at = now(), setup_note = null where id = k.id;
  end if;
  return json_build_object('status', case when p_submit then 'submitted' else k.setup_status end, 'dishes', n);
end $$;

create or replace function vendor_setup_get(p_token text) returns json
language plpgsql stable security definer set search_path = public as $$
declare k kitchens;
begin
  select * into k from kitchens where token = p_token and not coalesce(archived, false);
  if not found then raise exception 'This link is not valid. Ask ChopPool for a new one.'; end if;
  if k.setup_status is null then return json_build_object('live', k.active, 'name', k.public_name); end if;
  return json_build_object(
    'status', k.setup_status, 'note', k.setup_note, 'name', k.public_name, 'tagline', k.tagline, 'owner_name', k.owner_name,
    'whatsapp', k.whatsapp, 'address', k.address, 'lat', k.lat, 'lng', k.lng, 'auto_days', k.auto_days, 'capacity', k.capacity,
    'payout_momo', k.payout_momo, 'payout_network', k.payout_network,
    'invited', k.added_by_customer, 'suggested', coalesce(k.suggested_dishes, '{}'), 'wants_wider', k.wants_wider, 'setup_help', k.setup_help,
    'branch', k.parent_id is not null, 'near', (select name from sites where id = k.site_id),
    'has_pin', k.parent_id is not null or exists (select 1 from vendor_auth a where a.kitchen_id = k.id and a.pin_hash is not null),
    'items', coalesce((select json_agg(json_build_object('id', i.id, 'name', i.name, 'price', i.price, 'addons', i.addons, 'icon', i.icon, 'section', i.section) order by i.sort_order, i.name)
                       from menu_items i where i.kitchen_id = k.id), '[]'::json));
end $$;

CREATE OR REPLACE FUNCTION public.kitchen_view(p_token text, p_date date)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare k kitchens; s settings;
begin
  perform housekeeping();
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid. Ask ChopPool for a new one.'; end if;
  select * into s from settings where id = 1;
  return json_build_object(
    'kitchen', json_build_object('name', k.name, 'public_name', k.public_name, 'capacity', k.capacity,
                                 'pool_size', kitchen_pool_size(k.id), 'pool_size_own', k.pool_size, 'no_daily_limit', k.no_daily_limit,
                                 'pool_default', s.max_meals, 'pool_ceiling', s.pool_ceiling,
                                 'delivery_mode', k.delivery_mode, 'added_by_customer', k.added_by_customer,
                                 'open', kitchen_is_open(k.id, p_date), 'listing_status', k.listing_status, 'listing', k.listing,
                                 'auto_days', k.auto_days, 'paused', p_date = any(k.paused_dates),
                                 'confirmed', exists (select 1 from kitchen_days where kitchen_id = k.id and order_date = p_date),
                                 'has_pin', k.lat is not null, 'free_m', k.free_m, 'free_min', k.free_min, 'free_max_m', s.free_max_m,
                                 'fee_ack', k.fee_ack, 'fee_free_ack', k.fee_free_ack, 'fee_rate', vendor_fee_rate_of(k.id), 'fee_free', vendor_fee_free_of(k.id), 'fee_own', k.fee_own,
                                 'next_day_confirm_by', s.next_day_confirm_by,
                                 'discounts', coalesce((select json_agg(json_build_object('site_id', d.site_id, 'name', si.name, 'pct', d.pct) order by si.name)
                                                        from kitchen_discounts d join sites si on si.id = d.site_id where d.kitchen_id = k.id), '[]'::json)),
    'menu', coalesce((select json_agg(json_build_object('id', id, 'name', name, 'price', price, 'addons', addons,
                                                        'photo_url', photo_url, 'icon', icon, 'section', section) order by sort_order, name)
                      from menu_items where kitchen_id = k.id and active), '[]'::json),
    'pools', coalesce((
      select json_agg(json_build_object(
        'id', p.id, 'seq', p.seq, 'status', p.status, 'site', si.name, 'drop_point', si.drop_point,
        'handoff', si.handoff, 'host_label', si.host_label, 'created_at', p.created_at,
        'wait_until', case when p.status = 'waiting' then wait_deadline(p.created_at, p.order_date) end,
        'free', pool_free(p.id), 'fee_rate', p.fee_rate, 'fee_free', p.fee_free, 'fee', pool_fee(p.id),
        'orders', (select json_agg(json_build_object('id', case when o.status in ('quote_requested', 'quoted') then o.id end, 'code', o.code, 'created_at', o.created_at, 'qty', o.qty, 'item_name', o.item_name,
                                                     'unit_price', o.unit_price, 'addons_total', o.addons_total,
                                                     'addons', o.addons, 'note', o.note, 'special_request', o.special_request,
                                                     'quote_price', o.quote_price, 'status', o.status, 'parent_id', o.parent_id,
                                                     'paid', o.status in ('paid', 'collected'), 'collected', o.status = 'collected')
                                   order by o.code, o.created_at)
                   from orders o where o.pool_id = p.id and o.status <> 'cancelled'))
        order by si.name, p.seq)
      from pools p join sites si on si.id = p.site_id
      where p.kitchen_id = k.id and p.order_date = p_date and p.status <> 'cancelled' and pool_meals(p.id) > 0
        -- update 53: a pool shows once someone has paid into it (custom orders to price show straight away)
        and (p.live_at is not null or exists (select 1 from orders q where q.pool_id = p.id and q.status in ('quote_requested', 'quoted')))
    ), '[]'::json));
end $function$;

create or replace function vendor_branch_new(p_parent uuid, p_lat float8, p_lng float8, p_site uuid, p_by uuid, p_status text) returns kitchens
language plpgsql security definer set search_path = public, extensions as $$
declare m kitchens; k kitchens;
begin
  select * into m from kitchens where id = p_parent;
  if (select count(*) from kitchens where parent_id = m.id and not archived) >= 10 then raise exception 'A vendor can have up to 10 branches. Ask ChopPool for more.'; end if;
  insert into kitchens (name, public_name, tagline, owner_name, whatsapp, capacity, delivery_mode, site_id, added_by_customer, added_by, lat, lng, active,
                        setup_status, invite_status, parent_id, auto_days, payout_momo, payout_network, fee_ack, fee_free_ack)
  values (m.name, m.public_name, m.tagline, m.owner_name, m.whatsapp, m.capacity, m.delivery_mode, p_site, p_by is not null, p_by, p_lat, p_lng, false,
          'draft', p_status, m.id, m.auto_days, m.payout_momo, m.payout_network, m.fee_ack, m.fee_free_ack)
  returning * into k;
  insert into menu_items (kitchen_id, name, price, addons, active, icon, sort_order, section)
    select k.id, name, price, addons, active, icon, sort_order, section from menu_items where kitchen_id = m.id and active;
  insert into vendor_auth (kitchen_id, invite_code, invite_created_at) values (k.id, encode(gen_random_bytes(9), 'hex'), now());
  return k;
end $$;

revoke execute on function vendor_branch_new(uuid, float8, float8, uuid, uuid, text) from public, anon, authenticated;


select 'ChopPool database is up to date (version 69)' as result;
