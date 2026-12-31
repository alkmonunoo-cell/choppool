-- ChopPool update 72: an area for each building ("InvestCorp · Dzorwulu"), so two offices of one company never get mixed up.
-- Customers and vendors see it everywhere a building is named. Same-name buildings far apart are no longer treated as one. Safe to run more than once.

alter table sites add column if not exists area text;
do $$ begin
  alter table sites add constraint sites_area_len check (area is null or char_length(area) <= 40);
exception when duplicate_object then null; end $$;

-- "InvestCorp · Dzorwulu" (just the name when there's no area, or the name already says it)
create or replace function site_label(p_name text, p_area text) returns text language sql immutable as $$
  select case when nullif(trim(coalesce(p_area, '')), '') is null or position(lower(trim(p_area)) in lower(p_name)) > 0 then p_name
              else p_name || ' · ' || trim(p_area) end
$$;
grant execute on function site_label(text, text) to anon, authenticated;

create or replace view public_sites as
  select id, name, drop_point, handoff, host_label, lat, lng, is_test, area from sites where active and status = 'active' and (not is_test or is_admin());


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
        'id', p.id, 'seq', p.seq, 'status', p.status, 'site', site_label(si.name, si.area), 'drop_point', si.drop_point,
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

CREATE OR REPLACE FUNCTION public.rider_view(p_token text, p_date date)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r riders;
begin
  select * into r from riders where token = p_token and active;
  if not found then raise exception 'This rider link is not valid.'; end if;
  return json_build_object(
    'rider', json_build_object('name', r.name),
    'pools', coalesce((
      select json_agg(json_build_object(
        'id', p.id, 'seq', p.seq, 'status', p.status, 'meals', pool_meals(p.id),
        'kitchen', k.name, 'kitchen_address', k.address, 'kitchen_phone', k.whatsapp,
        'site', site_label(si.name, si.area), 'drop_point', si.drop_point, 'site_lat', si.lat, 'site_lng', si.lng, 'picked_up_at', p.picked_up_at, 'handoff', si.handoff, 'host_label', si.host_label,
        'orders', (select json_agg(json_build_object('code', o.code, 'name', o.customer_name, 'qty', o.qty,
                                                     'item_name', o.item_name, 'collected', o.status = 'collected')
                                   order by o.customer_name)
                   from orders o where o.pool_id = p.id and o.status <> 'cancelled'))
        order by si.name, p.seq)
      from pools p join sites si on si.id = p.site_id join kitchens k on k.id = p.kitchen_id
      where p.rider_id = r.id and p.order_date = p_date and p.status not in ('cancelled', 'waiting')
    ), '[]'::json));
end $function$;

create or replace function host_view(p_token text, p_date date)
returns json language plpgsql stable security definer set search_path = public as $$
declare si sites;
begin
  select * into si from sites where host_token = p_token and active;
  if not found then raise exception 'This host link is not valid.'; end if;
  return json_build_object(
    'site', json_build_object('name', site_label(si.name, si.area), 'drop_point', si.drop_point),
    'pools', coalesce((
      select json_agg(json_build_object(
        'id', p.id, 'seq', p.seq, 'status', p.status, 'menu', k.public_name, 'meals', pool_meals(p.id),
        'orders', (select json_agg(json_build_object('code', o.code, 'name', o.customer_name, 'qty', o.qty,
                                                     'item_name', o.item_name, 'collected', o.status = 'collected')
                                   order by o.customer_name)
                   from orders o where o.pool_id = p.id and o.status not in ('cancelled', 'quote_requested', 'quoted')))
        order by k.public_name, p.seq)
      from pools p join kitchens k on k.id = p.kitchen_id
      where p.site_id = si.id and p.order_date = p_date and p.status not in ('cancelled', 'waiting') and pool_meals(p.id) > 0
    ), '[]'::json));
end $$;

drop function if exists request_site(text, text, double precision, double precision, text, text, boolean);
CREATE OR REPLACE FUNCTION public.request_site(p_name text, p_drop_point text, p_lat double precision, p_lng double precision, p_note text DEFAULT NULL::text, p_endpoint text DEFAULT NULL::text, p_force_new boolean DEFAULT false, p_area text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare si sites; v_joined boolean := false; v_n int;
begin
  if char_length(trim(coalesce(p_name, ''))) < 3 then raise exception 'Add the building''s name.'; end if;
  if char_length(trim(coalesce(p_drop_point, ''))) < 3 then raise exception 'Say where the food should be dropped, like "Main gate".'; end if;
  if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then raise exception 'Drop a pin on the map first.'; end if;
  if p_endpoint is not null and (p_endpoint !~ '^https://' or length(p_endpoint) > 1000) then p_endpoint := null; end if;
  -- Already on ChopPool (or already asked for)? Same name, or a building within 80 m: use that one instead of a copy.
  -- update 68: the app asks first when one is within 80 m; "No, it's different" sends p_force_new, and then only the same name counts
  select * into si from sites
   where status in ('active', 'pending') and not archived
     -- update 72: the same name only counts as the same building when it's nearby (one company, two offices)
     and ((lower(regexp_replace(name, '\s+', ' ', 'g')) = lower(regexp_replace(trim(p_name), '\s+', ' ', 'g'))
           and (lat is null or dist_m(lat, lng, p_lat, p_lng) <= 1000))
          or (not coalesce(p_force_new, false) and lat is not null and dist_m(lat, lng, p_lat, p_lng) <= 80))
   order by (status = 'active') desc, created_at limit 1;
  if found then
    v_joined := true;
  else
    if (select count(*) from site_waiters w where w.created_at > now() - interval '1 day'
        and ((auth.uid() is not null and w.user_id = auth.uid()) or (p_endpoint is not null and w.endpoint = p_endpoint))) >= 5
     or (select count(*) from sites where requested_by is not null and created_at > now() - interval '1 day') >= 300 then
      raise exception 'Too many building requests today. Please try again tomorrow.';
    end if;
    -- New buildings go live straight away; the team reviews them and merges any duplicates
    insert into sites (name, drop_point, lat, lng, status, requested_by, request_note, area)
    values (trim(p_name), trim(p_drop_point), p_lat, p_lng, 'active', auth.uid(), coalesce(nullif(trim(coalesce(p_note, '')), ''), 'Added by a customer'),
            nullif(left(trim(coalesce(p_area, '')), 40), ''))
    returning * into si;
  end if;
  if auth.uid() is not null or p_endpoint is not null then
    insert into site_waiters (site_id, user_id, endpoint) values (si.id, auth.uid(), p_endpoint) on conflict do nothing;
  end if;
  select count(*) into v_n from site_waiters where site_id = si.id;
  return json_build_object('id', si.id, 'name', si.name, 'area', si.area, 'status', si.status, 'joined', v_joined, 'waiting', greatest(v_n, 1));
end $function$;
grant execute on function request_site(text, text, double precision, double precision, text, text, boolean, text) to anon, authenticated;

select 'ChopPool database is up to date (version 72)' as result;
