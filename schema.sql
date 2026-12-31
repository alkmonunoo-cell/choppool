-- =====================================================================
-- ChopPool pilot database, version 18
-- Run once in Supabase: SQL Editor > New query > paste everything > Run.
-- If you ran an earlier version, run the RESET block at the very bottom
-- first (it deletes pilot test data), then run this whole file.
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------
create table if not exists settings (
  id int primary key default 1 check (id = 1),
  cutoff time not null default '10:30',
  special_cutoff time not null default '10:00',   -- special requests must come in before this
  delivery_time time not null default '12:30',
  trip_cost numeric not null default 60,           -- one rider trip (GHS)
  max_fee numeric not null default 10,             -- most anyone pays for delivery, per meal (GHS)
  service_fee numeric not null default 2,          -- per order (GHS)
  min_pool int not null default 6,                 -- meals; below this the pool is flagged
  max_meals int not null default 15,               -- meals per pool = one motorbike load
  commission_rate numeric not null default 0.15,
  accept_timeout_min int not null default 20,      -- how long a seller has to confirm the first order
  arrival_window_min int not null default 10,      -- how long the rider waits at meet-the-rider sites
  notify_daily_cap int not null default 5,         -- max "someone ordered" alerts per person per day
  momo_number text not null default '024 000 0000',
  momo_name text not null default 'ChopPool Pilot'
);

create table if not exists sites (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  drop_point text not null,
  handoff text not null default 'meet_rider' check (handoff in ('meet_rider', 'host')),
  host_label text,
  host_token text not null unique default encode(gen_random_bytes(9), 'hex'),
  lat double precision,                            -- map pin
  lng double precision,
  status text not null default 'active' check (status in ('active', 'pending', 'declined')),
  requested_by uuid,                               -- customer who asked for this building
  request_note text,
  created_at timestamptz not null default now(),
  active boolean not null default true
);

-- Kitchens and sellers. ChopPool partner kitchens have site_id null (all drop points).
-- Sellers added by a customer have site_id set (only that drop point) and added_by_customer true.
create table if not exists kitchens (
  id uuid primary key default gen_random_uuid(),
  name text not null,                              -- real name (hidden from customers for partner kitchens)
  public_name text not null,                       -- menu name customers see
  tagline text,
  address text,
  whatsapp text,                                   -- e.g. 0241234567; tickets and the link go here
  capacity int not null default 45,                -- meals per lunch wave
  delivery_mode text not null default 'rider' check (delivery_mode in ('rider', 'runner')),
  site_id uuid references sites(id),
  added_by_customer boolean not null default false,
  added_by uuid,
  token text not null unique default encode(gen_random_bytes(9), 'hex'),
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists menu_items (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null references kitchens(id),
  name text not null,
  price numeric not null check (price > 0),
  addons jsonb not null default '[]',              -- [{"name":"Extra chicken","price":15},{"name":"No shito","price":0}]
  active boolean not null default true
);

-- A seller confirming they are cooking on a given day
create table if not exists kitchen_days (
  kitchen_id uuid not null references kitchens(id),
  order_date date not null,
  opened_at timestamptz not null default now(),
  primary key (kitchen_id, order_date)
);

create table if not exists riders (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  phone text,
  token text not null unique default encode(gen_random_bytes(9), 'hex'),
  active boolean not null default true
);

create table if not exists pools (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  order_date date not null,
  site_id uuid not null references sites(id),
  kitchen_id uuid not null references kitchens(id),
  seq int not null default 1,
  status text not null default 'collecting'
    check (status in ('waiting','collecting','accepted','ready','picked_up','arriving','delivered','cancelled')),
  rider_id uuid references riders(id),
  trip_ref text,
  trip_cost numeric,
  accepted_at timestamptz, ready_at timestamptz, picked_up_at timestamptz,
  arriving_at timestamptz, delivered_at timestamptz,
  unique (order_date, site_id, kitchen_id, seq)
);

create table if not exists orders (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  order_date date not null,
  pool_id uuid not null references pools(id),
  site_id uuid not null references sites(id),
  kitchen_id uuid not null references kitchens(id),
  item_id uuid not null references menu_items(id),
  user_id uuid,                                    -- set when the customer has an account
  item_name text not null,
  unit_price numeric not null,
  qty int not null check (qty between 1 and 5),
  addons jsonb not null default '[]',
  addons_total numeric not null default 0,         -- per meal
  note text check (note is null or char_length(note) <= 140),
  special_request text check (special_request is null or char_length(special_request) <= 300),
  quote_price numeric,                             -- per meal, set by the seller for special requests
  customer_name text not null check (char_length(customer_name) between 2 and 80),
  phone text not null check (phone ~ '^0[0-9]{9}$'),
  momo_ref text check (momo_ref is null or char_length(momo_ref) between 4 and 40),
  wallet_used numeric not null default 0,
  code text not null,
  max_fee numeric not null,
  service_fee numeric not null,
  status text not null default 'pending'
    check (status in ('quote_requested','quoted','pending','paid','collected','cancelled')),
  cancel_reason text,
  refund_needed boolean not null default false,
  collected_at timestamptz,
  collected_by text
);
create index if not exists orders_pool_idx on orders (pool_id);
create index if not exists orders_date_idx on orders (order_date, kitchen_id);
create index if not exists orders_user_idx on orders (user_id);

create table if not exists profiles (
  user_id uuid primary key,
  email text,
  name text,
  phone text,
  created_at timestamptz not null default now()
);

create table if not exists wallet_entries (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null,
  amount numeric not null,                         -- positive = credit, negative = spent
  reason text not null,
  order_id uuid references orders(id),
  created_by text not null default 'system',
  created_at timestamptz not null default now()
);
create index if not exists wallet_user_idx on wallet_entries (user_id);

-- ChopPool team. role 'super' = owner (manages the team), 'coordinator' = runs daily operations
create table if not exists admins (
  email text primary key,
  role text not null default 'coordinator' check (role in ('super', 'coordinator')),
  added_by text,
  created_at timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------
create or replace function current_order_date() returns date
language sql stable set search_path = public as $$
  select case extract(isodow from d) when 6 then d + 2 when 7 then d + 1 else d end
  from (select case when (now() at time zone 'utc')::time >= (select cutoff from settings where id = 1)
                    then (now() at time zone 'utc')::date + 1
                    else (now() at time zone 'utc')::date end as d) x;
$$;

create or replace function is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from admins where email = lower(auth.jwt() ->> 'email'));
$$;

create or replace function is_super() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from admins where email = lower(auth.jwt() ->> 'email') and role = 'super');
$$;

-- The very first signed-in person to call this becomes the owner (super admin). Works only while the team is empty.
create or replace function claim_owner() returns text
language plpgsql security definer set search_path = public as $$
declare v_email text := lower(auth.jwt() ->> 'email');
begin
  if v_email is null then raise exception 'Sign in first.'; end if;
  perform pg_advisory_xact_lock(hashtext('claim_owner'));
  if exists (select 1 from admins) then raise exception 'This ChopPool already has an owner. Ask them to add you to the team.'; end if;
  insert into admins (email, role, added_by) values (v_email, 'super', 'self');
  return 'super';
end $$;

create or replace function my_role() returns text
language sql stable security definer set search_path = public as $$
  select coalesce((select role from admins where email = lower(auth.jwt() ->> 'email')),
                  case when exists (select 1 from admins) then 'none' else 'unclaimed' end);
$$;

create or replace function pool_meals(p uuid) returns int
language sql stable security definer set search_path = public as $$
  select coalesce(sum(qty), 0)::int from orders where pool_id = p and status <> 'cancelled';
$$;

-- Delivery share per meal for a pool of p_meals meals
create or replace function fee_for(p_meals int) returns numeric
language sql stable security definer set search_path = public as $$
  select case when p_meals <= 0 then s.max_fee
              else least(s.max_fee, ceil(s.trip_cost / p_meals * 2) / 2) end
  from settings s where s.id = 1;
$$;

-- Wallet = credits and spending in the ledger + delivery cashback from closed pools
create or replace function wallet_balance(p_user uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select round(
    coalesce((select sum(amount) from wallet_entries where user_id = p_user), 0) +
    coalesce((select sum(greatest(0, (o.max_fee - fee_for(pool_meals(o.pool_id))) * o.qty))
              from orders o join pools p on p.id = o.pool_id cross join settings s
              where s.id = 1 and o.user_id = p_user and o.status in ('paid', 'collected')
                and p.status <> 'cancelled'
                and (now() at time zone 'utc') >= o.order_date + s.cutoff), 0), 2);
$$;

-- Tidy-up run on every page refresh: sellers who didn't confirm, and unpaid special requests
create or replace function housekeeping() returns void
language plpgsql volatile security definer set search_path = public as $$
declare s settings;
begin
  select * into s from settings where id = 1;

  with expired as (
    update pools set status = 'cancelled'
    where status = 'waiting' and created_at < now() - make_interval(mins => s.accept_timeout_min)
    returning id)
  update orders o set status = 'cancelled', cancel_reason = 'The seller did not confirm in time',
                      refund_needed = (o.momo_ref is not null)
  from expired e where o.pool_id = e.id and o.status <> 'cancelled';

  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.wallet_used, 'Refund: ' || coalesce(o.cancel_reason, 'order cancelled'), o.id
  from orders o
  where o.status = 'cancelled' and o.wallet_used > 0 and o.user_id is not null
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.amount > 0);

  update orders set status = 'cancelled', cancel_reason = 'Special request not paid before cut-off'
  where status in ('quote_requested', 'quoted')
    and (now() at time zone 'utc') >= order_date + s.cutoff;
end $$;

-- Is this seller cooking today? true/false; opens waiting pools when it is
create or replace function kitchen_is_open(p_kitchen uuid, p_date date) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from kitchen_days where kitchen_id = p_kitchen and order_date = p_date);
$$;

-- Take payment for an order: wallet first (signed-in customers), then MoMo for the rest
create or replace function settle_payment(p_order uuid, p_ref text, p_use_wallet boolean)
returns json language plpgsql security definer set search_path = public as $$
declare o orders; v_total numeric; v_bal numeric; v_use numeric := 0; v_uid uuid := auth.uid();
begin
  select * into o from orders where id = p_order;
  v_total := (coalesce(o.quote_price, o.unit_price) + o.addons_total) * o.qty + o.max_fee * o.qty + o.service_fee;
  if p_use_wallet and v_uid is not null and o.user_id = v_uid then
    v_bal := wallet_balance(v_uid);
    v_use := greatest(0, least(v_bal, v_total));
    if v_use > 0 then
      insert into wallet_entries (user_id, amount, reason, order_id) values (v_uid, -v_use, 'Paid for order ' || o.code, o.id);
    end if;
  end if;
  if v_use < v_total and (p_ref is null or char_length(trim(p_ref)) < 4) then
    raise exception 'Enter the MoMo transaction ID for the remaining %.', to_char(v_total - v_use, 'FM999990.00');
  end if;
  update orders set wallet_used = wallet_used + v_use,
    momo_ref = case when v_use < v_total then trim(p_ref) else momo_ref end,
    status = case when v_use >= v_total then 'paid' else 'pending' end
  where id = o.id;
  return json_build_object('total', v_total, 'wallet_used', v_use, 'momo_due', v_total - v_use);
end $$;

-- ---------------------------------------------------------------------
-- Customers
-- ---------------------------------------------------------------------
create or replace function place_order(p_site uuid, p_item uuid, p_qty int, p_name text, p_phone text, p_ref text,
                                       p_addons text[] default '{}', p_note text default null,
                                       p_special text default null, p_use_wallet boolean default false)
returns json language plpgsql security definer set search_path = public as $$
declare
  s settings; m menu_items; k kitchens; si sites; pl pools;
  d date := current_order_date();
  v_load int; v_code text; v_id uuid; v_add jsonb; v_add_total numeric; v_special text; v_pay json;
  v_open boolean;
begin
  perform housekeeping();
  select * into s from settings where id = 1;
  select * into m from menu_items where id = p_item and active;
  if not found then raise exception 'That dish is no longer available.'; end if;
  select * into k from kitchens where id = m.kitchen_id and active;
  if not found then raise exception 'That seller is not taking orders.'; end if;
  select * into si from sites where id = p_site and active;
  if not found then raise exception 'That drop point is not active.'; end if;
  if k.site_id is not null and k.site_id <> si.id then raise exception 'That seller only delivers to another drop point.'; end if;
  if p_qty is null or p_qty < 1 or p_qty > least(5, s.max_meals) then raise exception 'Choose between 1 and 5 meals.'; end if;

  v_special := nullif(trim(coalesce(p_special, '')), '');
  if v_special is not null and d = (now() at time zone 'utc')::date and (now() at time zone 'utc')::time >= s.special_cutoff then
    raise exception 'Special requests close at %. You can still order from the menu.', to_char(s.special_cutoff, 'HH24:MI');
  end if;

  select coalesce(jsonb_agg(a), '[]'::jsonb), coalesce(sum((a ->> 'price')::numeric), 0)
    into v_add, v_add_total
  from jsonb_array_elements(m.addons) a where a ->> 'name' = any(coalesce(p_addons, '{}'));

  perform pg_advisory_xact_lock(hashtext('cp' || k.id::text || d::text));

  select coalesce(sum(qty), 0) into v_load from orders where kitchen_id = k.id and order_date = d and status <> 'cancelled';
  if v_load + p_qty > k.capacity then raise exception 'This menu is fully booked for today. Try another one.'; end if;

  v_open := kitchen_is_open(k.id, d);
  if not v_open then
    if exists (select 1 from pools where kitchen_id = k.id and order_date = d and status = 'waiting') then
      raise exception '% has not confirmed today yet. Try again in a few minutes.', k.public_name;
    end if;
    insert into pools (order_date, site_id, kitchen_id, seq, status)
    values (d, si.id, k.id, coalesce((select max(seq) from pools where order_date = d and site_id = si.id and kitchen_id = k.id), 0) + 1, 'waiting')
    returning * into pl;
  else
    select p.* into pl from pools p
     where p.order_date = d and p.site_id = si.id and p.kitchen_id = k.id and p.status = 'collecting'
       and pool_meals(p.id) + p_qty <= s.max_meals
     order by p.seq limit 1;
    if not found then
      insert into pools (order_date, site_id, kitchen_id, seq)
      values (d, si.id, k.id, coalesce((select max(seq) from pools where order_date = d and site_id = si.id and kitchen_id = k.id), 0) + 1)
      returning * into pl;
    end if;
  end if;

  loop
    v_code := (1000 + floor(random() * 9000))::int::text;
    exit when not exists (select 1 from orders where order_date = d and code = v_code);
  end loop;

  insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                      addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status)
  values (d, pl.id, si.id, k.id, m.id, auth.uid(), m.name, m.price, p_qty, v_add, v_add_total,
          nullif(trim(coalesce(p_note, '')), ''), v_special, trim(p_name), regexp_replace(p_phone, '\D', '', 'g'),
          v_code, s.max_fee, s.service_fee, case when v_special is null then 'pending' else 'quote_requested' end)
  returning id into v_id;

  if v_special is null then
    v_pay := settle_payment(v_id, p_ref, p_use_wallet);
  end if;

  return json_build_object('id', v_id, 'code', v_code, 'order_date', d, 'pool_seq', pl.seq, 'pool_status', pl.status,
    'meals', pool_meals(pl.id), 'status', (select status from orders where id = v_id), 'payment', v_pay);
end $$;

-- Pay for a special request once the seller has priced it
create or replace function pay_quote(p_order uuid, p_ref text, p_use_wallet boolean default false)
returns json language plpgsql security definer set search_path = public as $$
declare o orders;
begin
  perform housekeeping();
  select * into o from orders where id = p_order;
  if not found or o.status <> 'quoted' then raise exception 'This request is not waiting for payment.'; end if;
  return settle_payment(o.id, p_ref, p_use_wallet);
end $$;

-- Orders on this phone (by id) and, when signed in, all of the customer's orders
drop function if exists my_orders(uuid[]);
create or replace function my_orders(p_ids uuid[])
returns table (id uuid, order_date date, code text, status text, qty int, item_name text, site_id uuid,
               kitchen_id uuid, pool_seq int, pool_status text, special_request text, quote_price numeric,
               amount_due numeric, cancel_reason text)
language sql stable security definer set search_path = public as $$
  select o.id, o.order_date, o.code, o.status, o.qty, o.item_name, o.site_id, o.kitchen_id, p.seq, p.status,
         o.special_request, o.quote_price,
         (coalesce(o.quote_price, o.unit_price) + o.addons_total) * o.qty + o.max_fee * o.qty + o.service_fee - o.wallet_used,
         o.cancel_reason
  from orders o join pools p on p.id = o.pool_id
  where (o.id = any(p_ids) or (auth.uid() is not null and o.user_id = auth.uid()))
    and o.order_date >= (now() at time zone 'utc')::date - 1
  order by o.created_at desc;
$$;

-- Attach guest orders made on this phone to the new account (their cashback follows)
create or replace function claim_orders(p_ids uuid[]) returns int
language sql volatile security definer set search_path = public as $$
  with c as (update orders set user_id = auth.uid() where auth.uid() is not null and id = any(p_ids) and user_id is null returning 1)
  select count(*)::int from c;
$$;

create or replace function my_wallet() returns json
language plpgsql stable security definer set search_path = public as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'Sign in to see your wallet.'; end if;
  return json_build_object(
    'balance', wallet_balance(v_uid),
    'entries', coalesce((select json_agg(x order by x.at desc) from (
        select created_at as at, amount, reason from wallet_entries where user_id = v_uid
        union all
        select o.order_date + s.cutoff, round((o.max_fee - fee_for(pool_meals(o.pool_id))) * o.qty, 2),
               'Delivery cashback, code ' || o.code
        from orders o join pools p on p.id = o.pool_id cross join settings s
        where s.id = 1 and o.user_id = v_uid and o.status in ('paid', 'collected') and p.status <> 'cancelled'
          and (now() at time zone 'utc') >= o.order_date + s.cutoff
          and o.max_fee > fee_for(pool_meals(o.pool_id))
        order by 1 desc limit 30) x), '[]'::json));
end $$;

-- A customer adds a food seller they know, for their own drop point
create or replace function add_vendor(p_site uuid, p_name text, p_whatsapp text, p_items jsonb)
returns json language plpgsql security definer set search_path = public as $$
declare k kitchens; v_wa text := regexp_replace(coalesce(p_whatsapp, ''), '\D', '', 'g'); it jsonb; n int := 0;
begin
  if not exists (select 1 from sites where id = p_site and active) then raise exception 'Pick your drop point first.'; end if;
  if char_length(trim(coalesce(p_name, ''))) < 2 then raise exception 'Add the seller''s name.'; end if;
  if v_wa !~ '^0[0-9]{9}$' then raise exception 'Enter the seller''s 10-digit WhatsApp number, like 024 123 4567.'; end if;
  if (select count(*) from kitchens where site_id = p_site and created_at > now() - interval '1 day') >= 10 then
    raise exception 'Too many sellers were added here today. Ask the ChopPool team to help.';
  end if;
  insert into kitchens (name, public_name, tagline, whatsapp, capacity, site_id, added_by_customer, added_by)
  values (trim(p_name), trim(p_name), 'Added by a customer', v_wa, 30, p_site, true, auth.uid())
  returning * into k;
  for it in select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) loop
    if char_length(trim(coalesce(it ->> 'name', ''))) >= 2 and coalesce((it ->> 'price')::numeric, 0) > 0 then
      insert into menu_items (kitchen_id, name, price) values (k.id, trim(it ->> 'name'), (it ->> 'price')::numeric);
      n := n + 1;
    end if;
  end loop;
  if n = 0 then raise exception 'Add at least one dish with its price.'; end if;
  return json_build_object('id', k.id, 'token', k.token, 'whatsapp', k.whatsapp, 'name', k.public_name);
end $$;

-- A customer asks ChopPool to add their building (goes to the team for approval)
create or replace function request_site(p_name text, p_drop_point text, p_lat double precision, p_lng double precision, p_note text default null)
returns json language plpgsql security definer set search_path = public as $$
declare si sites;
begin
  if char_length(trim(coalesce(p_name, ''))) < 3 then raise exception 'Add the building''s name.'; end if;
  if char_length(trim(coalesce(p_drop_point, ''))) < 3 then raise exception 'Say where the food should be dropped, like "Main gate".'; end if;
  if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then raise exception 'Drop a pin on the map first.'; end if;
  if (select count(*) from sites where status = 'pending' and created_at > now() - interval '1 day') >= 30 then
    raise exception 'Too many building requests today. Please try again tomorrow.';
  end if;
  insert into sites (name, drop_point, lat, lng, status, requested_by, request_note)
  values (trim(p_name), trim(p_drop_point), p_lat, p_lng, 'pending', auth.uid(), nullif(trim(coalesce(p_note, '')), ''))
  returning * into si;
  return json_build_object('id', si.id, 'name', si.name, 'status', si.status);
end $$;

-- ---------------------------------------------------------------------
-- Seller / kitchen link (codes only, never customer names)
-- ---------------------------------------------------------------------
create or replace function kitchen_view(p_token text, p_date date)
returns json language plpgsql volatile security definer set search_path = public as $$
declare k kitchens;
begin
  perform housekeeping();
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This seller link is not valid. Ask ChopPool for a new one.'; end if;
  return json_build_object(
    'kitchen', json_build_object('name', k.name, 'public_name', k.public_name, 'capacity', k.capacity,
                                 'delivery_mode', k.delivery_mode, 'added_by_customer', k.added_by_customer,
                                 'open', kitchen_is_open(k.id, p_date)),
    'menu', coalesce((select json_agg(json_build_object('id', id, 'name', name, 'price', price) order by name)
                      from menu_items where kitchen_id = k.id and active), '[]'::json),
    'pools', coalesce((
      select json_agg(json_build_object(
        'id', p.id, 'seq', p.seq, 'status', p.status, 'site', si.name, 'drop_point', si.drop_point,
        'handoff', si.handoff, 'host_label', si.host_label,
        'orders', (select json_agg(json_build_object('id', o.id, 'code', o.code, 'qty', o.qty, 'item_name', o.item_name,
                                                     'addons', o.addons, 'note', o.note, 'special_request', o.special_request,
                                                     'quote_price', o.quote_price, 'status', o.status,
                                                     'paid', o.status in ('paid', 'collected'), 'collected', o.status = 'collected')
                                   order by o.code)
                   from orders o where o.pool_id = p.id and o.status <> 'cancelled'))
        order by si.name, p.seq)
      from pools p join sites si on si.id = p.site_id
      where p.kitchen_id = k.id and p.order_date = p_date and p.status <> 'cancelled' and pool_meals(p.id) > 0
    ), '[]'::json));
end $$;

-- "Yes, I'm cooking today": opens every waiting pool for that day
create or replace function kitchen_open_day(p_token text, p_date date)
returns void language plpgsql security definer set search_path = public as $$
declare k kitchens;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This seller link is not valid.'; end if;
  insert into kitchen_days (kitchen_id, order_date) values (k.id, p_date) on conflict do nothing;
  update pools set status = 'collecting' where kitchen_id = k.id and order_date = p_date and status = 'waiting';
end $$;

create or replace function kitchen_update(p_token text, p_pool uuid, p_status text)
returns void language plpgsql security definer set search_path = public as $$
declare p pools; k kitchens;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This seller link is not valid.'; end if;
  select * into p from pools where id = p_pool and kitchen_id = k.id;
  if not found then raise exception 'That pool is not for you.'; end if;
  if p_status = 'accepted' then
    if (now() at time zone 'utc') < p.order_date + (select cutoff from settings where id = 1) then
      raise exception 'Orders are still coming in. Confirm the final batch once the pool closes.';
    end if;
  elsif p_status in ('picked_up', 'arriving', 'delivered') then
    if k.delivery_mode <> 'runner' then raise exception 'A ChopPool rider delivers this pool.'; end if;
  elsif p_status <> 'ready' then
    raise exception 'Unknown step.';
  end if;
  update pools set status = p_status,
    accepted_at  = case when p_status = 'accepted'  then coalesce(accepted_at, now()) else accepted_at end,
    ready_at     = case when p_status = 'ready'     then now() else ready_at end,
    picked_up_at = case when p_status = 'picked_up' then now() else picked_up_at end,
    arriving_at  = case when p_status = 'arriving'  then now() else arriving_at end,
    delivered_at = case when p_status = 'delivered' then now() else delivered_at end
  where id = p.id and status not in ('waiting', 'cancelled');
end $$;

create or replace function kitchen_quote(p_token text, p_order uuid, p_price numeric)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_price is null or p_price <= 0 or p_price > 1000 then raise exception 'Enter a price per meal in cedis.'; end if;
  update orders o set quote_price = p_price, status = 'quoted'
  from kitchens k
  where k.token = p_token and k.active and o.kitchen_id = k.id and o.id = p_order and o.status in ('quote_requested', 'quoted');
  if not found then raise exception 'That request can no longer be priced.'; end if;
end $$;

-- Sellers added by customers can correct their own dishes and prices
create or replace function vendor_set_menu(p_token text, p_items jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare k kitchens; it jsonb;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This seller link is not valid.'; end if;
  if not k.added_by_customer then raise exception 'ChopPool manages this menu. Contact the coordinator to change it.'; end if;
  for it in select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) loop
    if it ? 'id' and nullif(it ->> 'id', '') is not null then
      update menu_items set name = coalesce(nullif(trim(it ->> 'name'), ''), name),
        price = coalesce(nullif(it ->> 'price', '')::numeric, price),
        active = coalesce((it ->> 'active')::boolean, true)
      where id = (it ->> 'id')::uuid and kitchen_id = k.id;
    elsif char_length(trim(coalesce(it ->> 'name', ''))) >= 2 and coalesce(nullif(it ->> 'price', '')::numeric, 0) > 0 then
      insert into menu_items (kitchen_id, name, price) values (k.id, trim(it ->> 'name'), (it ->> 'price')::numeric);
    end if;
  end loop;
end $$;

-- ---------------------------------------------------------------------
-- Riders and drop-point hosts
-- ---------------------------------------------------------------------
create or replace function rider_view(p_token text, p_date date)
returns json language plpgsql stable security definer set search_path = public as $$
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
        'site', si.name, 'drop_point', si.drop_point, 'handoff', si.handoff, 'host_label', si.host_label,
        'orders', (select json_agg(json_build_object('code', o.code, 'name', o.customer_name, 'qty', o.qty,
                                                     'item_name', o.item_name, 'collected', o.status = 'collected')
                                   order by o.customer_name)
                   from orders o where o.pool_id = p.id and o.status <> 'cancelled'))
        order by si.name, p.seq)
      from pools p join sites si on si.id = p.site_id join kitchens k on k.id = p.kitchen_id
      where p.rider_id = r.id and p.order_date = p_date and p.status not in ('cancelled', 'waiting')
    ), '[]'::json));
end $$;

create or replace function rider_update(p_token text, p_pool uuid, p_status text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_status not in ('picked_up', 'arriving', 'delivered') then raise exception 'Unknown step.'; end if;
  update pools p set status = p_status,
    picked_up_at = case when p_status = 'picked_up' then now() else p.picked_up_at end,
    arriving_at  = case when p_status = 'arriving'  then now() else p.arriving_at end,
    delivered_at = case when p_status = 'delivered' then now() else p.delivered_at end
  from riders r
  where r.token = p_token and r.active and p.rider_id = r.id and p.id = p_pool;
  if not found then raise exception 'That pool is not assigned to you.'; end if;
end $$;

create or replace function host_view(p_token text, p_date date)
returns json language plpgsql stable security definer set search_path = public as $$
declare si sites;
begin
  select * into si from sites where host_token = p_token and active;
  if not found then raise exception 'This host link is not valid.'; end if;
  return json_build_object(
    'site', json_build_object('name', si.name, 'drop_point', si.drop_point),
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

-- Rider, host or a seller's own runner enters the customer's 4-digit code
create or replace function collect_code(p_token text, p_code text, p_date date)
returns json language plpgsql security definer set search_path = public as $$
declare o orders; who text;
begin
  select o2.* into o from orders o2
    join pools p on p.id = o2.pool_id
    left join riders r on r.id = p.rider_id
    join sites si on si.id = o2.site_id
    join kitchens k on k.id = o2.kitchen_id
   where o2.order_date = p_date and o2.code = trim(p_code) and o2.status in ('pending', 'paid', 'collected')
     and (r.token = p_token or si.host_token = p_token or (k.token = p_token and k.delivery_mode = 'runner'));
  if not found then raise exception 'No order with code % for you today.', p_code; end if;
  if o.status = 'collected' then raise exception 'Code % was already collected.', p_code; end if;
  who := case when exists (select 1 from riders where token = p_token) then 'rider'
              when exists (select 1 from kitchens where token = p_token) then 'runner' else 'host' end;
  update orders set status = 'collected', collected_at = now(), collected_by = who where id = o.id;
  return json_build_object('name', o.customer_name, 'item_name', o.item_name, 'qty', o.qty, 'was_paid', o.status = 'paid');
end $$;

-- ---------------------------------------------------------------------
-- Coordinator helpers
-- ---------------------------------------------------------------------
create or replace function admin_wallets()
returns table (user_id uuid, email text, name text, phone text, balance numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Coordinators only.'; end if;
  return query select pr.user_id, pr.email, pr.name, pr.phone, wallet_balance(pr.user_id) from profiles pr order by pr.email;
end $$;

-- ---------------------------------------------------------------------
-- Public read-only views (no names, phone numbers, WhatsApp numbers or link tokens)
-- ---------------------------------------------------------------------
create or replace view public_sites as
  select id, name, drop_point, handoff, host_label, lat, lng from sites where active and status = 'active';
create or replace view public_menus as
  select id, public_name, tagline, capacity, site_id, added_by_customer from kitchens where active;
create or replace view public_pools as
  select p.id, p.order_date, p.site_id, p.kitchen_id, p.seq, p.status, p.created_at, pool_meals(p.id) as meals
  from pools p where p.status <> 'cancelled';
create or replace view kitchen_load as
  select order_date, kitchen_id, sum(qty)::int as meals from orders where status <> 'cancelled' group by 1, 2;
drop view if exists recent_activity;
create view recent_activity as
  select o.id, o.order_date, o.site_id, o.kitchen_id, o.pool_id, o.item_name, o.qty, o.created_at
  from orders o where o.status not in ('cancelled', 'quote_requested', 'quoted') and o.created_at > now() - interval '6 hours';

-- ---------------------------------------------------------------------
-- Access rules
-- ---------------------------------------------------------------------
alter table settings       enable row level security;
alter table sites          enable row level security;
alter table kitchens       enable row level security;
alter table menu_items     enable row level security;
alter table kitchen_days   enable row level security;
alter table riders         enable row level security;
alter table pools          enable row level security;
alter table orders         enable row level security;
alter table profiles       enable row level security;
alter table wallet_entries enable row level security;
alter table admins         enable row level security;

create policy "read settings"     on settings     for select using (true);
create policy "read menu"         on menu_items   for select using (true);
create policy "read kitchen days" on kitchen_days for select using (true);

create policy "own profile" on profiles for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy "own wallet"  on wallet_entries for select to authenticated using (user_id = auth.uid());

create policy "admin settings" on settings       for all to authenticated using (is_admin()) with check (is_admin());
create policy "admin sites"    on sites          for all to authenticated using (is_admin()) with check (is_admin());
create policy "admin kitchens" on kitchens       for all to authenticated using (is_admin()) with check (is_admin());
create policy "admin menu"     on menu_items     for all to authenticated using (is_admin()) with check (is_admin());
create policy "admin days"     on kitchen_days   for all to authenticated using (is_admin()) with check (is_admin());
create policy "admin riders"   on riders         for all to authenticated using (is_admin()) with check (is_admin());
create policy "admin pools"    on pools          for all to authenticated using (is_admin()) with check (is_admin());
create policy "admin orders"   on orders         for all to authenticated using (is_admin()) with check (is_admin());
create policy "admin profiles" on profiles       for select to authenticated using (is_admin());
create policy "admin wallets"  on wallet_entries for all to authenticated using (is_admin()) with check (is_admin());
create policy "admin list"     on admins         for select to authenticated using (is_admin());
create policy "owner team"     on admins         for all to authenticated using (is_super()) with check (is_super());

grant select on public_sites, public_menus, public_pools, kitchen_load, recent_activity to anon, authenticated;
grant execute on function
  place_order(uuid, uuid, int, text, text, text, text[], text, text, boolean), pay_quote(uuid, text, boolean),
  my_orders(uuid[]), claim_orders(uuid[]), my_wallet(), add_vendor(uuid, text, text, jsonb), housekeeping(),
  kitchen_view(text, date), kitchen_open_day(text, date), kitchen_update(text, uuid, text), kitchen_quote(text, uuid, numeric),
  vendor_set_menu(text, jsonb), rider_view(text, date), rider_update(text, uuid, text), host_view(text, date),
  collect_code(text, text, date), current_order_date(), is_admin(), is_super(), my_role(), claim_owner(), admin_wallets(),
  request_site(text, text, double precision, double precision, text)
  to anon, authenticated;
-- Internal helper: only callable through the functions above
revoke execute on function settle_payment(uuid, text, boolean) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- Removing kitchens and buildings
-- ---------------------------------------------------------------------
alter table kitchens add column if not exists archived boolean not null default false;
alter table sites add column if not exists archived boolean not null default false;

-- Removes a kitchen. If it has past orders it is archived (hidden, history kept); otherwise deleted for good.
create or replace function admin_remove_kitchen(p_id uuid) returns text
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  if exists (select 1 from orders where kitchen_id = p_id) then
    update kitchens set archived = true, active = false where id = p_id;
    return 'archived';
  end if;
  delete from kitchen_days where kitchen_id = p_id;
  delete from pools where kitchen_id = p_id;
  delete from menu_items where kitchen_id = p_id;
  delete from kitchens where id = p_id;
  return 'deleted';
end $$;

-- Removes a building the same way.
create or replace function admin_remove_site(p_id uuid) returns text
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  if exists (select 1 from orders where site_id = p_id) then
    update sites set archived = true, active = false where id = p_id;
    update kitchens set archived = true, active = false where site_id = p_id;
    return 'archived';
  end if;
  update kitchens set archived = true, active = false where site_id = p_id;
  delete from pools where site_id = p_id;
  delete from sites where id = p_id and not exists (select 1 from kitchens where site_id = p_id);
  if found then return 'deleted'; end if;
  update sites set archived = true, active = false where id = p_id;
  return 'archived';
end $$;

grant execute on function admin_remove_kitchen(uuid), admin_remove_site(uuid) to authenticated;

-- ---------------------------------------------------------------------
-- Starter data: EXAMPLES. Replace with your real pilot details.
-- ---------------------------------------------------------------------
insert into settings (id) values (1) on conflict (id) do nothing;

insert into sites (name, drop_point, handoff, host_label, lat, lng) values
  ('Heritage Tower, Ridge', 'Lobby security desk', 'host', 'the security desk in the lobby', 5.5640, -0.2010),
  ('Pent Hostel, Legon', 'Porters'' lodge', 'host', 'the porter on duty', 5.6505, -0.1870),
  ('Avenue Apartments, East Legon', 'Main gate', 'meet_rider', null, 5.6360, -0.1610);

insert into kitchens (name, public_name, tagline, address, whatsapp, capacity) values
  ('Auntie Akos Kitchen', 'Local favourites', 'Ghanaian classics, cooked fresh each morning', 'Osu, Oxford Street', '0240000001', 45),
  ('Green Bowl', 'Fresh bowls', 'Salads, wraps and rice bowls', 'Airport Residential', '0240000002', 30);

insert into menu_items (kitchen_id, name, price, addons)
select k.id, x.name, x.price, x.addons::jsonb from kitchens k join (values
  ('Auntie Akos Kitchen', 'Jollof rice with grilled chicken', 65, '[{"name":"Extra chicken","price":15},{"name":"Extra spicy","price":0},{"name":"No pepper","price":0}]'),
  ('Auntie Akos Kitchen', 'Waakye with egg, gari and shito', 45, '[{"name":"Add wele","price":8},{"name":"No shito","price":0}]'),
  ('Auntie Akos Kitchen', 'Banku with grilled tilapia', 80, '[{"name":"Extra banku","price":5},{"name":"Mild pepper","price":0}]'),
  ('Green Bowl', 'Chicken avocado salad', 70, '[{"name":"Dressing on the side","price":0}]'),
  ('Green Bowl', 'Beef suya wrap', 55, '[{"name":"Extra suya","price":12}]'),
  ('Green Bowl', 'Veggie fried rice bowl', 50, '[{"name":"Add egg","price":5}]')
) as x(kname, name, price, addons) on x.kname = k.name;

insert into riders (name, phone) values ('Rider 1 (example)', '0240000003');

-- The owner (super admin) is set up from the app: open the link + #admin, create your account,
-- and tap "Make me the owner". That only works while no team member exists yet.

-- ---------------------------------------------------------------------
-- RESET (only if you ran an earlier version). Run these lines first.
-- ---------------------------------------------------------------------
-- drop view if exists pool_counts, public_sites, public_menus, public_pools, kitchen_load, recent_activity cascade;
-- drop table if exists wallet_entries, profiles, orders, pools, riders, kitchen_days, menu_items, kitchens, sites, settings, admins cascade;
-- drop function if exists prepare_order, place_order, my_orders cascade;

-- ---------------------------------------------------------------------
-- Version 6 additions (kitchen map pins)
-- ---------------------------------------------------------------------
-- 1) Remove kitchens and buildings
alter table kitchens add column if not exists archived boolean not null default false;
alter table sites add column if not exists archived boolean not null default false;

create or replace function admin_remove_kitchen(p_id uuid) returns text
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  if exists (select 1 from orders where kitchen_id = p_id) then
    update kitchens set archived = true, active = false where id = p_id;
    return 'archived';
  end if;
  delete from kitchen_days where kitchen_id = p_id;
  delete from pools where kitchen_id = p_id;
  delete from menu_items where kitchen_id = p_id;
  delete from kitchens where id = p_id;
  return 'deleted';
end $$;

create or replace function admin_remove_site(p_id uuid) returns text
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  update kitchens set archived = true, active = false where site_id = p_id;
  if exists (select 1 from orders where site_id = p_id) or exists (select 1 from kitchens where site_id = p_id) then
    update sites set archived = true, active = false where id = p_id;
    return 'archived';
  end if;
  delete from pools where site_id = p_id;
  delete from sites where id = p_id;
  return 'deleted';
end $$;

grant execute on function admin_remove_kitchen(uuid), admin_remove_site(uuid) to authenticated;

-- 2) Map pins for kitchens, so customers see kitchens near them
alter table kitchens add column if not exists lat double precision;
alter table kitchens add column if not exists lng double precision;

create or replace view public_menus as
  select id, public_name, tagline, capacity, site_id, added_by_customer, lat, lng from kitchens where active;
grant select on public_menus to anon, authenticated;

-- Sellers added by customers take their building's pin
update kitchens k set lat = s.lat, lng = s.lng from sites s
 where k.site_id = s.id and k.lat is null;

create or replace function add_vendor(p_site uuid, p_name text, p_whatsapp text, p_items jsonb)
returns json language plpgsql security definer set search_path = public as $$
declare k kitchens; si sites; v_wa text := regexp_replace(coalesce(p_whatsapp, ''), '\D', '', 'g'); it jsonb; n int := 0;
begin
  select * into si from sites where id = p_site and active and status = 'active';
  if not found then raise exception 'Pick your drop point first.'; end if;
  if char_length(trim(coalesce(p_name, ''))) < 2 then raise exception 'Add the seller''s name.'; end if;
  if v_wa !~ '^0[0-9]{9}$' then raise exception 'Enter the seller''s 10-digit WhatsApp number, like 024 123 4567.'; end if;
  if (select count(*) from kitchens where site_id = p_site and created_at > now() - interval '1 day') >= 10 then
    raise exception 'Too many sellers were added here today. Ask the ChopPool team to help.';
  end if;
  insert into kitchens (name, public_name, tagline, whatsapp, capacity, site_id, added_by_customer, added_by, lat, lng)
  values (trim(p_name), trim(p_name), 'Added by a customer', v_wa, 30, p_site, true, auth.uid(), si.lat, si.lng)
  returning * into k;
  for it in select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) loop
    if char_length(trim(coalesce(it ->> 'name', ''))) >= 2 and coalesce((it ->> 'price')::numeric, 0) > 0 then
      insert into menu_items (kitchen_id, name, price) values (k.id, trim(it ->> 'name'), (it ->> 'price')::numeric);
      n := n + 1;
    end if;
  end loop;
  if n = 0 then raise exception 'Add at least one dish with its price.'; end if;
  return json_build_object('id', k.id, 'token', k.token, 'whatsapp', k.whatsapp, 'name', k.public_name);
end $$;

-- Example kitchens get example pins (Osu and Airport Residential). Change them in the app.
update kitchens set lat = 5.5560, lng = -0.1820 where name = 'Auntie Akos Kitchen' and lat is null;
update kitchens set lat = 5.6010, lng = -0.1780 where name = 'Green Bowl' and lat is null;

notify pgrst, 'reload schema';

-- =====================================================================
-- Update 7 (also shipped as update-7.sql)
-- =====================================================================
-- ChopPool update 7: distance-based delivery pricing + customer account counts for the owner
-- Paste into Supabase > SQL Editor > New query, then Run. Safe to run more than once.

-- 1. Pricing settings: base fare + rate per km (road km = straight line x 1.3)
alter table settings add column if not exists base_fare numeric not null default 20;
alter table settings add column if not exists per_km numeric not null default 6;

-- Straight-line distance in metres between two pins
create or replace function dist_m(lat1 float8, lng1 float8, lat2 float8, lng2 float8) returns numeric
language sql immutable as $$
  select (6371000 * 2 * asin(sqrt(
    power(sin(radians(lat2 - lat1) / 2), 2) +
    cos(radians(lat1)) * cos(radians(lat2)) * power(sin(radians(lng2 - lng1) / 2), 2))))::numeric;
$$;

-- Estimated rider trip cost for a pool: kitchen pin to building pin.
-- Customer-added sellers sit at their building. No pins = the flat trip cost.
create or replace function pool_trip(p uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select case
    when coalesce(k.lat, case when k.added_by_customer then st.lat end) is null or st.lat is null then s.trip_cost
    else round(s.base_fare + s.per_km * dist_m(
           coalesce(k.lat, case when k.added_by_customer then st.lat end),
           coalesce(k.lng, case when k.added_by_customer then st.lng end),
           st.lat, st.lng) / 1000 * 1.3)
  end
  from pools pl join kitchens k on k.id = pl.kitchen_id join sites st on st.id = pl.site_id cross join settings s
  where pl.id = p and s.id = 1;
$$;

-- Delivery share per meal for a given trip cost
create or replace function fee_for(p_meals int, p_trip numeric) returns numeric
language sql stable security definer set search_path = public as $$
  select case when p_meals <= 0 then s.max_fee
              else least(s.max_fee, ceil(coalesce(p_trip, s.trip_cost) / p_meals * 2) / 2) end
  from settings s where s.id = 1;
$$;

-- Wallet cashback now uses each pool's own trip cost
create or replace function wallet_balance(p_user uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select round(
    coalesce((select sum(amount) from wallet_entries where user_id = p_user), 0) +
    coalesce((select sum(greatest(0, (o.max_fee - fee_for(pool_meals(o.pool_id), pool_trip(o.pool_id))) * o.qty))
              from orders o join pools p on p.id = o.pool_id cross join settings s
              where s.id = 1 and o.user_id = p_user and o.status in ('paid', 'collected')
                and p.status <> 'cancelled'
                and (now() at time zone 'utc') >= o.order_date + s.cutoff), 0), 2);
$$;

create or replace function my_wallet() returns json
language plpgsql stable security definer set search_path = public as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'Sign in to see your wallet.'; end if;
  return json_build_object(
    'balance', wallet_balance(v_uid),
    'entries', coalesce((select json_agg(x order by x.at desc) from (
        select created_at as at, amount, reason from wallet_entries where user_id = v_uid
        union all
        select o.order_date + s.cutoff, round((o.max_fee - fee_for(pool_meals(o.pool_id), pool_trip(o.pool_id))) * o.qty, 2),
               'Delivery cashback, code ' || o.code
        from orders o join pools p on p.id = o.pool_id cross join settings s
        where s.id = 1 and o.user_id = v_uid and o.status in ('paid', 'collected') and p.status <> 'cancelled'
          and (now() at time zone 'utc') >= o.order_date + s.cutoff
          and o.max_fee > fee_for(pool_meals(o.pool_id), pool_trip(o.pool_id))
        order by 1 desc limit 30) x), '[]'::json));
end $$;

-- 2. Owner only: how many customers have accounts, and how many ordered in the last 30 days
create or replace function admin_account_stats() returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_super() then raise exception 'Only the owner can see this.'; end if;
  return json_build_object(
    'accounts', (select count(*) from auth.users u where lower(u.email) not in (select email from admins)),
    'active', (select count(distinct o.user_id) from orders o where o.user_id is not null and o.status <> 'cancelled'
                 and o.created_at > now() - interval '30 days'));
end $$;

grant execute on function pool_trip(uuid) to anon, authenticated;
grant execute on function fee_for(int, numeric) to anon, authenticated;
grant execute on function admin_account_stats() to authenticated;

notify pgrst, 'reload schema';

-- =====================================================================
-- Update 8 (also shipped as update-8.sql)
-- =====================================================================
-- ChopPool update 8: clearer special requests, sellers can decline them, full bill for customers
-- Paste into Supabase > SQL Editor > New query, then Run. Safe to run more than once.

-- 1. Seller page: show the meal and its menu price next to each special request
create or replace function kitchen_view(p_token text, p_date date)
returns json language plpgsql volatile security definer set search_path = public as $$
declare k kitchens;
begin
  perform housekeeping();
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This seller link is not valid. Ask ChopPool for a new one.'; end if;
  return json_build_object(
    'kitchen', json_build_object('name', k.name, 'public_name', k.public_name, 'capacity', k.capacity,
                                 'delivery_mode', k.delivery_mode, 'added_by_customer', k.added_by_customer,
                                 'open', kitchen_is_open(k.id, p_date)),
    'menu', coalesce((select json_agg(json_build_object('id', id, 'name', name, 'price', price) order by name)
                      from menu_items where kitchen_id = k.id and active), '[]'::json),
    'pools', coalesce((
      select json_agg(json_build_object(
        'id', p.id, 'seq', p.seq, 'status', p.status, 'site', si.name, 'drop_point', si.drop_point,
        'handoff', si.handoff, 'host_label', si.host_label,
        'orders', (select json_agg(json_build_object('id', o.id, 'code', o.code, 'qty', o.qty, 'item_name', o.item_name,
                                                     'unit_price', o.unit_price, 'addons_total', o.addons_total,
                                                     'addons', o.addons, 'note', o.note, 'special_request', o.special_request,
                                                     'quote_price', o.quote_price, 'status', o.status,
                                                     'paid', o.status in ('paid', 'collected'), 'collected', o.status = 'collected')
                                   order by o.code)
                   from orders o where o.pool_id = p.id and o.status <> 'cancelled'))
        order by si.name, p.seq)
      from pools p join sites si on si.id = p.site_id
      where p.kitchen_id = k.id and p.order_date = p_date and p.status <> 'cancelled' and pool_meals(p.id) > 0
    ), '[]'::json));
end $$;

-- 2. Seller declines a special request (only while it's unpaid). Nothing is charged.
create or replace function kitchen_decline(p_token text, p_order uuid, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
begin
  update orders o set status = 'cancelled',
         cancel_reason = 'The seller can''t do this request' || coalesce(': ' || nullif(left(trim(p_reason), 120), ''), '')
  from kitchens k
  where k.token = p_token and k.active and o.kitchen_id = k.id and o.id = p_order and o.status in ('quote_requested', 'quoted');
  if not found then raise exception 'That request has already been paid or closed.'; end if;
end $$;

-- 3. Customer orders now include what's needed for the full bill
drop function if exists my_orders(uuid[]);
create function my_orders(p_ids uuid[])
returns table (id uuid, order_date date, code text, status text, qty int, item_name text, site_id uuid,
               kitchen_id uuid, pool_seq int, pool_status text, special_request text, quote_price numeric,
               amount_due numeric, cancel_reason text, unit_price numeric, addons jsonb, addons_total numeric,
               max_fee numeric, service_fee numeric, wallet_used numeric)
language sql stable security definer set search_path = public as $$
  select o.id, o.order_date, o.code, o.status, o.qty, o.item_name, o.site_id, o.kitchen_id, p.seq, p.status,
         o.special_request, o.quote_price,
         (coalesce(o.quote_price, o.unit_price) + o.addons_total) * o.qty + o.max_fee * o.qty + o.service_fee - o.wallet_used,
         o.cancel_reason, o.unit_price, o.addons, o.addons_total, o.max_fee, o.service_fee, o.wallet_used
  from orders o join pools p on p.id = o.pool_id
  where (o.id = any(p_ids) or (auth.uid() is not null and o.user_id = auth.uid()))
    and o.order_date >= (now() at time zone 'utc')::date - 1
  order by o.created_at desc;
$$;

grant execute on function kitchen_view(text, date), kitchen_decline(text, uuid, text), my_orders(uuid[]) to anon, authenticated;

notify pgrst, 'reload schema';

-- =====================================================================
-- Update 9 (also shipped as update-9.sql)
-- =====================================================================
-- ChopPool update 9: each order is charged the pool's delivery fee by distance (capped at the maximum),
-- not the full maximum. It's the most they'll pay; cashback returns the difference as the pool fills.
-- Paste into Supabase > SQL Editor > New query, then Run. Run update-7.sql first. Safe to run more than once.

create or replace function place_order(p_site uuid, p_item uuid, p_qty int, p_name text, p_phone text, p_ref text,
                                       p_addons text[] default '{}', p_note text default null,
                                       p_special text default null, p_use_wallet boolean default false)
returns json language plpgsql security definer set search_path = public as $$
declare
  s settings; m menu_items; k kitchens; si sites; pl pools;
  d date := current_order_date();
  v_load int; v_code text; v_id uuid; v_add jsonb; v_add_total numeric; v_special text; v_pay json;
  v_open boolean;
begin
  perform housekeeping();
  select * into s from settings where id = 1;
  select * into m from menu_items where id = p_item and active;
  if not found then raise exception 'That dish is no longer available.'; end if;
  select * into k from kitchens where id = m.kitchen_id and active;
  if not found then raise exception 'That seller is not taking orders.'; end if;
  select * into si from sites where id = p_site and active;
  if not found then raise exception 'That drop point is not active.'; end if;
  if k.site_id is not null and k.site_id <> si.id then raise exception 'That seller only delivers to another drop point.'; end if;
  if p_qty is null or p_qty < 1 or p_qty > least(5, s.max_meals) then raise exception 'Choose between 1 and 5 meals.'; end if;

  v_special := nullif(trim(coalesce(p_special, '')), '');
  if v_special is not null and d = (now() at time zone 'utc')::date and (now() at time zone 'utc')::time >= s.special_cutoff then
    raise exception 'Special requests close at %. You can still order from the menu.', to_char(s.special_cutoff, 'HH24:MI');
  end if;

  select coalesce(jsonb_agg(a), '[]'::jsonb), coalesce(sum((a ->> 'price')::numeric), 0)
    into v_add, v_add_total
  from jsonb_array_elements(m.addons) a where a ->> 'name' = any(coalesce(p_addons, '{}'));

  perform pg_advisory_xact_lock(hashtext('cp' || k.id::text || d::text));

  select coalesce(sum(qty), 0) into v_load from orders where kitchen_id = k.id and order_date = d and status <> 'cancelled';
  if v_load + p_qty > k.capacity then raise exception 'This menu is fully booked for today. Try another one.'; end if;

  v_open := kitchen_is_open(k.id, d);
  if not v_open then
    if exists (select 1 from pools where kitchen_id = k.id and order_date = d and status = 'waiting') then
      raise exception '% has not confirmed today yet. Try again in a few minutes.', k.public_name;
    end if;
    insert into pools (order_date, site_id, kitchen_id, seq, status)
    values (d, si.id, k.id, coalesce((select max(seq) from pools where order_date = d and site_id = si.id and kitchen_id = k.id), 0) + 1, 'waiting')
    returning * into pl;
  else
    select p.* into pl from pools p
     where p.order_date = d and p.site_id = si.id and p.kitchen_id = k.id and p.status = 'collecting'
       and pool_meals(p.id) + p_qty <= s.max_meals
     order by p.seq limit 1;
    if not found then
      insert into pools (order_date, site_id, kitchen_id, seq)
      values (d, si.id, k.id, coalesce((select max(seq) from pools where order_date = d and site_id = si.id and kitchen_id = k.id), 0) + 1)
      returning * into pl;
    end if;
  end if;

  loop
    v_code := (1000 + floor(random() * 9000))::int::text;
    exit when not exists (select 1 from orders where order_date = d and code = v_code);
  end loop;

  insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                      addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status)
  values (d, pl.id, si.id, k.id, m.id, auth.uid(), m.name, m.price, p_qty, v_add, v_add_total,
          nullif(trim(coalesce(p_note, '')), ''), v_special, trim(p_name), regexp_replace(p_phone, '\D', '', 'g'),
          v_code, fee_for(pool_meals(pl.id) + p_qty, pool_trip(pl.id)), s.service_fee, case when v_special is null then 'pending' else 'quote_requested' end)
  returning id into v_id;

  if v_special is null then
    v_pay := settle_payment(v_id, p_ref, p_use_wallet);
  end if;

  return json_build_object('id', v_id, 'code', v_code, 'order_date', d, 'pool_seq', pl.seq, 'pool_status', pl.status,
    'meals', pool_meals(pl.id), 'status', (select status from orders where id = v_id), 'payment', v_pay);
end $$;

notify pgrst, 'reload schema';

-- =====================================================================
-- Update 10 (also shipped as update-10.sql)
-- =====================================================================
-- ChopPool update 10: payment details, customer cancellations, full delivery at checkout + cashback (also for guests)
-- Paste into Supabase > SQL Editor > New query, then Run. Run update-7 and update-8 first. Safe to run more than once.
-- (You can skip update-9: this replaces it.)

-- 1. MoMo network for the payment instructions
alter table settings add column if not exists momo_network text not null default 'MTN';

-- 2. Checkout charges FULL delivery: the lower of the max fee per meal and the whole trip cost by distance.
--    After the cut-off, everyone gets back what the pool saved, as wallet cashback.
create or replace function place_order(p_site uuid, p_item uuid, p_qty int, p_name text, p_phone text, p_ref text,
                                       p_addons text[] default '{}', p_note text default null,
                                       p_special text default null, p_use_wallet boolean default false)
returns json language plpgsql security definer set search_path = public as $$
declare
  s settings; m menu_items; k kitchens; si sites; pl pools;
  d date := current_order_date();
  v_load int; v_code text; v_id uuid; v_add jsonb; v_add_total numeric; v_special text; v_pay json;
  v_open boolean;
begin
  perform housekeeping();
  select * into s from settings where id = 1;
  select * into m from menu_items where id = p_item and active;
  if not found then raise exception 'That dish is no longer available.'; end if;
  select * into k from kitchens where id = m.kitchen_id and active;
  if not found then raise exception 'That seller is not taking orders.'; end if;
  select * into si from sites where id = p_site and active;
  if not found then raise exception 'That drop point is not active.'; end if;
  if k.site_id is not null and k.site_id <> si.id then raise exception 'That seller only delivers to another drop point.'; end if;
  if p_qty is null or p_qty < 1 or p_qty > least(5, s.max_meals) then raise exception 'Choose between 1 and 5 meals.'; end if;

  v_special := nullif(trim(coalesce(p_special, '')), '');
  if v_special is not null and d = (now() at time zone 'utc')::date and (now() at time zone 'utc')::time >= s.special_cutoff then
    raise exception 'Special requests close at %. You can still order from the menu.', to_char(s.special_cutoff, 'HH24:MI');
  end if;

  select coalesce(jsonb_agg(a), '[]'::jsonb), coalesce(sum((a ->> 'price')::numeric), 0)
    into v_add, v_add_total
  from jsonb_array_elements(m.addons) a where a ->> 'name' = any(coalesce(p_addons, '{}'));

  perform pg_advisory_xact_lock(hashtext('cp' || k.id::text || d::text));

  select coalesce(sum(qty), 0) into v_load from orders where kitchen_id = k.id and order_date = d and status <> 'cancelled';
  if v_load + p_qty > k.capacity then raise exception 'This menu is fully booked for today. Try another one.'; end if;

  v_open := kitchen_is_open(k.id, d);
  if not v_open then
    if exists (select 1 from pools where kitchen_id = k.id and order_date = d and status = 'waiting') then
      raise exception '% has not confirmed today yet. Try again in a few minutes.', k.public_name;
    end if;
    insert into pools (order_date, site_id, kitchen_id, seq, status)
    values (d, si.id, k.id, coalesce((select max(seq) from pools where order_date = d and site_id = si.id and kitchen_id = k.id), 0) + 1, 'waiting')
    returning * into pl;
  else
    select p.* into pl from pools p
     where p.order_date = d and p.site_id = si.id and p.kitchen_id = k.id and p.status = 'collecting'
       and pool_meals(p.id) + p_qty <= s.max_meals
     order by p.seq limit 1;
    if not found then
      insert into pools (order_date, site_id, kitchen_id, seq)
      values (d, si.id, k.id, coalesce((select max(seq) from pools where order_date = d and site_id = si.id and kitchen_id = k.id), 0) + 1)
      returning * into pl;
    end if;
  end if;

  loop
    v_code := (1000 + floor(random() * 9000))::int::text;
    exit when not exists (select 1 from orders where order_date = d and code = v_code);
  end loop;

  insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                      addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status)
  values (d, pl.id, si.id, k.id, m.id, auth.uid(), m.name, m.price, p_qty, v_add, v_add_total,
          nullif(trim(coalesce(p_note, '')), ''), v_special, trim(p_name), regexp_replace(p_phone, '\D', '', 'g'),
          v_code, fee_for(1, pool_trip(pl.id)), s.service_fee, case when v_special is null then 'pending' else 'quote_requested' end)
  returning id into v_id;

  if v_special is null then
    v_pay := settle_payment(v_id, p_ref, p_use_wallet);
  end if;

  return json_build_object('id', v_id, 'code', v_code, 'order_date', d, 'pool_seq', pl.seq, 'pool_status', pl.status,
    'meals', pool_meals(pl.id), 'status', (select status from orders where id = v_id), 'payment', v_pay);
end $$;

-- 3. Customers cancel before the cut-off. The order id is the customer's own receipt (same as viewing it).
--    Wallet money goes straight back to the wallet. A confirmed MoMo payment goes to the wallet, or is flagged
--    for a MoMo refund if they ask (or have no account). A MoMo payment still being checked is flagged for the team.
create or replace function cancel_order(p_order uuid, p_reason text, p_refund text default 'wallet')
returns json language plpgsql security definer set search_path = public as $$
declare o orders; s settings; v_total numeric; v_momo numeric; v_credit numeric := 0; v_to text;
begin
  select * into s from settings where id = 1;
  select * into o from orders where id = p_order for update;
  if not found then raise exception 'Order not found.'; end if;
  if o.user_id is not null and o.user_id is distinct from auth.uid() then raise exception 'Sign in with the account that placed this order.'; end if;
  if o.status not in ('pending', 'paid', 'quote_requested', 'quoted') then raise exception 'This order can no longer be cancelled.'; end if;
  if (now() at time zone 'utc') >= o.order_date + s.cutoff then
    raise exception 'Orders close at %. The kitchen is already cooking, so it can''t be cancelled now.', to_char(s.cutoff, 'HH24:MI');
  end if;

  v_total := (coalesce(o.quote_price, o.unit_price) + o.addons_total) * o.qty + o.max_fee * o.qty + o.service_fee;
  v_momo := greatest(0, v_total - o.wallet_used);

  if o.status in ('quote_requested', 'quoted') then
    v_to := 'nothing';                                         -- not paid yet
  elsif o.status = 'paid' and v_momo > 0 and o.user_id is not null and coalesce(p_refund, 'wallet') = 'wallet' then
    v_credit := v_momo; v_to := 'wallet';
  elsif v_momo > 0 then
    v_to := 'momo';                                            -- team refunds (or checks) the MoMo payment
  else
    v_to := 'wallet';
  end if;
  v_credit := v_credit + o.wallet_used;

  update orders set status = 'cancelled',
         cancel_reason = 'You cancelled' || coalesce(' (' || nullif(left(trim(p_reason), 80), '') || ')', ''),
         refund_needed = (v_to = 'momo')
  where id = o.id;

  if v_credit > 0 and o.user_id is not null then
    insert into wallet_entries (user_id, amount, reason, order_id)
    values (o.user_id, v_credit, 'Refund: cancelled order ' || o.code, o.id);
  end if;

  -- A pool nobody is left in shouldn't keep waiting for the seller
  update pools set status = 'cancelled' where id = o.pool_id and status = 'waiting' and pool_meals(id) = 0;

  return json_build_object('refund', v_to, 'wallet_credit', case when o.user_id is not null then v_credit else 0 end, 'momo', case when v_to = 'momo' then v_momo else 0 end);
end $$;

-- 4. Orders show the delivery saved so far (the cashback), so guests can see what they'd keep with an account
drop function if exists my_orders(uuid[]);
create function my_orders(p_ids uuid[])
returns table (id uuid, order_date date, code text, status text, qty int, item_name text, site_id uuid,
               kitchen_id uuid, pool_seq int, pool_status text, special_request text, quote_price numeric,
               amount_due numeric, cancel_reason text, unit_price numeric, addons jsonb, addons_total numeric,
               max_fee numeric, service_fee numeric, wallet_used numeric, saving numeric, has_account boolean,
               refund_needed boolean)
language sql stable security definer set search_path = public as $$
  select o.id, o.order_date, o.code, o.status, o.qty, o.item_name, o.site_id, o.kitchen_id, p.seq, p.status,
         o.special_request, o.quote_price,
         (coalesce(o.quote_price, o.unit_price) + o.addons_total) * o.qty + o.max_fee * o.qty + o.service_fee - o.wallet_used,
         o.cancel_reason, o.unit_price, o.addons, o.addons_total, o.max_fee, o.service_fee, o.wallet_used,
         case when o.status in ('pending', 'paid', 'collected') and p.status <> 'cancelled'
              then round(greatest(0, (o.max_fee - fee_for(pool_meals(o.pool_id), pool_trip(o.pool_id))) * o.qty), 2) else 0 end,
         o.user_id is not null, o.refund_needed
  from orders o join pools p on p.id = o.pool_id
  where (o.id = any(p_ids) or (auth.uid() is not null and o.user_id = auth.uid()))
    and o.order_date >= (now() at time zone 'utc')::date - 1
  order by o.created_at desc;
$$;

grant execute on function cancel_order(uuid, text, text), my_orders(uuid[]) to anon, authenticated;

notify pgrst, 'reload schema';

-- =====================================================================
-- Update 11 (pool numbering)
-- =====================================================================
-- Pool numbers count live pools only (cancelled pools no longer use up numbers)
alter table pools drop constraint if exists pools_order_date_site_id_kitchen_id_seq_key;

create or replace function place_order(p_site uuid, p_item uuid, p_qty int, p_name text, p_phone text, p_ref text,
                                       p_addons text[] default '{}', p_note text default null,
                                       p_special text default null, p_use_wallet boolean default false)
returns json language plpgsql security definer set search_path = public as $$
declare
  s settings; m menu_items; k kitchens; si sites; pl pools;
  d date := current_order_date();
  v_load int; v_code text; v_id uuid; v_add jsonb; v_add_total numeric; v_special text; v_pay json;
  v_open boolean;
begin
  perform housekeeping();
  select * into s from settings where id = 1;
  select * into m from menu_items where id = p_item and active;
  if not found then raise exception 'That dish is no longer available.'; end if;
  select * into k from kitchens where id = m.kitchen_id and active;
  if not found then raise exception 'That seller is not taking orders.'; end if;
  select * into si from sites where id = p_site and active;
  if not found then raise exception 'That drop point is not active.'; end if;
  if k.site_id is not null and k.site_id <> si.id then raise exception 'That seller only delivers to another drop point.'; end if;
  if p_qty is null or p_qty < 1 or p_qty > least(5, s.max_meals) then raise exception 'Choose between 1 and 5 meals.'; end if;

  v_special := nullif(trim(coalesce(p_special, '')), '');
  if v_special is not null and d = (now() at time zone 'utc')::date and (now() at time zone 'utc')::time >= s.special_cutoff then
    raise exception 'Special requests close at %. You can still order from the menu.', to_char(s.special_cutoff, 'HH24:MI');
  end if;

  select coalesce(jsonb_agg(a), '[]'::jsonb), coalesce(sum((a ->> 'price')::numeric), 0)
    into v_add, v_add_total
  from jsonb_array_elements(m.addons) a where a ->> 'name' = any(coalesce(p_addons, '{}'));

  perform pg_advisory_xact_lock(hashtext('cp' || k.id::text || d::text));

  select coalesce(sum(qty), 0) into v_load from orders where kitchen_id = k.id and order_date = d and status <> 'cancelled';
  if v_load + p_qty > k.capacity then raise exception 'This menu is fully booked for today. Try another one.'; end if;

  v_open := kitchen_is_open(k.id, d);
  if not v_open then
    if exists (select 1 from pools where kitchen_id = k.id and order_date = d and status = 'waiting') then
      raise exception '% has not confirmed today yet. Try again in a few minutes.', k.public_name;
    end if;
    insert into pools (order_date, site_id, kitchen_id, seq, status)
    values (d, si.id, k.id, coalesce((select max(seq) from pools where order_date = d and site_id = si.id and kitchen_id = k.id and status <> 'cancelled'), 0) + 1, 'waiting')
    returning * into pl;
  else
    select p.* into pl from pools p
     where p.order_date = d and p.site_id = si.id and p.kitchen_id = k.id and p.status = 'collecting'
       and pool_meals(p.id) + p_qty <= s.max_meals
     order by p.seq limit 1;
    if not found then
      insert into pools (order_date, site_id, kitchen_id, seq)
      values (d, si.id, k.id, coalesce((select max(seq) from pools where order_date = d and site_id = si.id and kitchen_id = k.id and status <> 'cancelled'), 0) + 1)
      returning * into pl;
    end if;
  end if;

  loop
    v_code := (1000 + floor(random() * 9000))::int::text;
    exit when not exists (select 1 from orders where order_date = d and code = v_code);
  end loop;

  insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                      addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status)
  values (d, pl.id, si.id, k.id, m.id, auth.uid(), m.name, m.price, p_qty, v_add, v_add_total,
          nullif(trim(coalesce(p_note, '')), ''), v_special, trim(p_name), regexp_replace(p_phone, '\D', '', 'g'),
          v_code, fee_for(1, pool_trip(pl.id)), s.service_fee, case when v_special is null then 'pending' else 'quote_requested' end)
  returning id into v_id;

  if v_special is null then
    v_pay := settle_payment(v_id, p_ref, p_use_wallet);
  end if;

  return json_build_object('id', v_id, 'code', v_code, 'order_date', d, 'pool_seq', pl.seq, 'pool_status', pl.status,
    'meals', pool_meals(pl.id), 'status', (select status from orders where id = v_id), 'payment', v_pay);
end $$;

-- Renumber today's and future live pools 1, 2, 3...
with r as (
  select id, row_number() over (partition by order_date, site_id, kitchen_id order by seq, created_at) as rn
  from pools where status <> 'cancelled' and order_date >= (now() at time zone 'utc')::date)
update pools p set seq = r.rn from r where p.id = r.id and p.seq <> r.rn;

-- =====================================================================
-- Update 12 (payment options, rider dates, dish pictures)
-- =====================================================================
-- Several payment options (owner manages them; customers see the active ones)
create table if not exists payment_methods (
  id uuid primary key default gen_random_uuid(),
  network text not null default 'MTN',
  number text not null,
  name text not null,
  is_main boolean not null default false,
  active boolean not null default true,
  sort int not null default 0,
  created_at timestamptz not null default now()
);
alter table payment_methods enable row level security;
drop policy if exists "read pay methods" on payment_methods;
create policy "read pay methods" on payment_methods for select using (active or is_admin());
drop policy if exists "owner pay methods" on payment_methods;
create policy "owner pay methods" on payment_methods for all to authenticated using (is_super()) with check (is_super());
grant select on payment_methods to anon, authenticated;
grant insert, update, delete on payment_methods to authenticated;
-- First option = the MoMo details already saved in settings
insert into payment_methods (network, number, name, is_main, sort)
select coalesce(momo_network, 'MTN'), momo_number, momo_name, true, 1 from settings
where id = 1 and not exists (select 1 from payment_methods);

-- Date added, shown on each rider
alter table riders add column if not exists created_at timestamptz not null default now();

-- Dish pictures: blank = chosen automatically from the dish name
alter table menu_items add column if not exists icon text;

-- Most-ordered dishes (counts only, no customer details): each kitchen shows its top dish
create or replace view dish_popularity as
  select item_id, sum(qty)::int as n from orders
  where status <> 'cancelled' and created_at > now() - interval '60 days' group by item_id;
grant select on dish_popularity to anon, authenticated;

-- =====================================================================
-- Update 13 (listing, rider sign-up, scores, push)
-- =====================================================================
-- ===== Batch B: sellers list themselves, riders apply, ratings from real orders, push alerts =====

-- Sellers added by customers can ask to be listed for free
alter table kitchens add column if not exists listing_status text not null default 'none';   -- none | pending | approved | declined
alter table kitchens add column if not exists listing jsonb;                                    -- what the seller sent
alter table kitchens add column if not exists listing_requested_at timestamptz;

create or replace function vendor_request_listing(p_token text, p_listing jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare k kitchens;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This seller link is not valid.'; end if;
  if not k.added_by_customer or k.listing_status = 'approved' then raise exception 'You are already listed on ChopPool.'; end if;
  if length(coalesce(p_listing ->> 'name', '')) < 2 then raise exception 'Add your business name.'; end if;
  if (p_listing ->> 'lat') is null then raise exception 'Set your location on the map.'; end if;
  update kitchens set listing = p_listing, listing_status = 'pending', listing_requested_at = now() where id = k.id;
end $$;
grant execute on function vendor_request_listing(text, jsonb) to anon, authenticated;

create or replace function kitchen_view(p_token text, p_date date)
returns json language plpgsql volatile security definer set search_path = public as $$
declare k kitchens;
begin
  perform housekeeping();
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This seller link is not valid. Ask ChopPool for a new one.'; end if;
  return json_build_object(
    'kitchen', json_build_object('name', k.name, 'public_name', k.public_name, 'capacity', k.capacity,
                                 'delivery_mode', k.delivery_mode, 'added_by_customer', k.added_by_customer,
                                 'open', kitchen_is_open(k.id, p_date), 'listing_status', k.listing_status, 'listing', k.listing),
    'menu', coalesce((select json_agg(json_build_object('id', id, 'name', name, 'price', price) order by name)
                      from menu_items where kitchen_id = k.id and active), '[]'::json),
    'pools', coalesce((
      select json_agg(json_build_object(
        'id', p.id, 'seq', p.seq, 'status', p.status, 'site', si.name, 'drop_point', si.drop_point,
        'handoff', si.handoff, 'host_label', si.host_label,
        'orders', (select json_agg(json_build_object('id', o.id, 'code', o.code, 'qty', o.qty, 'item_name', o.item_name,
                                                     'unit_price', o.unit_price, 'addons_total', o.addons_total,
                                                     'addons', o.addons, 'note', o.note, 'special_request', o.special_request,
                                                     'quote_price', o.quote_price, 'status', o.status,
                                                     'paid', o.status in ('paid', 'collected'), 'collected', o.status = 'collected')
                                   order by o.code)
                   from orders o where o.pool_id = p.id and o.status <> 'cancelled'))
        order by si.name, p.seq)
      from pools p join sites si on si.id = p.site_id
      where p.kitchen_id = k.id and p.order_date = p_date and p.status <> 'cancelled' and pool_meals(p.id) > 0
    ), '[]'::json));
end $$;

-- Riders apply themselves; the team approves
alter table riders add column if not exists status text not null default 'approved';           -- pending | approved | declined
alter table riders add column if not exists bike text;
alter table riders add column if not exists area text;
alter table riders add column if not exists momo text;

create or replace function rider_apply(p_name text, p_phone text, p_bike text, p_area text, p_momo text)
returns void language plpgsql security definer set search_path = public as $$
declare v_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
begin
  if length(trim(coalesce(p_name, ''))) < 2 then raise exception 'Add your full name.'; end if;
  if v_phone !~ '^0\d{9}$' then raise exception 'Enter your 10-digit phone number, like 024 123 4567.'; end if;
  if exists (select 1 from riders where regexp_replace(coalesce(phone, ''), '\D', '', 'g') = v_phone) then raise exception 'This phone number has already applied.'; end if;
  if (select count(*) from riders where status = 'pending' and created_at > now() - interval '1 day') > 50 then raise exception 'Too many applications today. Please try tomorrow.'; end if;
  insert into riders (name, phone, bike, area, momo, status, active)
  values (left(trim(p_name), 60), v_phone, left(trim(coalesce(p_bike, '')), 60), left(trim(coalesce(p_area, '')), 60), left(regexp_replace(coalesce(p_momo, ''), '[^0-9 ]', '', 'g'), 20), 'pending', false);
end $$;
grant execute on function rider_apply(text, text, text, text, text) to anon, authenticated;

-- Kitchen scores from real orders only (last 90 days). Counts and percentages, no customer details.
create or replace view kitchen_scores as
  with p as (
    select pl.kitchen_id, pl.id, pl.status, pl.delivered_at, pl.order_date,
           exists (select 1 from orders o where o.pool_id = pl.id and o.cancel_reason in ('The seller did not confirm in time') ) as no_show
    from pools pl where pl.order_date > (now() at time zone 'utc')::date - 90),
  o as (select kitchen_id, phone, count(*) as n from orders where status in ('paid', 'collected') and order_date > (now() at time zone 'utc')::date - 90 group by 1, 2)
  select k.id as kitchen_id,
    coalesce((select sum(n) from o where o.kitchen_id = k.id), 0)::int as orders,
    (select round(100.0 * count(*) filter (where p.delivered_at <= (p.order_date + s.delivery_time + interval '15 minutes')) / nullif(count(*) filter (where p.delivered_at is not null), 0))
       from p cross join settings s where s.id = 1 and p.kitchen_id = k.id)::int as on_time,
    (select round(100.0 * count(*) filter (where p.status <> 'cancelled') / nullif(count(*) filter (where p.status <> 'cancelled' or p.no_show), 0)) from p where p.kitchen_id = k.id)::int as reliable,
    (select round(100.0 * count(*) filter (where o.n >= 2) / nullif(count(*), 0)) from o where o.kitchen_id = k.id)::int as come_back
  from kitchens k where k.active and not k.archived;
grant select on kitchen_scores to anon, authenticated;

-- Which kitchens each building orders from (counts only): used to show a building its own favourites first
create or replace view site_kitchen_counts as
  select site_id, kitchen_id, sum(qty)::int as n from orders
  where status <> 'cancelled' and order_date > (now() at time zone 'utc')::date - 60 group by 1, 2;
grant select on site_kitchen_counts to anon, authenticated;

-- Push alerts: each phone that switches alerts on, and what it wants to hear about
create table if not exists push_subs (
  endpoint text primary key,
  p256dh text not null,
  auth text not null,
  user_id uuid,
  order_ids uuid[] not null default '{}',
  kitchen_id uuid references kitchens(id) on delete cascade,
  rider_id uuid references riders(id) on delete cascade,
  is_team boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table push_subs enable row level security;   -- no direct access; only the functions below and the server
create table if not exists push_log (key text primary key, sent_at timestamptz not null default now());
alter table push_log enable row level security;

create or replace function save_push_sub(p_endpoint text, p_p256dh text, p_auth text, p_order_ids uuid[] default '{}',
                                         p_kitchen_token text default null, p_rider_token text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_k uuid; v_r uuid;
begin
  if p_endpoint !~ '^https://' or length(p_endpoint) > 1000 then raise exception 'Invalid subscription.'; end if;
  if p_kitchen_token is not null then select id into v_k from kitchens where token = p_kitchen_token and active; end if;
  if p_rider_token is not null then select id into v_r from riders where token = p_rider_token and active; end if;
  insert into push_subs (endpoint, p256dh, auth, user_id, order_ids, kitchen_id, rider_id, is_team)
  values (p_endpoint, p_p256dh, p_auth, auth.uid(), coalesce(p_order_ids, '{}'), v_k, v_r, is_admin())
  on conflict (endpoint) do update set p256dh = excluded.p256dh, auth = excluded.auth,
    user_id = coalesce(excluded.user_id, push_subs.user_id),
    order_ids = (select array(select distinct unnest(push_subs.order_ids || excluded.order_ids))),
    kitchen_id = coalesce(excluded.kitchen_id, push_subs.kitchen_id), rider_id = coalesce(excluded.rider_id, push_subs.rider_id),
    is_team = push_subs.is_team or excluded.is_team, updated_at = now();
end $$;
grant execute on function save_push_sub(text, text, text, uuid[], text, text) to anon, authenticated;

-- =====================================================================
-- Update 14: vendors anywhere + long-distance pricing, "Always cooking", add a plate to your order,
-- easy codes (K-27), service fee per meal, joining while the vendor confirms, dish photos,
-- weekly reports, a faster home screen
-- =====================================================================

-- ---------- New columns and indexes ----------
alter table settings add column if not exists cap_km numeric default 8;               -- the per-meal cap applies up to this many km by road
alter table kitchens add column if not exists auto_days int[] not null default '{}';  -- "Always cooking": 1 = Monday ... 5 = Friday
alter table kitchens add column if not exists paused_dates date[] not null default '{}'; -- "Not cooking today"
alter table orders add column if not exists parent_id uuid references orders(id);     -- another plate added under the same code
alter table orders add column if not exists fee_per_meal boolean not null default false; -- service fee charged per meal (new orders)
alter table menu_items add column if not exists photo_url text;
create index if not exists orders_date_site_idx on orders (order_date, site_id);
create index if not exists orders_parent_idx on orders (parent_id);
create index if not exists pools_date_kitchen_idx on pools (order_date, kitchen_id);
create index if not exists pools_date_site_idx on pools (order_date, site_id);

-- ---------- Pricing: no cap for long-distance trips ----------
create or replace function fee_for(p_meals int, p_trip numeric) returns numeric
language sql stable security definer set search_path = public as $$
  select case
    when coalesce(p_trip, s.trip_cost) > round(s.base_fare + s.per_km * s.cap_km) then   -- long distance: shared at cost
      case when p_meals <= 0 then ceil(coalesce(p_trip, s.trip_cost) * 2) / 2
           else ceil(coalesce(p_trip, s.trip_cost) / p_meals * 2) / 2 end
    when p_meals <= 0 then s.max_fee
    else least(s.max_fee, ceil(coalesce(p_trip, s.trip_cost) / p_meals * 2) / 2) end
  from settings s where s.id = 1;
$$;

-- What an order costs in full (old orders keep a per-order service fee)
create or replace function order_total(o orders) returns numeric
language sql immutable as $$
  select (coalesce(o.quote_price, o.unit_price) + o.addons_total) * o.qty + o.max_fee * o.qty
       + o.service_fee * case when o.fee_per_meal then o.qty else 1 end;
$$;

-- Delivery cashback for one code: delivery was paid once; the final share counts every meal under the code
create or replace function order_cashback(p_order uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select case when o.parent_id is not null or p.status = 'cancelled' then 0
    else round(greatest(0, o.max_fee * o.qty - fee_for(pool_meals(o.pool_id), pool_trip(o.pool_id)) *
      (o.qty + coalesce((select sum(c.qty) from orders c where c.parent_id = o.id and c.status in ('pending', 'paid', 'collected')), 0))), 2) end
  from orders o join pools p on p.id = o.pool_id where o.id = p_order;
$$;

create or replace function wallet_balance(p_user uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select round(
    coalesce((select sum(amount) from wallet_entries where user_id = p_user), 0) +
    coalesce((select sum(order_cashback(o.id))
              from orders o join pools p on p.id = o.pool_id cross join settings s
              where s.id = 1 and o.user_id = p_user and o.status in ('paid', 'collected') and o.parent_id is null
                and p.status <> 'cancelled'
                and (now() at time zone 'utc') >= o.order_date + s.cutoff), 0), 2);
$$;

create or replace function my_wallet() returns json
language plpgsql stable security definer set search_path = public as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'Sign in to see your wallet.'; end if;
  return json_build_object(
    'balance', wallet_balance(v_uid),
    'entries', coalesce((select json_agg(x order by x.at desc) from (
        select created_at as at, amount, reason from wallet_entries where user_id = v_uid
        union all
        select o.order_date + s.cutoff, order_cashback(o.id), 'Delivery cashback, code ' || o.code
        from orders o join pools p on p.id = o.pool_id cross join settings s
        where s.id = 1 and o.user_id = v_uid and o.status in ('paid', 'collected') and p.status <> 'cancelled'
          and o.parent_id is null and (now() at time zone 'utc') >= o.order_date + s.cutoff
          and order_cashback(o.id) > 0
        order by 1 desc limit 60) x), '[]'::json));
end $$;

-- ---------- "Always cooking" (auto-confirm on chosen weekdays) and "Not cooking today" ----------
create or replace function kitchen_is_open(p_kitchen uuid, p_date date) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from kitchen_days where kitchen_id = p_kitchen and order_date = p_date)
      or exists (select 1 from kitchens k where k.id = p_kitchen and k.active
                   and extract(isodow from p_date)::int = any(k.auto_days) and not (p_date = any(k.paused_dates)));
$$;

create or replace function kitchen_set_auto(p_token text, p_days int[])
returns void language plpgsql security definer set search_path = public as $$
declare k kitchens;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  if exists (select 1 from unnest(coalesce(p_days, '{}')) d where d not between 1 and 7) then raise exception 'Choose weekdays.'; end if;
  update kitchens set auto_days = (select coalesce(array_agg(distinct d order by d), '{}') from unnest(coalesce(p_days, '{}')) d) where id = k.id;
  -- Pools already waiting today open straight away
  update pools set status = 'collecting' where kitchen_id = k.id and status = 'waiting' and kitchen_is_open(k.id, order_date);
end $$;

create or replace function kitchen_pause(p_token text, p_date date, p_paused boolean)
returns void language plpgsql security definer set search_path = public as $$
declare k kitchens;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  if p_paused then
    if exists (select 1 from pools p where p.kitchen_id = k.id and p.order_date = p_date and p.status <> 'cancelled' and pool_meals(p.id) > 0) then
      raise exception 'You already have orders for this day. Message ChopPool if you can''t cook them.';
    end if;
    update kitchens set paused_dates = array(select distinct x from unnest(paused_dates || p_date) x where x >= (now() at time zone 'utc')::date - 1) where id = k.id;
    delete from kitchen_days where kitchen_id = k.id and order_date = p_date;
  else
    update kitchens set paused_dates = array_remove(paused_dates, p_date) where id = k.id;
  end if;
end $$;

-- A vendor confirming a day also lifts a pause for it
create or replace function kitchen_open_day(p_token text, p_date date)
returns void language plpgsql security definer set search_path = public as $$
declare k kitchens;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  update kitchens set paused_dates = array_remove(paused_dates, p_date) where id = k.id;
  insert into kitchen_days (kitchen_id, order_date) values (k.id, p_date) on conflict do nothing;
  update pools set status = 'collecting' where kitchen_id = k.id and order_date = p_date and status = 'waiting';
end $$;

-- ---------- Easy collection codes: one letter + 2 digits (K-27) ----------
-- No O, I, S, Z or B (they look like digits). Unique per building per day; never two look-alikes in one bag.
create or replace function new_code(p_site uuid, p_date date, p_pool uuid) returns text
language plpgsql volatile security definer set search_path = public as $$
declare v text; l text := 'ACDEFGHJKLMNPQRTUVWXY'; n int := 0; near boolean;
begin
  loop
    n := n + 1;
    v := substr(l, 1 + floor(random() * length(l))::int, 1) || '-' ||
         lpad(floor(random() * case when n > 300 then 1000 else 100 end)::int::text, case when n > 300 then 3 else 2 end, '0');
    if exists (select 1 from orders where order_date = p_date and site_id = p_site and code = v) then continue; end if;
    exit when n > 300;
    select exists (select 1 from orders o where o.pool_id = p_pool and o.status <> 'cancelled' and o.code ~ '^[A-Z]-[0-9]{2}$' and (
        (left(o.code, 1) = left(v, 1) and (substr(o.code, 3, 1) = substr(v, 3, 1) or substr(o.code, 4, 1) = substr(v, 4, 1)
                                           or (substr(o.code, 3, 1) = substr(v, 4, 1) and substr(o.code, 4, 1) = substr(v, 3, 1))))
        or right(o.code, 2) = right(v, 2))) into near;
    exit when not near;
  end loop;
  return v;
end $$;

-- Typed codes: any case, with or without the dash ("k27" = "K-27"); old 4-digit codes still work
create or replace function norm_code(p text) returns text
language sql immutable as $$
  select case when x ~ '^[A-Z][0-9]{2,3}$' then left(x, 1) || '-' || substr(x, 2) else x end
  from (select upper(regexp_replace(coalesce(p, ''), '[^A-Za-z0-9]', '', 'g')) as x) t;
$$;

-- ---------- Payment uses the full total (service fee per meal on new orders) ----------
create or replace function settle_payment(p_order uuid, p_ref text, p_use_wallet boolean)
returns json language plpgsql security definer set search_path = public as $$
declare o orders; v_total numeric; v_bal numeric; v_use numeric := 0; v_uid uuid := auth.uid();
begin
  select * into o from orders where id = p_order;
  v_total := order_total(o);
  if p_use_wallet and v_uid is not null and o.user_id = v_uid then
    v_bal := wallet_balance(v_uid);
    v_use := greatest(0, least(v_bal, v_total));
    if v_use > 0 then
      insert into wallet_entries (user_id, amount, reason, order_id) values (v_uid, -v_use, 'Paid for order ' || o.code, o.id);
    end if;
  end if;
  if v_use < v_total and (p_ref is null or char_length(trim(p_ref)) < 4) then
    raise exception 'Enter the MoMo transaction ID for the remaining %.', to_char(v_total - v_use, 'FM999990.00');
  end if;
  update orders set wallet_used = wallet_used + v_use,
    momo_ref = case when v_use < v_total then trim(p_ref) else momo_ref end,
    status = case when v_use >= v_total then 'paid' else 'pending' end
  where id = o.id;
  return json_build_object('total', v_total, 'wallet_used', v_use, 'momo_due', v_total - v_use);
end $$;

-- ---------- Ordering: join a pool while the vendor confirms, add a plate under the same code ----------
drop function if exists place_order(uuid, uuid, int, text, text, text, text[], text, text, boolean);
create or replace function place_order(p_site uuid, p_item uuid, p_qty int, p_name text, p_phone text, p_ref text,
                                       p_addons text[] default '{}', p_note text default null,
                                       p_special text default null, p_use_wallet boolean default false,
                                       p_join uuid default null)
returns json language plpgsql security definer set search_path = public as $$
declare
  s settings; m menu_items; k kitchens; si sites; pl pools; par orders;
  d date := current_order_date();
  v_load int; v_code text; v_id uuid; v_add jsonb; v_add_total numeric; v_special text; v_pay json;
  v_open boolean; v_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
begin
  perform housekeeping();
  select * into s from settings where id = 1;
  select * into m from menu_items where id = p_item and active;
  if not found then raise exception 'That dish is no longer available.'; end if;
  select * into k from kitchens where id = m.kitchen_id and active;
  if not found then raise exception 'That vendor is not taking orders.'; end if;
  if p_qty is null or p_qty < 1 or p_qty > least(5, s.max_meals) then raise exception 'Choose between 1 and 5 meals.'; end if;

  v_special := nullif(trim(coalesce(p_special, '')), '');
  select coalesce(jsonb_agg(a), '[]'::jsonb), coalesce(sum((a ->> 'price')::numeric), 0)
    into v_add, v_add_total
  from jsonb_array_elements(m.addons) a where a ->> 'name' = any(coalesce(p_addons, '{}'));

  perform pg_advisory_xact_lock(hashtext('cp' || k.id::text || d::text));
  select coalesce(sum(qty), 0) into v_load from orders where kitchen_id = k.id and order_date = d and status <> 'cancelled';
  if v_load + p_qty > k.capacity then raise exception 'This menu is fully booked for today. Try another one.'; end if;

  if p_join is not null then
    -- Another plate for an order already placed: same code and bag, no extra delivery
    select * into par from orders where id = p_join and parent_id is null for update;
    if not found or par.status not in ('pending', 'paid') then raise exception 'That order can''t take another plate. Start a new order instead.'; end if;
    if not ((auth.uid() is not null and par.user_id = auth.uid()) or par.phone = v_phone) then
      raise exception 'Use the phone or account that placed the order.';
    end if;
    if par.kitchen_id <> k.id then raise exception 'Add a dish from the same vendor.'; end if;
    if par.order_date <> d or (now() at time zone 'utc') >= par.order_date + s.cutoff then
      raise exception 'Orders closed at %. You can''t add to this order now.', to_char(s.cutoff, 'HH24:MI');
    end if;
    if v_special is not null then raise exception 'Special requests can''t be added to an order. Choose from the menu.'; end if;
    select * into pl from pools where id = par.pool_id;
    if pl.status not in ('waiting', 'collecting') then raise exception 'This pool has closed. Start a new order instead.'; end if;
    if pool_meals(pl.id) + p_qty > s.max_meals then raise exception 'This pool is full. Start a new order for more plates.'; end if;
    insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                        addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status,
                        parent_id, fee_per_meal)
    values (d, pl.id, par.site_id, k.id, m.id, par.user_id, m.name, m.price, p_qty, v_add, v_add_total,
            nullif(trim(coalesce(p_note, '')), ''), null, par.customer_name, par.phone, par.code, 0, s.service_fee, 'pending',
            par.id, true)
    returning id, code into v_id, v_code;
  else
    select * into si from sites where id = p_site and active;
    if not found then raise exception 'That drop point is not active.'; end if;
    if k.site_id is not null and k.site_id <> si.id then raise exception 'That vendor only delivers to another drop point.'; end if;
    if v_special is not null and d = (now() at time zone 'utc')::date and (now() at time zone 'utc')::time >= s.special_cutoff then
      raise exception 'Special requests close at %. You can still order from the menu.', to_char(s.special_cutoff, 'HH24:MI');
    end if;
    -- While the vendor hasn't confirmed, everyone at the building joins the same waiting pool
    v_open := kitchen_is_open(k.id, d);
    select p.* into pl from pools p
     where p.order_date = d and p.site_id = si.id and p.kitchen_id = k.id
       and p.status = case when v_open then 'collecting' else 'waiting' end
       and pool_meals(p.id) + p_qty <= s.max_meals
     order by p.seq limit 1;
    if not found then
      insert into pools (order_date, site_id, kitchen_id, seq, status)
      values (d, si.id, k.id, coalesce((select max(seq) from pools where order_date = d and site_id = si.id and kitchen_id = k.id and status <> 'cancelled'), 0) + 1,
              case when v_open then 'collecting' else 'waiting' end)
      returning * into pl;
    end if;
    v_code := new_code(si.id, d, pl.id);
    insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                        addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status, fee_per_meal)
    values (d, pl.id, si.id, k.id, m.id, auth.uid(), m.name, m.price, p_qty, v_add, v_add_total,
            nullif(trim(coalesce(p_note, '')), ''), v_special, trim(p_name), v_phone,
            v_code, fee_for(1, pool_trip(pl.id)), s.service_fee, case when v_special is null then 'pending' else 'quote_requested' end, true)
    returning id into v_id;
  end if;

  if v_special is null then
    v_pay := settle_payment(v_id, p_ref, p_use_wallet);
  end if;

  return json_build_object('id', v_id, 'code', v_code, 'order_date', d, 'pool_seq', pl.seq, 'pool_status', pl.status,
    'pool_id', pl.id, 'meals', pool_meals(pl.id), 'status', (select status from orders where id = v_id), 'payment', v_pay,
    'parent_id', p_join);
end $$;
grant execute on function place_order(uuid, uuid, int, text, text, text, text[], text, text, boolean, uuid) to anon, authenticated;

-- ---------- Cancelling: a whole code (with its added plates) or just one added plate ----------
create or replace function cancel_order(p_order uuid, p_reason text, p_refund text default 'wallet')
returns json language plpgsql security definer set search_path = public as $$
declare o orders; s settings; v_total numeric; v_momo numeric; v_credit numeric := 0; v_to text; c record; r json;
        v_wallet numeric := 0; v_momo_all numeric := 0;
begin
  select * into s from settings where id = 1;
  select * into o from orders where id = p_order for update;
  if not found then raise exception 'Order not found.'; end if;
  if o.user_id is not null and o.user_id is distinct from auth.uid() then raise exception 'Sign in with the account that placed this order.'; end if;
  if o.status not in ('pending', 'paid', 'quote_requested', 'quoted') then raise exception 'This order can no longer be cancelled.'; end if;
  if (now() at time zone 'utc') >= o.order_date + s.cutoff then
    raise exception 'Orders close at %. The kitchen is already cooking, so it can''t be cancelled now.', to_char(s.cutoff, 'HH24:MI');
  end if;

  v_total := order_total(o);
  v_momo := greatest(0, v_total - o.wallet_used);

  if o.status in ('quote_requested', 'quoted') then
    v_to := 'nothing';
  elsif o.status = 'paid' and v_momo > 0 and o.user_id is not null and coalesce(p_refund, 'wallet') = 'wallet' then
    v_credit := v_momo; v_to := 'wallet';
  elsif v_momo > 0 then
    v_to := 'momo';
  else
    v_to := 'wallet';
  end if;
  v_credit := v_credit + o.wallet_used;

  update orders set status = 'cancelled',
         cancel_reason = 'You cancelled' || coalesce(' (' || nullif(left(trim(p_reason), 80), '') || ')', ''),
         refund_needed = (v_to = 'momo')
  where id = o.id;

  if v_credit > 0 and o.user_id is not null then
    insert into wallet_entries (user_id, amount, reason, order_id)
    values (o.user_id, v_credit, 'Refund: cancelled order ' || o.code, o.id);
  end if;
  v_wallet := case when o.user_id is not null then v_credit else 0 end;
  v_momo_all := case when v_to = 'momo' then v_momo else 0 end;

  -- Cancelling the main order cancels the plates added under its code
  for c in select id from orders where parent_id = o.id and status in ('pending', 'paid') loop
    r := cancel_order(c.id, p_reason, p_refund);
    v_wallet := v_wallet + coalesce((r ->> 'wallet_credit')::numeric, 0);
    v_momo_all := v_momo_all + coalesce((r ->> 'momo')::numeric, 0);
    if (r ->> 'refund') = 'momo' then v_to := 'momo'; end if;
  end loop;

  update pools set status = 'cancelled' where id = o.pool_id and status = 'waiting' and pool_meals(id) = 0;

  return json_build_object('refund', v_to, 'wallet_credit', v_wallet, 'momo', v_momo_all);
end $$;

-- ---------- Customer orders: added plates, reorder details, totals with the per-meal service fee ----------
drop function if exists my_orders(uuid[]);
create function my_orders(p_ids uuid[])
returns table (id uuid, order_date date, code text, status text, qty int, item_name text, site_id uuid,
               kitchen_id uuid, pool_seq int, pool_status text, special_request text, quote_price numeric,
               amount_due numeric, cancel_reason text, unit_price numeric, addons jsonb, addons_total numeric,
               max_fee numeric, service_fee numeric, wallet_used numeric, saving numeric, has_account boolean,
               refund_needed boolean, parent_id uuid, fee_per_meal boolean, item_id uuid, pool_id uuid, created_at timestamptz)
language sql stable security definer set search_path = public as $$
  select o.id, o.order_date, o.code, o.status, o.qty, o.item_name, o.site_id, o.kitchen_id, p.seq, p.status,
         o.special_request, o.quote_price,
         order_total(o) - o.wallet_used,
         o.cancel_reason, o.unit_price, o.addons, o.addons_total, o.max_fee, o.service_fee, o.wallet_used,
         case when o.status in ('pending', 'paid', 'collected') and p.status <> 'cancelled' then order_cashback(o.id) else 0 end,
         o.user_id is not null, o.refund_needed, o.parent_id, o.fee_per_meal, o.item_id, o.pool_id, o.created_at
  from orders o join pools p on p.id = o.pool_id
  where (o.id = any(p_ids) or o.parent_id = any(p_ids) or (auth.uid() is not null and o.user_id = auth.uid()))
    and o.order_date >= (now() at time zone 'utc')::date - 1
  order by o.created_at desc;
$$;
grant execute on function cancel_order(uuid, text, text), my_orders(uuid[]) to anon, authenticated;

-- ---------- Customers add a vendor anywhere (optional pin where they cook) ----------
drop function if exists add_vendor(uuid, text, text, jsonb);
create or replace function add_vendor(p_site uuid, p_name text, p_whatsapp text, p_items jsonb,
                                      p_lat float8 default null, p_lng float8 default null)
returns json language plpgsql security definer set search_path = public as $$
declare k kitchens; si sites; v_wa text := regexp_replace(coalesce(p_whatsapp, ''), '\D', '', 'g'); it jsonb; n int := 0;
begin
  select * into si from sites where id = p_site and active and status = 'active';
  if not found then raise exception 'Pick your building first.'; end if;
  if char_length(trim(coalesce(p_name, ''))) < 2 then raise exception 'Add the vendor''s name.'; end if;
  if v_wa !~ '^0[0-9]{9}$' then raise exception 'Enter the vendor''s 10-digit WhatsApp number, like 024 123 4567.'; end if;
  if (p_lat is null) <> (p_lng is null) or (p_lat is not null and (p_lat not between 4 and 12 or p_lng not between -4 and 2)) then
    raise exception 'Pin the vendor somewhere in Ghana.';
  end if;
  if (select count(*) from kitchens where site_id = p_site and created_at > now() - interval '1 day') >= 10 then
    raise exception 'Too many vendors were added here today. Ask the ChopPool team to help.';
  end if;
  insert into kitchens (name, public_name, tagline, whatsapp, capacity, site_id, added_by_customer, added_by, lat, lng)
  values (trim(p_name), trim(p_name), 'Added by a customer', v_wa, 30, p_site, true, auth.uid(), coalesce(p_lat, si.lat), coalesce(p_lng, si.lng))
  returning * into k;
  for it in select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) loop
    if char_length(trim(coalesce(it ->> 'name', ''))) >= 2 and coalesce((it ->> 'price')::numeric, 0) > 0 then
      insert into menu_items (kitchen_id, name, price) values (k.id, trim(it ->> 'name'), (it ->> 'price')::numeric);
      n := n + 1;
    end if;
  end loop;
  if n = 0 then raise exception 'Add at least one dish with its price.'; end if;
  return json_build_object('id', k.id, 'token', k.token, 'whatsapp', k.whatsapp, 'name', k.public_name);
end $$;
grant execute on function add_vendor(uuid, text, text, jsonb, float8, float8) to anon, authenticated;

-- ---------- Vendor page: always-cooking days, pause, menu with extras and photos, codes grouped ----------
create or replace function kitchen_view(p_token text, p_date date)
returns json language plpgsql volatile security definer set search_path = public as $$
declare k kitchens;
begin
  perform housekeeping();
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid. Ask ChopPool for a new one.'; end if;
  return json_build_object(
    'kitchen', json_build_object('name', k.name, 'public_name', k.public_name, 'capacity', k.capacity,
                                 'delivery_mode', k.delivery_mode, 'added_by_customer', k.added_by_customer,
                                 'open', kitchen_is_open(k.id, p_date), 'listing_status', k.listing_status, 'listing', k.listing,
                                 'auto_days', k.auto_days, 'paused', p_date = any(k.paused_dates),
                                 'confirmed', exists (select 1 from kitchen_days where kitchen_id = k.id and order_date = p_date)),
    'menu', coalesce((select json_agg(json_build_object('id', id, 'name', name, 'price', price, 'addons', addons,
                                                        'photo_url', photo_url, 'icon', icon) order by name)
                      from menu_items where kitchen_id = k.id and active), '[]'::json),
    'pools', coalesce((
      select json_agg(json_build_object(
        'id', p.id, 'seq', p.seq, 'status', p.status, 'site', si.name, 'drop_point', si.drop_point,
        'handoff', si.handoff, 'host_label', si.host_label, 'created_at', p.created_at,
        'orders', (select json_agg(json_build_object('id', o.id, 'code', o.code, 'qty', o.qty, 'item_name', o.item_name,
                                                     'unit_price', o.unit_price, 'addons_total', o.addons_total,
                                                     'addons', o.addons, 'note', o.note, 'special_request', o.special_request,
                                                     'quote_price', o.quote_price, 'status', o.status, 'parent_id', o.parent_id,
                                                     'paid', o.status in ('paid', 'collected'), 'collected', o.status = 'collected')
                                   order by o.code, o.created_at)
                   from orders o where o.pool_id = p.id and o.status <> 'cancelled'))
        order by si.name, p.seq)
      from pools p join sites si on si.id = p.site_id
      where p.kitchen_id = k.id and p.order_date = p_date and p.status <> 'cancelled' and pool_meals(p.id) > 0
    ), '[]'::json));
end $$;

-- Vendors added by customers edit their own menu: dishes, prices and extras
create or replace function vendor_set_menu(p_token text, p_items jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare k kitchens; it jsonb; v_add jsonb;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  if not k.added_by_customer then raise exception 'ChopPool manages this menu. Contact the coordinator to change it.'; end if;
  for it in select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) loop
    v_add := case when jsonb_typeof(it -> 'addons') = 'array' then
      (select coalesce(jsonb_agg(jsonb_build_object('name', left(trim(a ->> 'name'), 40), 'price', greatest(0, coalesce(nullif(a ->> 'price', '')::numeric, 0)))), '[]'::jsonb)
         from jsonb_array_elements(it -> 'addons') a where char_length(trim(coalesce(a ->> 'name', ''))) >= 2) end;
    if it ? 'id' and nullif(it ->> 'id', '') is not null then
      update menu_items set name = coalesce(nullif(trim(it ->> 'name'), ''), name),
        price = coalesce(nullif(it ->> 'price', '')::numeric, price),
        addons = coalesce(v_add, addons),
        active = coalesce((it ->> 'active')::boolean, true)
      where id = (it ->> 'id')::uuid and kitchen_id = k.id;
    elsif char_length(trim(coalesce(it ->> 'name', ''))) >= 2 and coalesce(nullif(it ->> 'price', '')::numeric, 0) > 0 then
      insert into menu_items (kitchen_id, name, price, addons) values (k.id, trim(it ->> 'name'), (it ->> 'price')::numeric, coalesce(v_add, '[]'::jsonb));
    end if;
  end loop;
end $$;

-- Dish photos: public bucket "dish-photos". Vendors upload only into their own folder (a hash of their link, never the link itself).
create or replace function kitchen_folder(p_token text) returns text
language sql immutable set search_path = public, extensions as $$ select encode(digest(p_token, 'sha256'), 'hex'); $$;
create or replace function photo_folder_ok(p_folder text) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select is_admin() or exists (select 1 from kitchens where active and encode(digest(token, 'sha256'), 'hex') = p_folder);
$$;
grant execute on function photo_folder_ok(text) to anon, authenticated;

create or replace function vendor_set_photo(p_token text, p_item uuid, p_url text)
returns void language plpgsql security definer set search_path = public as $$
declare k kitchens;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  if p_url is not null and position('/dish-photos/' || kitchen_folder(p_token) || '/' in p_url) = 0 then raise exception 'Upload the photo from your page.'; end if;
  update menu_items set photo_url = p_url where id = p_item and kitchen_id = k.id;
  if not found then raise exception 'That dish is not on your menu.'; end if;
end $$;

do $$ begin
  if to_regclass('storage.buckets') is not null then
    insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    values ('dish-photos', 'dish-photos', true, 1048576, array['image/webp', 'image/jpeg', 'image/png'])
    on conflict (id) do update set public = true, file_size_limit = 1048576, allowed_mime_types = array['image/webp', 'image/jpeg', 'image/png'];
    execute 'drop policy if exists "dish photos read" on storage.objects';
    execute 'create policy "dish photos read" on storage.objects for select using (bucket_id = ''dish-photos'')';
    execute 'drop policy if exists "dish photos add" on storage.objects';
    execute 'create policy "dish photos add" on storage.objects for insert to anon, authenticated with check (bucket_id = ''dish-photos'' and public.photo_folder_ok((storage.foldername(name))[1]))';
    execute 'drop policy if exists "dish photos change" on storage.objects';
    execute 'create policy "dish photos change" on storage.objects for update to anon, authenticated using (bucket_id = ''dish-photos'' and public.photo_folder_ok((storage.foldername(name))[1]))';
    execute 'drop policy if exists "dish photos remove" on storage.objects';
    execute 'create policy "dish photos remove" on storage.objects for delete to anon, authenticated using (bucket_id = ''dish-photos'' and public.photo_folder_ok((storage.foldername(name))[1]))';
  end if;
end $$;

-- ---------- Handover: one code can hold several plates; typed codes in any form ----------
drop function if exists collect_code(text, text, date);
create or replace function collect_code(p_token text, p_code text, p_date date, p_pool uuid default null)
returns json language plpgsql security definer set search_path = public as $$
declare v text := norm_code(p_code); n int; v_done int; who text; v_ids uuid[]; v_name text; v_items text; v_qty int; v_paid boolean;
begin
  select count(*), count(*) filter (where o2.status = 'collected'),
         array_agg(o2.id order by o2.created_at) filter (where o2.status <> 'collected'),
         (array_agg(o2.customer_name order by o2.created_at))[1],
         string_agg(o2.qty || ' × ' || o2.item_name, ' + ' order by o2.created_at) filter (where o2.status <> 'collected'),
         sum(o2.qty) filter (where o2.status <> 'collected'),
         bool_and(o2.status in ('paid', 'collected'))
    into n, v_done, v_ids, v_name, v_items, v_qty, v_paid
    from orders o2
    join pools p on p.id = o2.pool_id
    left join riders r on r.id = p.rider_id
    join sites si on si.id = o2.site_id
    join kitchens k on k.id = o2.kitchen_id
   where o2.order_date = p_date and o2.code = v and o2.status in ('pending', 'paid', 'collected')
     and (p_pool is null or o2.pool_id = p_pool)
     and (r.token = p_token or si.host_token = p_token or (k.token = p_token and k.delivery_mode = 'runner'));
  if n = 0 then raise exception 'No order with code % for you today.', coalesce(nullif(v, ''), p_code); end if;
  if v_done = n then raise exception 'Code % was already collected.', v; end if;
  who := case when exists (select 1 from riders where token = p_token) then 'rider'
              when exists (select 1 from kitchens where token = p_token) then 'runner' else 'host' end;
  update orders set status = 'collected', collected_at = now(), collected_by = who where id = any(v_ids);
  return json_build_object('name', v_name, 'items', v_items, 'item_name', v_items, 'qty', v_qty, 'was_paid', v_paid, 'code', v);
end $$;
grant execute on function collect_code(text, text, date, uuid) to anon, authenticated;

-- ---------- Faster home screen: one call for everything the customer app shows ----------
create or replace function board_data(p_date date) returns json
language plpgsql volatile security definer set search_path = public as $$
begin
  perform housekeeping();
  return json_build_object(
    'pools', coalesce((select json_agg(x) from (select p.id, p.order_date, p.site_id, p.kitchen_id, p.seq, p.status, p.created_at, pool_meals(p.id) as meals
                                                  from pools p where p.order_date = p_date and p.status <> 'cancelled') x), '[]'::json),
    'load', coalesce((select json_object_agg(kitchen_id, meals) from (select kitchen_id, sum(qty)::int as meals from orders
                                                  where order_date = p_date and status <> 'cancelled' group by 1) l), '{}'::json),
    'activity', coalesce((select json_agg(a order by a.created_at desc) from (select * from recent_activity order by created_at desc limit 50) a), '[]'::json),
    'open', coalesce((select json_agg(k.id) from kitchens k where k.active and kitchen_is_open(k.id, p_date)), '[]'::json));
end $$;
grant execute on function board_data(date) to anon, authenticated;

create or replace view public_menus as
  select id, public_name, tagline, capacity, site_id, added_by_customer, lat, lng from kitchens where active;
grant select on public_menus to anon, authenticated;

-- ---------- Weekly report (Mon–Fri) for the team; money lines for the owner only ----------
create or replace function admin_weekly_report(p_week_start date) returns json
language plpgsql stable security definer set search_path = public as $$
declare s settings; w0 date := p_week_start; w1 date := p_week_start + 4; v0 date := p_week_start - 7; v1 date := p_week_start - 3;
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  select * into s from settings where id = 1;
  return (
  with o as (select o.*, p.status as pool_status from orders o join pools p on p.id = o.pool_id where o.order_date between v0 and w1),
  live as (select * from o where status in ('paid', 'collected', 'pending')),
  cur as (select * from live where order_date between w0 and w1),
  prev as (select * from live where order_date between v0 and v1),
  pl as (select p.*, pool_meals(p.id) as meals from pools p where p.order_date between v0 and w1),
  firsts as (select phone, min(order_date) as first_day from orders where status in ('paid', 'collected', 'pending') group by phone),
  head as (
    select wk, sum(qty)::int as meals, count(*) filter (where parent_id is null)::int as orders, count(distinct phone)::int as customers,
           count(distinct phone) filter (where (select first_day from firsts f where f.phone = x.phone) >= x.ws)::int as new_customers
    from (select *, 'cur' as wk, w0 as ws from cur union all select *, 'prev', v0 from prev) x group by wk),
  rep as (
    select wk, round(100.0 * count(*) filter (where n >= 2) / nullif(count(*), 0))::int as repeat_rate
    from (select 'cur' as wk, phone, count(distinct order_date) as n from live where order_date between w0 - 7 and w1 and phone in (select phone from cur) group by phone
          union all select 'prev', phone, count(distinct order_date) from live where order_date between v0 - 7 and v1 and phone in (select phone from prev) group by phone) r group by wk),
  pools_w as (
    select case when order_date >= w0 then 'cur' else 'prev' end as wk, round(avg(meals), 1) as avg_meals,
           count(*) filter (where meals >= s.max_meals)::int as filled, count(*)::int as pools
    from pl where status <> 'cancelled' and meals > 0 group by 1),
  canc as (select case when order_date >= w0 then 'cur' else 'prev' end as wk, count(*)::int as n from o where status = 'cancelled' group by 1)
  select json_build_object(
    'week_start', w0, 'week_end', w1,
    'headline', (select json_object_agg(h.wk, json_build_object('meals', h.meals, 'orders', h.orders, 'customers', h.customers, 'new_customers', h.new_customers,
                    'repeat_rate', (select repeat_rate from rep where rep.wk = h.wk), 'avg_meals', (select avg_meals from pools_w where pools_w.wk = h.wk),
                    'pools', (select pools from pools_w where pools_w.wk = h.wk), 'filled', (select filled from pools_w where pools_w.wk = h.wk),
                    'cancelled', coalesce((select n from canc where canc.wk = h.wk), 0))) from head h),
    'money', case when is_super() then (select json_build_object(
        'food', round(coalesce(sum((coalesce(quote_price, unit_price) + addons_total) * qty), 0), 2),
        'commission', round(coalesce(sum((coalesce(quote_price, unit_price) + addons_total) * qty), 0) * s.commission_rate, 2),
        'service_fees', round(coalesce(sum(service_fee * case when fee_per_meal then qty else 1 end), 0), 2),
        'cashback', round(coalesce(sum(case when parent_id is null and status in ('paid', 'collected') then order_cashback(id) else 0 end), 0), 2),
        'refunds', round(coalesce((select sum(amount) from wallet_entries where amount > 0 and reason like 'Refund%' and created_at::date between w0 and w1 + 2), 0), 2),
        'momo_refunds', (select count(*) from orders where refund_needed and order_date between w0 and w1),
        'wallets_owed', round(coalesce((select sum(wallet_balance(u)) from (select distinct user_id as u from orders where user_id is not null union select distinct user_id from wallet_entries) us), 0), 2))
      from cur) end,
    'buildings', coalesce((select json_agg(b order by b.meals desc) from (
        select si.name, sum(c.qty)::int as meals, count(distinct c.pool_id)::int as pools,
               round(sum(c.qty)::numeric / nullif(count(distinct c.pool_id), 0), 1) as avg_pool,
               coalesce((select sum(qty) from prev where prev.site_id = si.id), 0)::int as prev_meals
        from cur c join sites si on si.id = c.site_id group by si.id, si.name order by 2 desc limit 15) b), '[]'::json),
    'quiet', coalesce((select json_agg(q) from (
        select si.name, sum(p.qty)::int as prev_meals from prev p join sites si on si.id = p.site_id
        where not exists (select 1 from cur c where c.site_id = p.site_id) group by si.name order by 2 desc) q), '[]'::json),
    'customers', coalesce((select json_agg(c2) from (
        select (array_agg(customer_name order by created_at desc))[1] as name,
               (select si.name from cur c3 join sites si on si.id = c3.site_id where c3.phone = c.phone group by si.name order by count(*) desc limit 1) as building,
               case when is_super() then c.phone end as phone,
               count(*) filter (where parent_id is null)::int as orders, sum(qty)::int as meals
        from cur c group by c.phone order by sum(qty) desc, count(*) desc limit 15) c2), '[]'::json),
    'vendors', coalesce((select json_agg(v order by v.meals desc) from (
        select k.public_name as name, coalesce(sum(c.qty), 0)::int as meals,
               (select count(*) from pl where pl.kitchen_id = k.id and pl.order_date >= w0 and pl.status <> 'cancelled' and pl.meals > 0)::int as pools,
               (select count(*) from pl where pl.kitchen_id = k.id and pl.order_date >= w0 and pl.status = 'cancelled'
                  and exists (select 1 from orders x where x.pool_id = pl.id and x.cancel_reason = 'The seller did not confirm in time'))::int as expired,
               (select round(100.0 * count(*) filter (where pl.delivered_at <= pl.order_date + s.delivery_time + interval '15 minutes') / nullif(count(*) filter (where pl.delivered_at is not null), 0))
                  from pl where pl.kitchen_id = k.id and pl.order_date >= w0)::int as on_time,
               (select count(*) from o where o.kitchen_id = k.id and o.order_date >= w0 and o.cancel_reason like 'The seller can''t%')::int as declined,
               (select count(*) from (select phone from live where live.kitchen_id = k.id and live.order_date between w0 - 28 and w1 group by phone having count(distinct order_date) >= 2) r)::int as repeat_customers,
               cardinality(k.auto_days) > 0 as always_cooking
        from kitchens k left join cur c on c.kitchen_id = k.id where k.active
        group by k.id, k.public_name, k.auto_days having coalesce(sum(c.qty), 0) > 0
           or exists (select 1 from pl where pl.kitchen_id = k.id and pl.order_date >= w0)) v), '[]'::json),
    'riders', coalesce((select json_agg(r) from (
        select rd.name, count(*)::int as deliveries,
               round(100.0 * count(*) filter (where pl.delivered_at <= pl.order_date + s.delivery_time + interval '15 minutes') / nullif(count(*), 0))::int as on_time
        from pl join riders rd on rd.id = pl.rider_id where pl.order_date >= w0 and pl.delivered_at is not null group by rd.name order by 2 desc) r), '[]'::json)
  ));
end $$;
grant execute on function admin_weekly_report(date) to authenticated;

grant execute on function kitchen_set_auto(text, int[]), kitchen_pause(text, date, boolean), vendor_set_photo(text, uuid, text),
  vendor_set_menu(text, jsonb), kitchen_view(text, date), kitchen_open_day(text, date) to anon, authenticated;

notify pgrst, 'reload schema';

-- =====================================================================
-- Update 15: when a vendor doesn't confirm in time, paid money goes straight to the customer's wallet
-- (guests get a MoMo refund, or the wallet credit if they create an account first)
-- =====================================================================
alter table orders add column if not exists refund_due numeric not null default 0;   -- confirmed payment to return when a vendor doesn't confirm

create or replace function housekeeping() returns void
language plpgsql volatile security definer set search_path = public as $$
declare s settings;
begin
  select * into s from settings where id = 1;

  -- Vendors who didn't confirm in time: confirmed payments come back to the wallet (account holders) or by MoMo (guests)
  with expired as (
    update pools set status = 'cancelled'
    where status = 'waiting' and created_at < now() - make_interval(mins => s.accept_timeout_min)
    returning id)
  update orders o set status = 'cancelled', cancel_reason = 'The seller did not confirm in time',
                      refund_due = case when o.status in ('paid', 'collected') then greatest(0, order_total(o) - o.wallet_used) else 0 end,
                      refund_needed = (o.momo_ref is not null and not (o.user_id is not null and o.status in ('paid', 'collected')))
  from expired e where o.pool_id = e.id and o.status <> 'cancelled';

  -- Wallet part of any cancelled order goes back to the wallet
  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.wallet_used, 'Refund: ' || coalesce(o.cancel_reason, 'order cancelled'), o.id
  from orders o
  where o.status = 'cancelled' and o.wallet_used > 0 and o.user_id is not null
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.amount > 0 and w.reason like 'Refund:%');

  -- MoMo part of a confirmed payment, for account holders, once (never when ChopPool refunds the MoMo instead)
  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.refund_due, 'Money back: the vendor didn''t confirm, code ' || o.code, o.id
  from orders o
  where o.status = 'cancelled' and o.refund_due > 0 and o.user_id is not null and not o.refund_needed
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.reason like 'Money back:%');

  update orders set status = 'cancelled', cancel_reason = 'Special request not paid before cut-off'
  where status in ('quote_requested', 'quoted')
    and (now() at time zone 'utc') >= order_date + s.cutoff;
end $$;

-- A guest who creates an account: money waiting for a MoMo refund goes to the new wallet instead
create or replace function claim_orders(p_ids uuid[]) returns int
language plpgsql volatile security definer set search_path = public as $$
declare n int;
begin
  if auth.uid() is null then return 0; end if;
  update orders set user_id = auth.uid() where id = any(p_ids) and user_id is null;
  get diagnostics n = row_count;
  update orders set refund_needed = false
   where id = any(p_ids) and user_id = auth.uid() and status = 'cancelled' and refund_due > 0 and refund_needed;
  perform housekeeping();
  return n;
end $$;
grant execute on function claim_orders(uuid[]) to authenticated;

-- Orders now say how much came (or can come) back to the wallet
drop function if exists my_orders(uuid[]);
create function my_orders(p_ids uuid[])
returns table (id uuid, order_date date, code text, status text, qty int, item_name text, site_id uuid,
               kitchen_id uuid, pool_seq int, pool_status text, special_request text, quote_price numeric,
               amount_due numeric, cancel_reason text, unit_price numeric, addons jsonb, addons_total numeric,
               max_fee numeric, service_fee numeric, wallet_used numeric, saving numeric, has_account boolean,
               refund_needed boolean, parent_id uuid, fee_per_meal boolean, item_id uuid, pool_id uuid, created_at timestamptz,
               refund_due numeric)
language sql stable security definer set search_path = public as $$
  select o.id, o.order_date, o.code, o.status, o.qty, o.item_name, o.site_id, o.kitchen_id, p.seq, p.status,
         o.special_request, o.quote_price,
         order_total(o) - o.wallet_used,
         o.cancel_reason, o.unit_price, o.addons, o.addons_total, o.max_fee, o.service_fee, o.wallet_used,
         case when o.status in ('pending', 'paid', 'collected') and p.status <> 'cancelled' then order_cashback(o.id) else 0 end,
         o.user_id is not null, o.refund_needed, o.parent_id, o.fee_per_meal, o.item_id, o.pool_id, o.created_at, o.refund_due
  from orders o join pools p on p.id = o.pool_id
  where (o.id = any(p_ids) or o.parent_id = any(p_ids) or (auth.uid() is not null and o.user_id = auth.uid()))
    and o.order_date >= (now() at time zone 'utc')::date - 1
  order by o.created_at desc;
$$;
grant execute on function my_orders(uuid[]) to anon, authenticated;

notify pgrst, 'reload schema';

-- ---------- update16: ratings & photos ----------
-- =====================================================================
-- Update 16: customer ratings and photos (only from collected orders), hidden by the team when needed
-- =====================================================================
create table if not exists reviews (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null unique references orders(id),
  kitchen_id uuid not null references kitchens(id),
  site_id uuid references sites(id),
  user_id uuid,
  rating int not null check (rating between 1 and 5),
  comment text check (comment is null or char_length(comment) <= 280),
  photo_url text,
  hidden boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists reviews_kitchen_idx on reviews (kitchen_id, created_at desc);
alter table reviews enable row level security;
drop policy if exists "team reviews" on reviews;
create policy "team reviews" on reviews for all to authenticated using (is_admin()) with check (is_admin());
grant select, update on reviews to authenticated;

-- What customers see: rating, comment, photo and first name only (never phone numbers or accounts)
create or replace view public_reviews as
  select r.id, r.kitchen_id, r.rating, r.comment, r.photo_url, r.created_at,
         split_part(trim(o.customer_name), ' ', 1) as name, o.item_name
  from reviews r join orders o on o.id = r.order_id
  where not r.hidden;
grant select on public_reviews to anon, authenticated;

-- Rate a collected order (and add a photo). Same phone or account that placed it; can be changed later.
create or replace function submit_review(p_order uuid, p_phone text, p_rating int, p_comment text default null, p_photo text default null)
returns json language plpgsql security definer set search_path = public as $$
declare o orders; v_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
begin
  select * into o from orders where id = p_order and parent_id is null;
  if not found then raise exception 'Order not found.'; end if;
  if not ((auth.uid() is not null and o.user_id = auth.uid()) or o.phone = v_phone) then raise exception 'Use the phone or account that placed the order.'; end if;
  if o.status <> 'collected' then raise exception 'You can rate your lunch once you''ve collected it.'; end if;
  if p_rating is null or p_rating not between 1 and 5 then raise exception 'Choose 1 to 5 stars.'; end if;
  if p_photo is not null and position('/dish-photos/reviews/' || o.id::text || '/' in p_photo) = 0 then raise exception 'Upload the photo from your order.'; end if;
  insert into reviews (order_id, kitchen_id, site_id, user_id, rating, comment, photo_url)
  values (o.id, o.kitchen_id, o.site_id, o.user_id, p_rating, nullif(left(trim(coalesce(p_comment, '')), 280), ''), p_photo)
  on conflict (order_id) do update set rating = excluded.rating, comment = excluded.comment,
    photo_url = coalesce(excluded.photo_url, reviews.photo_url), updated_at = now();
  return json_build_object('ok', true);
end $$;
grant execute on function submit_review(uuid, text, int, text, text) to anon, authenticated;

-- Photos for a review go in dish-photos/reviews/<order id>/, only for an order collected in the last 7 days
create or replace function review_folder_ok(p_order text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from orders where id::text = p_order and status = 'collected' and order_date > (now() at time zone 'utc')::date - 7);
$$;
grant execute on function review_folder_ok(text) to anon, authenticated;
do $$ begin
  if to_regclass('storage.objects') is not null then
    execute 'drop policy if exists "review photos add" on storage.objects';
    execute 'create policy "review photos add" on storage.objects for insert to anon, authenticated with check (bucket_id = ''dish-photos'' and (storage.foldername(name))[1] = ''reviews'' and public.review_folder_ok((storage.foldername(name))[2]))';
  end if;
end $$;

-- Orders show whether you've rated them
drop function if exists my_orders(uuid[]);
create function my_orders(p_ids uuid[])
returns table (id uuid, order_date date, code text, status text, qty int, item_name text, site_id uuid,
               kitchen_id uuid, pool_seq int, pool_status text, special_request text, quote_price numeric,
               amount_due numeric, cancel_reason text, unit_price numeric, addons jsonb, addons_total numeric,
               max_fee numeric, service_fee numeric, wallet_used numeric, saving numeric, has_account boolean,
               refund_needed boolean, parent_id uuid, fee_per_meal boolean, item_id uuid, pool_id uuid, created_at timestamptz,
               refund_due numeric, my_rating int, my_photo text)
language sql stable security definer set search_path = public as $$
  select o.id, o.order_date, o.code, o.status, o.qty, o.item_name, o.site_id, o.kitchen_id, p.seq, p.status,
         o.special_request, o.quote_price,
         order_total(o) - o.wallet_used,
         o.cancel_reason, o.unit_price, o.addons, o.addons_total, o.max_fee, o.service_fee, o.wallet_used,
         case when o.status in ('pending', 'paid', 'collected') and p.status <> 'cancelled' then order_cashback(o.id) else 0 end,
         o.user_id is not null, o.refund_needed, o.parent_id, o.fee_per_meal, o.item_id, o.pool_id, o.created_at, o.refund_due,
         r.rating, r.photo_url
  from orders o join pools p on p.id = o.pool_id left join reviews r on r.order_id = o.id
  where (o.id = any(p_ids) or o.parent_id = any(p_ids) or (auth.uid() is not null and o.user_id = auth.uid()))
    and o.order_date >= (now() at time zone 'utc')::date - 1
  order by o.created_at desc;
$$;
grant execute on function my_orders(uuid[]) to anon, authenticated;

-- Vendor scores now include the average rating (last 90 days, hidden reviews excluded)
create or replace view kitchen_scores as
  with p as (
    select pl.kitchen_id, pl.id, pl.status, pl.delivered_at, pl.order_date,
           exists (select 1 from orders o where o.pool_id = pl.id and o.cancel_reason in ('The seller did not confirm in time') ) as no_show
    from pools pl where pl.order_date > (now() at time zone 'utc')::date - 90),
  o as (select kitchen_id, phone, count(*) as n from orders where status in ('paid', 'collected') and order_date > (now() at time zone 'utc')::date - 90 group by 1, 2)
  select k.id as kitchen_id,
    coalesce((select sum(n) from o where o.kitchen_id = k.id), 0)::int as orders,
    (select round(100.0 * count(*) filter (where p.delivered_at <= (p.order_date + s.delivery_time + interval '15 minutes')) / nullif(count(*) filter (where p.delivered_at is not null), 0))
       from p cross join settings s where s.id = 1 and p.kitchen_id = k.id)::int as on_time,
    (select round(100.0 * count(*) filter (where p.status <> 'cancelled') / nullif(count(*) filter (where p.status <> 'cancelled' or p.no_show), 0)) from p where p.kitchen_id = k.id)::int as reliable,
    (select round(100.0 * count(*) filter (where o.n >= 2) / nullif(count(*), 0)) from o where o.kitchen_id = k.id)::int as come_back,
    (select round(avg(r.rating), 1) from reviews r where r.kitchen_id = k.id and not r.hidden and r.created_at > now() - interval '90 days') as rating,
    (select count(*) from reviews r where r.kitchen_id = k.id and not r.hidden and r.created_at > now() - interval '90 days')::int as ratings
  from kitchens k where k.active and not k.archived;
grant select on kitchen_scores to anon, authenticated;

-- Weekly report: average rating per vendor
create or replace function admin_weekly_report(p_week_start date) returns json
language plpgsql stable security definer set search_path = public as $$
declare s settings; w0 date := p_week_start; w1 date := p_week_start + 4; v0 date := p_week_start - 7; v1 date := p_week_start - 3;
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  select * into s from settings where id = 1;
  return (
  with o as (select o.*, p.status as pool_status from orders o join pools p on p.id = o.pool_id where o.order_date between v0 and w1),
  live as (select * from o where status in ('paid', 'collected', 'pending')),
  cur as (select * from live where order_date between w0 and w1),
  prev as (select * from live where order_date between v0 and v1),
  pl as (select p.*, pool_meals(p.id) as meals from pools p where p.order_date between v0 and w1),
  firsts as (select phone, min(order_date) as first_day from orders where status in ('paid', 'collected', 'pending') group by phone),
  head as (
    select wk, sum(qty)::int as meals, count(*) filter (where parent_id is null)::int as orders, count(distinct phone)::int as customers,
           count(distinct phone) filter (where (select first_day from firsts f where f.phone = x.phone) >= x.ws)::int as new_customers
    from (select *, 'cur' as wk, w0 as ws from cur union all select *, 'prev', v0 from prev) x group by wk),
  rep as (
    select wk, round(100.0 * count(*) filter (where n >= 2) / nullif(count(*), 0))::int as repeat_rate
    from (select 'cur' as wk, phone, count(distinct order_date) as n from live where order_date between w0 - 7 and w1 and phone in (select phone from cur) group by phone
          union all select 'prev', phone, count(distinct order_date) from live where order_date between v0 - 7 and v1 and phone in (select phone from prev) group by phone) r group by wk),
  pools_w as (
    select case when order_date >= w0 then 'cur' else 'prev' end as wk, round(avg(meals), 1) as avg_meals,
           count(*) filter (where meals >= s.max_meals)::int as filled, count(*)::int as pools
    from pl where status <> 'cancelled' and meals > 0 group by 1),
  canc as (select case when order_date >= w0 then 'cur' else 'prev' end as wk, count(*)::int as n from o where status = 'cancelled' group by 1)
  select json_build_object(
    'week_start', w0, 'week_end', w1,
    'headline', (select json_object_agg(h.wk, json_build_object('meals', h.meals, 'orders', h.orders, 'customers', h.customers, 'new_customers', h.new_customers,
                    'repeat_rate', (select repeat_rate from rep where rep.wk = h.wk), 'avg_meals', (select avg_meals from pools_w where pools_w.wk = h.wk),
                    'pools', (select pools from pools_w where pools_w.wk = h.wk), 'filled', (select filled from pools_w where pools_w.wk = h.wk),
                    'cancelled', coalesce((select n from canc where canc.wk = h.wk), 0))) from head h),
    'money', case when is_super() then (select json_build_object(
        'food', round(coalesce(sum((coalesce(quote_price, unit_price) + addons_total) * qty), 0), 2),
        'commission', round(coalesce(sum((coalesce(quote_price, unit_price) + addons_total) * qty), 0) * s.commission_rate, 2),
        'service_fees', round(coalesce(sum(service_fee * case when fee_per_meal then qty else 1 end), 0), 2),
        'cashback', round(coalesce(sum(case when parent_id is null and status in ('paid', 'collected') then order_cashback(id) else 0 end), 0), 2),
        'refunds', round(coalesce((select sum(amount) from wallet_entries where amount > 0 and reason like 'Refund%' and created_at::date between w0 and w1 + 2), 0), 2),
        'momo_refunds', (select count(*) from orders where refund_needed and order_date between w0 and w1),
        'wallets_owed', round(coalesce((select sum(wallet_balance(u)) from (select distinct user_id as u from orders where user_id is not null union select distinct user_id from wallet_entries) us), 0), 2))
      from cur) end,
    'buildings', coalesce((select json_agg(b order by b.meals desc) from (
        select si.name, sum(c.qty)::int as meals, count(distinct c.pool_id)::int as pools,
               round(sum(c.qty)::numeric / nullif(count(distinct c.pool_id), 0), 1) as avg_pool,
               coalesce((select sum(qty) from prev where prev.site_id = si.id), 0)::int as prev_meals
        from cur c join sites si on si.id = c.site_id group by si.id, si.name order by 2 desc limit 15) b), '[]'::json),
    'quiet', coalesce((select json_agg(q) from (
        select si.name, sum(p.qty)::int as prev_meals from prev p join sites si on si.id = p.site_id
        where not exists (select 1 from cur c where c.site_id = p.site_id) group by si.name order by 2 desc) q), '[]'::json),
    'customers', coalesce((select json_agg(c2) from (
        select (array_agg(customer_name order by created_at desc))[1] as name,
               (select si.name from cur c3 join sites si on si.id = c3.site_id where c3.phone = c.phone group by si.name order by count(*) desc limit 1) as building,
               case when is_super() then c.phone end as phone,
               count(*) filter (where parent_id is null)::int as orders, sum(qty)::int as meals
        from cur c group by c.phone order by sum(qty) desc, count(*) desc limit 15) c2), '[]'::json),
    'vendors', coalesce((select json_agg(v order by v.meals desc) from (
        select k.public_name as name, coalesce(sum(c.qty), 0)::int as meals,
               (select count(*) from pl where pl.kitchen_id = k.id and pl.order_date >= w0 and pl.status <> 'cancelled' and pl.meals > 0)::int as pools,
               (select count(*) from pl where pl.kitchen_id = k.id and pl.order_date >= w0 and pl.status = 'cancelled'
                  and exists (select 1 from orders x where x.pool_id = pl.id and x.cancel_reason = 'The seller did not confirm in time'))::int as expired,
               (select round(100.0 * count(*) filter (where pl.delivered_at <= pl.order_date + s.delivery_time + interval '15 minutes') / nullif(count(*) filter (where pl.delivered_at is not null), 0))
                  from pl where pl.kitchen_id = k.id and pl.order_date >= w0)::int as on_time,
               (select count(*) from o where o.kitchen_id = k.id and o.order_date >= w0 and o.cancel_reason like 'The seller can''t%')::int as declined,
               (select count(*) from (select phone from live where live.kitchen_id = k.id and live.order_date between w0 - 28 and w1 group by phone having count(distinct order_date) >= 2) r)::int as repeat_customers,
               cardinality(k.auto_days) > 0 as always_cooking,
               (select round(avg(r.rating), 1) from reviews r where r.kitchen_id = k.id and not r.hidden and r.created_at::date between w0 and w1 + 2) as rating
        from kitchens k left join cur c on c.kitchen_id = k.id where k.active
        group by k.id, k.public_name, k.auto_days having coalesce(sum(c.qty), 0) > 0
           or exists (select 1 from pl where pl.kitchen_id = k.id and pl.order_date >= w0)) v), '[]'::json),
    'riders', coalesce((select json_agg(r) from (
        select rd.name, count(*)::int as deliveries,
               round(100.0 * count(*) filter (where pl.delivered_at <= pl.order_date + s.delivery_time + interval '15 minutes') / nullif(count(*), 0))::int as on_time
        from pl join riders rd on rd.id = pl.rider_id where pl.order_date >= w0 and pl.delivered_at is not null group by rd.name order by 2 desc) r), '[]'::json)
  ));
end $$;
grant execute on function admin_weekly_report(date) to authenticated;

-- ---------- update17: alert types ----------
-- =====================================================================
-- Update 17: choose which alerts reach your phone
-- =====================================================================
alter table push_subs add column if not exists mute text[] not null default '{}';   -- alert types this phone switched off

drop function if exists save_push_sub(text, text, text, uuid[], text, text);
create or replace function save_push_sub(p_endpoint text, p_p256dh text, p_auth text, p_order_ids uuid[] default '{}',
                                         p_kitchen_token text default null, p_rider_token text default null, p_mute text[] default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_k uuid; v_r uuid;
begin
  if p_endpoint !~ '^https://' or length(p_endpoint) > 1000 then raise exception 'Invalid subscription.'; end if;
  if p_mute is not null and (array_length(p_mute, 1) > 20 or exists (select 1 from unnest(p_mute) m where length(m) > 20)) then raise exception 'Invalid alert settings.'; end if;
  if p_kitchen_token is not null then select id into v_k from kitchens where token = p_kitchen_token and active; end if;
  if p_rider_token is not null then select id into v_r from riders where token = p_rider_token and active; end if;
  insert into push_subs (endpoint, p256dh, auth, user_id, order_ids, kitchen_id, rider_id, is_team, mute)
  values (p_endpoint, p_p256dh, p_auth, auth.uid(), coalesce(p_order_ids, '{}'), v_k, v_r, is_admin(), coalesce(p_mute, '{}'))
  on conflict (endpoint) do update set p256dh = excluded.p256dh, auth = excluded.auth,
    user_id = coalesce(excluded.user_id, push_subs.user_id),
    order_ids = (select array(select distinct unnest(push_subs.order_ids || excluded.order_ids))),
    kitchen_id = coalesce(excluded.kitchen_id, push_subs.kitchen_id), rider_id = coalesce(excluded.rider_id, push_subs.rider_id),
    is_team = push_subs.is_team or excluded.is_team,
    mute = coalesce(p_mute, push_subs.mute), updated_at = now();
end $$;
grant execute on function save_push_sub(text, text, text, uuid[], text, text, text[]) to anon, authenticated;

-- ---------- update18: weekends, next-day deadline, vendor fee, free delivery, payment problems, waitlist ----------
-- =====================================================================
-- Update 18: weekends, next-day confirm deadline, vendor fee on bigger pools,
-- free delivery by the vendor, payment not received, building waitlist + merge
-- =====================================================================

-- ---------- New settings (all editable in Admin › Settings) ----------
alter table settings add column if not exists next_day_confirm_by time not null default '08:30';  -- pools for tomorrow: vendor confirms by this time on the day
alter table settings add column if not exists countdown_start time not null default '06:00';      -- Home countdown starts on the order day
alter table settings add column if not exists near_max_fee numeric not null default 50;           -- "Vendors near you": delivery at most this
alter table settings add column if not exists free_max_m numeric not null default 1500;           -- furthest a vendor may deliver free (road metres)
alter table settings add column if not exists vendor_fee_rate numeric not null default 0;         -- ChopPool fee on meals after the free ones (0.05 = 5%)
alter table settings add column if not exists vendor_fee_free int not null default 5;             -- meals in each pool with no fee
alter table settings drop constraint if exists settings_vendor_fee_check;
alter table settings add constraint settings_vendor_fee_check check (vendor_fee_rate between 0 and 0.5 and vendor_fee_free between 0 and 100);

-- ---------- Vendors ----------
alter table kitchens add column if not exists free_m numeric;                     -- vendor's free-delivery distance by road (metres); null = off
alter table kitchens add column if not exists free_min int not null default 0;   -- free from this many meals in the pool
alter table kitchens add column if not exists fee_ack numeric not null default 0; -- fee rate the vendor has accepted
alter table kitchens add column if not exists fee_free_ack int not null default 5;-- free meals the vendor has accepted

-- ---------- Pools keep the fee terms they started with ----------
alter table pools add column if not exists fee_rate numeric;
alter table pools add column if not exists fee_free int;

-- ---------- Orders: payment problems ----------
alter table orders add column if not exists pay_issue text;            -- null | not_found | short
alter table orders add column if not exists amount_received numeric;   -- what actually arrived when it was short
alter table orders drop constraint if exists orders_pay_issue_check;
alter table orders add constraint orders_pay_issue_check check (pay_issue is null or pay_issue in ('not_found', 'short'));

-- ---------- Building waitlist ----------
create table if not exists site_waiters (
  site_id uuid not null references sites on delete cascade,
  user_id uuid,
  endpoint text,
  created_at timestamptz not null default now(),
  notified_at timestamptz);
create unique index if not exists site_waiters_uniq on site_waiters (site_id, coalesce(user_id::text, ''), coalesce(endpoint, ''));
alter table site_waiters enable row level security;
drop policy if exists "team waiters" on site_waiters;
create policy "team waiters" on site_waiters for select to authenticated using (is_admin());

-- ---------- Lunch every day, weekends included ----------
create or replace function current_order_date() returns date
language sql stable set search_path = public as $$
  select case when (now() at time zone 'utc')::time >= (select cutoff from settings where id = 1)
              then (now() at time zone 'utc')::date + 1
              else (now() at time zone 'utc')::date end;
$$;

-- ---------- How long a vendor has to confirm a new pool ----------
-- Same-day pools: the usual minutes. Pools for a later day: until the "confirm by" time that morning (never after orders close).
create or replace function wait_deadline(p_created timestamptz, p_date date) returns timestamptz
language sql stable security definer set search_path = public as $$
  select case when p_date > (p_created at time zone 'utc')::date
              then (p_date + least(s.next_day_confirm_by, s.cutoff)) at time zone 'utc'
              else p_created + make_interval(mins => s.accept_timeout_min) end
  from settings s where s.id = 1;
$$;

-- ---------- Free delivery by the vendor ----------
-- The vendor's own runner brings it when the building is within their free distance (and the admin limit) and the pool has enough meals.
create or replace function pool_free(p uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(k.free_m > 0 and k.lat is not null and st.lat is not null
           and dist_m(k.lat, k.lng, st.lat, st.lng) * 1.3 <= least(k.free_m, s.free_max_m)
           and pool_meals(pl.id) >= coalesce(k.free_min, 0), false)
  from pools pl join kitchens k on k.id = pl.kitchen_id join sites st on st.id = pl.site_id cross join settings s
  where pl.id = p and s.id = 1;
$$;

create or replace function pool_trip(p uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select case
    when pool_free(p) then 0
    when coalesce(k.lat, case when k.added_by_customer then st.lat end) is null or st.lat is null then s.trip_cost
    else round(s.base_fare + s.per_km * dist_m(
           coalesce(k.lat, case when k.added_by_customer then st.lat end),
           coalesce(k.lng, case when k.added_by_customer then st.lng end),
           st.lat, st.lng) / 1000 * 1.3)
  end
  from pools pl join kitchens k on k.id = pl.kitchen_id join sites st on st.id = pl.site_id cross join settings s
  where pl.id = p and s.id = 1;
$$;

create or replace view public_menus as
  select k.id, k.public_name, k.tagline, k.capacity, k.site_id, k.added_by_customer, k.lat, k.lng,
         case when k.free_m > 0 then least(k.free_m, s.free_max_m) end as free_m, k.free_min
  from kitchens k cross join settings s where k.active and s.id = 1;
grant select on public_menus to anon, authenticated;

-- Vendor sets their free-delivery distance (0 or null switches it off)
create or replace function vendor_set_free(p_token text, p_m numeric, p_min int)
returns json language plpgsql security definer set search_path = public as $$
declare k kitchens; s settings;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  select * into s from settings where id = 1;
  if k.lat is null then raise exception 'Ask ChopPool to pin your kitchen on the map first.'; end if;
  update kitchens set free_m = case when coalesce(p_m, 0) <= 0 then null else least(round(p_m), s.free_max_m) end,
                      free_min = greatest(0, least(coalesce(p_min, 0), 50))
  where id = k.id returning * into k;
  return json_build_object('free_m', k.free_m, 'free_min', k.free_min);
end $$;
grant execute on function vendor_set_free(text, numeric, int) to anon, authenticated;

-- ---------- Vendor fee on bigger pools ----------
-- A new pool starts with the better of the terms the vendor accepted and today's terms.
create or replace function pools_fee_terms() returns trigger language plpgsql security definer set search_path = public as $$
declare k kitchens; s settings;
begin
  select * into k from kitchens where id = new.kitchen_id; select * into s from settings where id = 1;
  if new.fee_rate is null then new.fee_rate := least(coalesce(k.fee_ack, 0), s.vendor_fee_rate); end if;
  if new.fee_free is null then new.fee_free := greatest(coalesce(k.fee_free_ack, 5), s.vendor_fee_free); end if;
  return new;
end $$;
drop trigger if exists pools_fee_terms on pools;
create trigger pools_fee_terms before insert on pools for each row execute function pools_fee_terms();

-- ChopPool's fee for one pool: rate x the food value of the meals after the free ones (average meal price)
create or replace function pool_fee(p uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(round(coalesce(pl.fee_rate, 0) * x.food * greatest(0, x.meals - coalesce(pl.fee_free, 5)) / nullif(x.meals, 0), 2), 0)
  from pools pl,
       lateral (select coalesce(sum((coalesce(quote_price, unit_price) + addons_total) * qty), 0) as food, coalesce(sum(qty), 0) as meals
                from orders where pool_id = pl.id and status in ('paid', 'collected')) x
  where pl.id = p;
$$;

create or replace function kitchen_accept_terms(p_token text)
returns json language plpgsql security definer set search_path = public as $$
declare k kitchens; s settings;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  select * into s from settings where id = 1;
  update kitchens set fee_ack = s.vendor_fee_rate, fee_free_ack = s.vendor_fee_free where id = k.id;
  -- Pools still waiting for this vendor take the terms they just accepted
  update pools set fee_rate = s.vendor_fee_rate, fee_free = s.vendor_fee_free where kitchen_id = k.id and status = 'waiting';
  return json_build_object('rate', s.vendor_fee_rate, 'free', s.vendor_fee_free);
end $$;
grant execute on function kitchen_accept_terms(text) to anon, authenticated;

-- Confirming a day needs today's terms accepted when they are less favourable than the ones the vendor agreed
create or replace function kitchen_open_day(p_token text, p_date date)
returns void language plpgsql security definer set search_path = public as $$
declare k kitchens; s settings;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  select * into s from settings where id = 1;
  if s.vendor_fee_rate > k.fee_ack or s.vendor_fee_free < k.fee_free_ack then
    raise exception 'Accept the new ChopPool fee terms first.';
  end if;
  update kitchens set paused_dates = array_remove(paused_dates, p_date) where id = k.id;
  insert into kitchen_days (kitchen_id, order_date) values (k.id, p_date) on conflict do nothing;
  update pools set status = 'collecting', fee_rate = least(k.fee_ack, s.vendor_fee_rate), fee_free = greatest(k.fee_free_ack, s.vendor_fee_free)
  where kitchen_id = k.id and order_date = p_date and status = 'waiting';
end $$;

-- ---------- The vendor's own runner delivers free pools ----------
create or replace function kitchen_update(p_token text, p_pool uuid, p_status text)
returns void language plpgsql security definer set search_path = public as $$
declare p pools; k kitchens;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This seller link is not valid.'; end if;
  select * into p from pools where id = p_pool and kitchen_id = k.id;
  if not found then raise exception 'That pool is not for you.'; end if;
  if p_status = 'accepted' then
    if (now() at time zone 'utc') < p.order_date + (select cutoff from settings where id = 1) then
      raise exception 'Orders are still coming in. Confirm the final batch once the pool closes.';
    end if;
  elsif p_status in ('picked_up', 'arriving', 'delivered') then
    if k.delivery_mode <> 'runner' and not pool_free(p.id) then raise exception 'A ChopPool rider delivers this pool.'; end if;
  elsif p_status <> 'ready' then
    raise exception 'Unknown step.';
  end if;
  update pools set status = p_status,
    accepted_at  = case when p_status = 'accepted'  then coalesce(accepted_at, now()) else accepted_at end,
    ready_at     = case when p_status = 'ready'     then now() else ready_at end,
    picked_up_at = case when p_status = 'picked_up' then now() else picked_up_at end,
    arriving_at  = case when p_status = 'arriving'  then now() else arriving_at end,
    delivered_at = case when p_status = 'delivered' then now() else delivered_at end
  where id = p.id and status not in ('waiting', 'cancelled');
end $$;

create or replace function collect_code(p_token text, p_code text, p_date date, p_pool uuid default null)
returns json language plpgsql security definer set search_path = public as $$
declare v text := norm_code(p_code); n int; v_done int; who text; v_ids uuid[]; v_name text; v_items text; v_qty int; v_paid boolean;
begin
  select count(*), count(*) filter (where o2.status = 'collected'),
         array_agg(o2.id order by o2.created_at) filter (where o2.status <> 'collected'),
         (array_agg(o2.customer_name order by o2.created_at))[1],
         string_agg(o2.qty || ' × ' || o2.item_name, ' + ' order by o2.created_at) filter (where o2.status <> 'collected'),
         sum(o2.qty) filter (where o2.status <> 'collected'),
         bool_and(o2.status in ('paid', 'collected'))
    into n, v_done, v_ids, v_name, v_items, v_qty, v_paid
    from orders o2
    join pools p on p.id = o2.pool_id
    left join riders r on r.id = p.rider_id
    join sites si on si.id = o2.site_id
    join kitchens k on k.id = o2.kitchen_id
   where o2.order_date = p_date and o2.code = v and o2.status in ('pending', 'paid', 'collected')
     and (p_pool is null or o2.pool_id = p_pool)
     and (r.token = p_token or si.host_token = p_token or (k.token = p_token and (k.delivery_mode = 'runner' or pool_free(p.id))));
  if n = 0 then raise exception 'No order with code % for you today.', coalesce(nullif(v, ''), p_code); end if;
  if v_done = n then raise exception 'Code % was already collected.', v; end if;
  who := case when exists (select 1 from riders where token = p_token) then 'rider'
              when exists (select 1 from kitchens where token = p_token) then 'runner' else 'host' end;
  update orders set status = 'collected', collected_at = now(), collected_by = who where id = any(v_ids);
  return json_build_object('name', v_name, 'items', v_items, 'item_name', v_items, 'qty', v_qty, 'was_paid', v_paid, 'code', v);
end $$;
grant execute on function collect_code(text, text, date, uuid) to anon, authenticated;

-- ---------- Housekeeping: next-day deadlines and unpaid orders at cut-off ----------
create or replace function housekeeping() returns void
language plpgsql volatile security definer set search_path = public as $$
declare s settings;
begin
  select * into s from settings where id = 1;

  -- Vendors who didn't confirm in time: confirmed payments come back to the wallet (account holders) or by MoMo (guests)
  with expired as (
    update pools set status = 'cancelled'
    where status = 'waiting' and now() >= wait_deadline(created_at, order_date)
    returning id)
  update orders o set status = 'cancelled', cancel_reason = 'The seller did not confirm in time',
                      refund_due = case when o.status in ('paid', 'collected') then greatest(0, order_total(o) - o.wallet_used) else 0 end,
                      refund_needed = (o.momo_ref is not null and not (o.user_id is not null and o.status in ('paid', 'collected')))
  from expired e where o.pool_id = e.id and o.status <> 'cancelled';

  -- Payment never found by the time orders close: cancelled; anything that did arrive (short payment) goes back
  update orders set status = 'cancelled', cancel_reason = 'Payment not received',
                    refund_due = coalesce(amount_received, 0),
                    refund_needed = coalesce(amount_received, 0) > 0 and user_id is null
  where status = 'pending' and pay_issue is not null and (now() at time zone 'utc') >= order_date + s.cutoff;

  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.refund_due, 'Money back: payment was short, code ' || o.code, o.id
  from orders o
  where o.status = 'cancelled' and o.cancel_reason = 'Payment not received' and o.refund_due > 0 and o.user_id is not null and not o.refund_needed
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.reason like 'Money back:%');

  -- Wallet part of any cancelled order goes back to the wallet
  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.wallet_used, 'Refund: ' || coalesce(o.cancel_reason, 'order cancelled'), o.id
  from orders o
  where o.status = 'cancelled' and o.wallet_used > 0 and o.user_id is not null
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.amount > 0 and w.reason like 'Refund:%');

  -- MoMo part of a confirmed payment, for account holders, once (never when ChopPool refunds the MoMo instead)
  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.refund_due, 'Money back: the vendor didn''t confirm, code ' || o.code, o.id
  from orders o
  where o.status = 'cancelled' and o.refund_due > 0 and o.user_id is not null and not o.refund_needed
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.reason like 'Money back:%');

  update orders set status = 'cancelled', cancel_reason = 'Special request not paid before cut-off'
  where status in ('quote_requested', 'quoted')
    and (now() at time zone 'utc') >= order_date + s.cutoff;
end $$;

-- ---------- Customers fix a payment we couldn't find ----------
create or replace function fix_payment(p_order uuid, p_phone text, p_ref text)
returns json language plpgsql security definer set search_path = public as $$
declare o orders; s settings; v_ref text := upper(regexp_replace(coalesce(p_ref, ''), '\s', '', 'g'));
begin
  select * into o from orders where id = p_order;
  if not found then raise exception 'Order not found.'; end if;
  if not ((auth.uid() is not null and o.user_id = auth.uid())
          or regexp_replace(coalesce(p_phone, ''), '\D', '', 'g') = regexp_replace(coalesce(o.phone, ''), '\D', '', 'g')) then
    raise exception 'This order isn''t yours.';
  end if;
  if o.status <> 'pending' or o.pay_issue is null then raise exception 'This payment doesn''t need fixing.'; end if;
  select * into s from settings where id = 1;
  if (now() at time zone 'utc') >= o.order_date + s.cutoff then raise exception 'Orders have closed for this day.'; end if;
  if v_ref !~ '^[A-Z0-9.]{6,30}$' then raise exception 'Enter the MoMo transaction ID from your payment message.'; end if;
  update orders set momo_ref = case when o.pay_issue = 'short' and o.momo_ref is not null then left(o.momo_ref || ' + ' || v_ref, 120) else v_ref end,
                    pay_issue = null
  where id = o.id;
  return json_build_object('ok', true);
end $$;
grant execute on function fix_payment(uuid, text, text) to anon, authenticated;

drop function if exists my_orders(uuid[]);
create function my_orders(p_ids uuid[])
returns table (id uuid, order_date date, code text, status text, qty int, item_name text, site_id uuid,
               kitchen_id uuid, pool_seq int, pool_status text, special_request text, quote_price numeric,
               amount_due numeric, cancel_reason text, unit_price numeric, addons jsonb, addons_total numeric,
               max_fee numeric, service_fee numeric, wallet_used numeric, saving numeric, has_account boolean,
               refund_needed boolean, parent_id uuid, fee_per_meal boolean, item_id uuid, pool_id uuid, created_at timestamptz,
               refund_due numeric, my_rating int, my_photo text, pay_issue text, amount_received numeric, momo_ref text, wait_until timestamptz, vendor_delivers boolean)
language sql stable security definer set search_path = public as $$
  select o.id, o.order_date, o.code, o.status, o.qty, o.item_name, o.site_id, o.kitchen_id, p.seq, p.status,
         o.special_request, o.quote_price,
         order_total(o) - o.wallet_used,
         o.cancel_reason, o.unit_price, o.addons, o.addons_total, o.max_fee, o.service_fee, o.wallet_used,
         case when o.status in ('pending', 'paid', 'collected') and p.status <> 'cancelled' then order_cashback(o.id) else 0 end,
         o.user_id is not null, o.refund_needed, o.parent_id, o.fee_per_meal, o.item_id, o.pool_id, o.created_at, o.refund_due,
         r.rating, r.photo_url, o.pay_issue, o.amount_received, o.momo_ref,
         case when p.status = 'waiting' then wait_deadline(p.created_at, p.order_date) end, pool_free(p.id)
  from orders o join pools p on p.id = o.pool_id left join reviews r on r.order_id = o.id
  where (o.id = any(p_ids) or o.parent_id = any(p_ids) or (auth.uid() is not null and o.user_id = auth.uid()))
    and o.order_date >= (now() at time zone 'utc')::date - 1
  order by o.created_at desc;
$$;
grant execute on function my_orders(uuid[]) to anon, authenticated;

-- ---------- Home board: each pool says when the vendor must confirm by, and whether the vendor delivers free ----------
create or replace function board_data(p_date date) returns json
language plpgsql volatile security definer set search_path = public as $$
begin
  perform housekeeping();
  return json_build_object(
    'pools', coalesce((select json_agg(x) from (select p.id, p.order_date, p.site_id, p.kitchen_id, p.seq, p.status, p.created_at, pool_meals(p.id) as meals,
                                                       case when p.status = 'waiting' then wait_deadline(p.created_at, p.order_date) end as wait_until,
                                                       pool_free(p.id) as free
                                                  from pools p where p.order_date = p_date and p.status <> 'cancelled') x), '[]'::json),
    'load', coalesce((select json_object_agg(kitchen_id, meals) from (select kitchen_id, sum(qty)::int as meals from orders
                                                  where order_date = p_date and status <> 'cancelled' group by 1) l), '{}'::json),
    'activity', coalesce((select json_agg(a order by a.created_at desc) from (select * from recent_activity order by created_at desc limit 50) a), '[]'::json),
    'open', coalesce((select json_agg(k.id) from kitchens k where k.active and kitchen_is_open(k.id, p_date)), '[]'::json));
end $$;
grant execute on function board_data(date) to anon, authenticated;

-- ---------- Vendor page: fee terms, free delivery and deadlines ----------
create or replace function kitchen_view(p_token text, p_date date)
returns json language plpgsql volatile security definer set search_path = public as $$
declare k kitchens; s settings;
begin
  perform housekeeping();
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid. Ask ChopPool for a new one.'; end if;
  select * into s from settings where id = 1;
  return json_build_object(
    'kitchen', json_build_object('name', k.name, 'public_name', k.public_name, 'capacity', k.capacity,
                                 'delivery_mode', k.delivery_mode, 'added_by_customer', k.added_by_customer,
                                 'open', kitchen_is_open(k.id, p_date), 'listing_status', k.listing_status, 'listing', k.listing,
                                 'auto_days', k.auto_days, 'paused', p_date = any(k.paused_dates),
                                 'confirmed', exists (select 1 from kitchen_days where kitchen_id = k.id and order_date = p_date),
                                 'has_pin', k.lat is not null, 'free_m', k.free_m, 'free_min', k.free_min, 'free_max_m', s.free_max_m,
                                 'fee_ack', k.fee_ack, 'fee_free_ack', k.fee_free_ack, 'fee_rate', s.vendor_fee_rate, 'fee_free', s.vendor_fee_free,
                                 'next_day_confirm_by', s.next_day_confirm_by),
    'menu', coalesce((select json_agg(json_build_object('id', id, 'name', name, 'price', price, 'addons', addons,
                                                        'photo_url', photo_url, 'icon', icon) order by name)
                      from menu_items where kitchen_id = k.id and active), '[]'::json),
    'pools', coalesce((
      select json_agg(json_build_object(
        'id', p.id, 'seq', p.seq, 'status', p.status, 'site', si.name, 'drop_point', si.drop_point,
        'handoff', si.handoff, 'host_label', si.host_label, 'created_at', p.created_at,
        'wait_until', case when p.status = 'waiting' then wait_deadline(p.created_at, p.order_date) end,
        'free', pool_free(p.id), 'fee_rate', p.fee_rate, 'fee_free', p.fee_free, 'fee', pool_fee(p.id),
        'orders', (select json_agg(json_build_object('id', o.id, 'code', o.code, 'qty', o.qty, 'item_name', o.item_name,
                                                     'unit_price', o.unit_price, 'addons_total', o.addons_total,
                                                     'addons', o.addons, 'note', o.note, 'special_request', o.special_request,
                                                     'quote_price', o.quote_price, 'status', o.status, 'parent_id', o.parent_id,
                                                     'paid', o.status in ('paid', 'collected'), 'collected', o.status = 'collected')
                                   order by o.code, o.created_at)
                   from orders o where o.pool_id = p.id and o.status <> 'cancelled'))
        order by si.name, p.seq)
      from pools p join sites si on si.id = p.site_id
      where p.kitchen_id = k.id and p.order_date = p_date and p.status <> 'cancelled' and pool_meals(p.id) > 0
    ), '[]'::json));
end $$;

-- ---------- Building requests join a waitlist ----------
drop function if exists request_site(text, text, double precision, double precision, text);
create or replace function request_site(p_name text, p_drop_point text, p_lat double precision, p_lng double precision,
                                        p_note text default null, p_endpoint text default null)
returns json language plpgsql security definer set search_path = public as $$
declare si sites; v_joined boolean := false; v_n int;
begin
  if char_length(trim(coalesce(p_name, ''))) < 3 then raise exception 'Add the building''s name.'; end if;
  if char_length(trim(coalesce(p_drop_point, ''))) < 3 then raise exception 'Say where the food should be dropped, like "Main gate".'; end if;
  if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then raise exception 'Drop a pin on the map first.'; end if;
  if p_endpoint is not null and (p_endpoint !~ '^https://' or length(p_endpoint) > 1000) then p_endpoint := null; end if;
  -- Already requested? Same name, or a pending building within 80 m: join its waitlist instead
  select * into si from sites
   where status = 'pending' and not archived
     and (lower(regexp_replace(name, '\s+', ' ', 'g')) = lower(regexp_replace(trim(p_name), '\s+', ' ', 'g'))
          or (lat is not null and dist_m(lat, lng, p_lat, p_lng) <= 80))
   order by created_at limit 1;
  if found then
    v_joined := true;
  else
    if (select count(*) from sites where status = 'pending' and created_at > now() - interval '1 day') >= 30 then
      raise exception 'Too many building requests today. Please try again tomorrow.';
    end if;
    insert into sites (name, drop_point, lat, lng, status, requested_by, request_note)
    values (trim(p_name), trim(p_drop_point), p_lat, p_lng, 'pending', auth.uid(), nullif(trim(coalesce(p_note, '')), ''))
    returning * into si;
  end if;
  if auth.uid() is not null or p_endpoint is not null then
    insert into site_waiters (site_id, user_id, endpoint) values (si.id, auth.uid(), p_endpoint) on conflict do nothing;
  end if;
  select count(*) into v_n from site_waiters where site_id = si.id;
  return json_build_object('id', si.id, 'name', si.name, 'status', si.status, 'joined', v_joined, 'waiting', greatest(v_n, 1));
end $$;
grant execute on function request_site(text, text, double precision, double precision, text, text) to anon, authenticated;

-- Merge a duplicate building into the right one (team only)
create or replace function admin_merge_sites(p_from uuid, p_into uuid)
returns text language plpgsql security definer set search_path = public as $$
declare a sites; b sites; n int;
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  if p_from = p_into then raise exception 'Pick two different buildings.'; end if;
  select * into a from sites where id = p_from; select * into b from sites where id = p_into;
  if a.id is null or b.id is null then raise exception 'Building not found.'; end if;
  update pools set site_id = b.id, seq = seq + 100 where site_id = a.id;
  update orders set site_id = b.id where site_id = a.id;
  get diagnostics n = row_count;
  update kitchens set site_id = b.id where site_id = a.id;
  insert into site_waiters (site_id, user_id, endpoint, created_at)
    select b.id, user_id, endpoint, created_at from site_waiters where site_id = a.id on conflict do nothing;
  delete from site_waiters where site_id = a.id;
  update sites set archived = true, status = case when status = 'pending' then 'declined' else status end,
                   request_note = left(coalesce(request_note || ' · ', '') || 'Merged into ' || b.name, 300)
  where id = a.id;
  return a.name || ' merged into ' || b.name || (case when n > 0 then ' (' || n || ' orders moved)' else '' end) || '.';
end $$;
grant execute on function admin_merge_sites(uuid, uuid) to authenticated;

-- Weekly report: full 7-day weeks now, and ChopPool's fee is the vendor fee actually charged on each pool
create or replace function admin_weekly_report(p_week_start date) returns json
language plpgsql stable security definer set search_path = public as $$
declare s settings; w0 date := p_week_start; w1 date := p_week_start + 6; v0 date := p_week_start - 7; v1 date := p_week_start - 1;
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  select * into s from settings where id = 1;
  return (
  with o as (select o.*, p.status as pool_status from orders o join pools p on p.id = o.pool_id where o.order_date between v0 and w1),
  live as (select * from o where status in ('paid', 'collected', 'pending')),
  cur as (select * from live where order_date between w0 and w1),
  prev as (select * from live where order_date between v0 and v1),
  pl as (select p.*, pool_meals(p.id) as meals from pools p where p.order_date between v0 and w1),
  firsts as (select phone, min(order_date) as first_day from orders where status in ('paid', 'collected', 'pending') group by phone),
  head as (
    select wk, sum(qty)::int as meals, count(*) filter (where parent_id is null)::int as orders, count(distinct phone)::int as customers,
           count(distinct phone) filter (where (select first_day from firsts f where f.phone = x.phone) >= x.ws)::int as new_customers
    from (select *, 'cur' as wk, w0 as ws from cur union all select *, 'prev', v0 from prev) x group by wk),
  rep as (
    select wk, round(100.0 * count(*) filter (where n >= 2) / nullif(count(*), 0))::int as repeat_rate
    from (select 'cur' as wk, phone, count(distinct order_date) as n from live where order_date between w0 - 7 and w1 and phone in (select phone from cur) group by phone
          union all select 'prev', phone, count(distinct order_date) from live where order_date between v0 - 7 and v1 and phone in (select phone from prev) group by phone) r group by wk),
  pools_w as (
    select case when order_date >= w0 then 'cur' else 'prev' end as wk, round(avg(meals), 1) as avg_meals,
           count(*) filter (where meals >= s.max_meals)::int as filled, count(*)::int as pools
    from pl where status <> 'cancelled' and meals > 0 group by 1),
  canc as (select case when order_date >= w0 then 'cur' else 'prev' end as wk, count(*)::int as n from o where status = 'cancelled' group by 1)
  select json_build_object(
    'week_start', w0, 'week_end', w1,
    'headline', (select json_object_agg(h.wk, json_build_object('meals', h.meals, 'orders', h.orders, 'customers', h.customers, 'new_customers', h.new_customers,
                    'repeat_rate', (select repeat_rate from rep where rep.wk = h.wk), 'avg_meals', (select avg_meals from pools_w where pools_w.wk = h.wk),
                    'pools', (select pools from pools_w where pools_w.wk = h.wk), 'filled', (select filled from pools_w where pools_w.wk = h.wk),
                    'cancelled', coalesce((select n from canc where canc.wk = h.wk), 0))) from head h),
    'money', case when is_super() then (select json_build_object(
        'food', round(coalesce(sum((coalesce(quote_price, unit_price) + addons_total) * qty), 0), 2),
        'commission', round(coalesce((select sum(pool_fee(p2.id)) from pools p2 where p2.order_date between w0 and w1 and p2.status <> 'cancelled'), 0), 2),
        'service_fees', round(coalesce(sum(service_fee * case when fee_per_meal then qty else 1 end), 0), 2),
        'cashback', round(coalesce(sum(case when parent_id is null and status in ('paid', 'collected') then order_cashback(id) else 0 end), 0), 2),
        'refunds', round(coalesce((select sum(amount) from wallet_entries where amount > 0 and reason like 'Refund%' and created_at::date between w0 and w1 + 2), 0), 2),
        'momo_refunds', (select count(*) from orders where refund_needed and order_date between w0 and w1),
        'wallets_owed', round(coalesce((select sum(wallet_balance(u)) from (select distinct user_id as u from orders where user_id is not null union select distinct user_id from wallet_entries) us), 0), 2))
      from cur) end,
    'buildings', coalesce((select json_agg(b order by b.meals desc) from (
        select si.name, sum(c.qty)::int as meals, count(distinct c.pool_id)::int as pools,
               round(sum(c.qty)::numeric / nullif(count(distinct c.pool_id), 0), 1) as avg_pool,
               coalesce((select sum(qty) from prev where prev.site_id = si.id), 0)::int as prev_meals
        from cur c join sites si on si.id = c.site_id group by si.id, si.name order by 2 desc limit 15) b), '[]'::json),
    'quiet', coalesce((select json_agg(q) from (
        select si.name, sum(p.qty)::int as prev_meals from prev p join sites si on si.id = p.site_id
        where not exists (select 1 from cur c where c.site_id = p.site_id) group by si.name order by 2 desc) q), '[]'::json),
    'customers', coalesce((select json_agg(c2) from (
        select (array_agg(customer_name order by created_at desc))[1] as name,
               (select si.name from cur c3 join sites si on si.id = c3.site_id where c3.phone = c.phone group by si.name order by count(*) desc limit 1) as building,
               case when is_super() then c.phone end as phone,
               count(*) filter (where parent_id is null)::int as orders, sum(qty)::int as meals
        from cur c group by c.phone order by sum(qty) desc, count(*) desc limit 15) c2), '[]'::json),
    'vendors', coalesce((select json_agg(v order by v.meals desc) from (
        select k.public_name as name, coalesce(sum(c.qty), 0)::int as meals,
               (select count(*) from pl where pl.kitchen_id = k.id and pl.order_date >= w0 and pl.status <> 'cancelled' and pl.meals > 0)::int as pools,
               (select count(*) from pl where pl.kitchen_id = k.id and pl.order_date >= w0 and pl.status = 'cancelled'
                  and exists (select 1 from orders x where x.pool_id = pl.id and x.cancel_reason = 'The seller did not confirm in time'))::int as expired,
               (select round(100.0 * count(*) filter (where pl.delivered_at <= pl.order_date + s.delivery_time + interval '15 minutes') / nullif(count(*) filter (where pl.delivered_at is not null), 0))
                  from pl where pl.kitchen_id = k.id and pl.order_date >= w0)::int as on_time,
               (select count(*) from o where o.kitchen_id = k.id and o.order_date >= w0 and o.cancel_reason like 'The seller can''t%')::int as declined,
               (select count(*) from (select phone from live where live.kitchen_id = k.id and live.order_date between w0 - 28 and w1 group by phone having count(distinct order_date) >= 2) r)::int as repeat_customers,
               cardinality(k.auto_days) > 0 as always_cooking,
               (select round(avg(r.rating), 1) from reviews r where r.kitchen_id = k.id and not r.hidden and r.created_at::date between w0 and w1 + 2) as rating
        from kitchens k left join cur c on c.kitchen_id = k.id where k.active
        group by k.id, k.public_name, k.auto_days having coalesce(sum(c.qty), 0) > 0
           or exists (select 1 from pl where pl.kitchen_id = k.id and pl.order_date >= w0)) v), '[]'::json),
    'riders', coalesce((select json_agg(r) from (
        select rd.name, count(*)::int as deliveries,
               round(100.0 * count(*) filter (where pl.delivered_at <= pl.order_date + s.delivery_time + interval '15 minutes') / nullif(count(*), 0))::int as on_time
        from pl join riders rd on rd.id = pl.rider_id where pl.order_date >= w0 and pl.delivered_at is not null group by rd.name order by 2 desc) r), '[]'::json)
  ));
end $$;
grant execute on function admin_weekly_report(date) to authenticated;

-- ============================================================
-- ChopPool update 19 (Release A: security). Safe to run more than once.
-- ============================================================

-- 1. Public views are read-only (they run with the owner's rights, so writes would bypass row security)
revoke insert, update, delete, truncate, references, trigger on
  public_sites, public_pools, kitchen_load, recent_activity, public_menus, dish_popularity, site_kitchen_counts, public_reviews, kitchen_scores
  from anon, authenticated, public;

-- 2. The activity feed no longer shows real order IDs (a one-way fingerprint instead)
drop view if exists recent_activity;
create view recent_activity as
select left(encode(sha256(convert_to(o.id::text, 'UTF8')), 'hex'), 16) as id,
       o.order_date, o.site_id, o.kitchen_id, o.pool_id, o.item_name, o.qty, o.created_at
  from orders o
 where o.status not in ('cancelled', 'quote_requested', 'quoted') and o.created_at > now() - interval '6 hours';
revoke all on recent_activity from anon, authenticated, public;
grant select on recent_activity to anon, authenticated;

-- 3. Sellers only see order IDs for special requests they need to price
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
                                 'delivery_mode', k.delivery_mode, 'added_by_customer', k.added_by_customer,
                                 'open', kitchen_is_open(k.id, p_date), 'listing_status', k.listing_status, 'listing', k.listing,
                                 'auto_days', k.auto_days, 'paused', p_date = any(k.paused_dates),
                                 'confirmed', exists (select 1 from kitchen_days where kitchen_id = k.id and order_date = p_date),
                                 'has_pin', k.lat is not null, 'free_m', k.free_m, 'free_min', k.free_min, 'free_max_m', s.free_max_m,
                                 'fee_ack', k.fee_ack, 'fee_free_ack', k.fee_free_ack, 'fee_rate', s.vendor_fee_rate, 'fee_free', s.vendor_fee_free,
                                 'next_day_confirm_by', s.next_day_confirm_by),
    'menu', coalesce((select json_agg(json_build_object('id', id, 'name', name, 'price', price, 'addons', addons,
                                                        'photo_url', photo_url, 'icon', icon) order by name)
                      from menu_items where kitchen_id = k.id and active), '[]'::json),
    'pools', coalesce((
      select json_agg(json_build_object(
        'id', p.id, 'seq', p.seq, 'status', p.status, 'site', si.name, 'drop_point', si.drop_point,
        'handoff', si.handoff, 'host_label', si.host_label, 'created_at', p.created_at,
        'wait_until', case when p.status = 'waiting' then wait_deadline(p.created_at, p.order_date) end,
        'free', pool_free(p.id), 'fee_rate', p.fee_rate, 'fee_free', p.fee_free, 'fee', pool_fee(p.id),
        'orders', (select json_agg(json_build_object('id', case when o.status in ('quote_requested', 'quoted') then o.id end, 'code', o.code, 'qty', o.qty, 'item_name', o.item_name,
                                                     'unit_price', o.unit_price, 'addons_total', o.addons_total,
                                                     'addons', o.addons, 'note', o.note, 'special_request', o.special_request,
                                                     'quote_price', o.quote_price, 'status', o.status, 'parent_id', o.parent_id,
                                                     'paid', o.status in ('paid', 'collected'), 'collected', o.status = 'collected')
                                   order by o.code, o.created_at)
                   from orders o where o.pool_id = p.id and o.status <> 'cancelled'))
        order by si.name, p.seq)
      from pools p join sites si on si.id = p.site_id
      where p.kitchen_id = k.id and p.order_date = p_date and p.status <> 'cancelled' and pool_meals(p.id) > 0
    ), '[]'::json));
end $function$;

-- 4. Internal helpers can't be called from outside (functions that use them still work)
do $$ declare f text; begin
  foreach f in array array['fee_for(integer)', 'fee_for(integer, numeric)', 'new_code(uuid, date, uuid)', 'order_cashback(uuid)', 'pool_fee(uuid)', 'pool_free(uuid)',
                           'pool_meals(uuid)', 'pool_trip(uuid)', 'wait_deadline(timestamp with time zone, date)', 'wallet_balance(uuid)'] loop
    if to_regprocedure('public.' || f) is not null then
      execute format('revoke execute on function public.%s from public, anon, authenticated', f);
    end if;
  end loop;
end $$;

-- 5. Owner-only money settings, enforced by the database
create or replace function settings_owner_guard() returns trigger language plpgsql as $$
begin
  if current_user in ('authenticated', 'anon') and not is_super()
     and (new.vendor_fee_rate is distinct from old.vendor_fee_rate or new.vendor_fee_free is distinct from old.vendor_fee_free) then
    raise exception 'Only the owner can change the ChopPool vendor fee.';
  end if;
  return new;
end $$;
drop trigger if exists settings_owner_guard on settings;
create trigger settings_owner_guard before update on settings for each row execute function settings_owner_guard();

-- 6. Wallet credits and debits: owner only (coordinators can still see wallets)
drop policy if exists "admin wallets" on wallet_entries;
drop policy if exists "team wallets read" on wallet_entries;
drop policy if exists "owner wallets" on wallet_entries;
create policy "team wallets read" on wallet_entries for select to authenticated using (is_admin());
create policy "owner wallets" on wallet_entries for all to authenticated using (is_super()) with check (is_super());

-- 7. Coordinators can only change payment checks, status and refund flags on orders
create or replace function orders_coordinator_guard() returns trigger language plpgsql as $$
declare a jsonb; b jsonb; k text;
begin
  if current_user not in ('authenticated', 'anon') or is_super() then return new; end if;
  a := to_jsonb(old); b := to_jsonb(new);
  for k in select key from jsonb_each(b) loop
    if k in ('status', 'pay_issue', 'amount_received', 'refund_needed', 'collected_at', 'collected_by') then continue; end if;
    if k = 'refund_due' and coalesce((b->>k)::numeric, 0) = 0 then continue; end if;
    if (a->k) is distinct from (b->k) then raise exception 'Coordinators can''t change % on an order. Ask the owner.', k; end if;
  end loop;
  return new;
end $$;
drop trigger if exists orders_coordinator_guard on orders;
create trigger orders_coordinator_guard before update on orders for each row execute function orders_coordinator_guard();
-- Coordinators can't delete orders either
drop policy if exists "admin orders" on orders;
drop policy if exists "team orders" on orders;
drop policy if exists "team orders update" on orders;
drop policy if exists "owner orders" on orders;
create policy "team orders" on orders for select to authenticated using (is_admin());
create policy "team orders update" on orders for update to authenticated using (is_admin()) with check (is_admin());
create policy "owner orders" on orders for all to authenticated using (is_super()) with check (is_super());

-- ============================================================
-- ChopPool update 20 (Release B: money, order flow, admin control). Safe to run more than once.
-- ============================================================

-- Settings
alter table settings add column if not exists trip_max numeric not null default 80;            -- safety ceiling on a whole trip (GHS)
alter table settings add column if not exists quote_pay_min int not null default 15;           -- minutes to pay a priced special order
alter table settings add column if not exists auto_receive_min int not null default 120;       -- "Got my food" confirms itself after this
alter table settings add column if not exists admin_idle_min int not null default 15;          -- admin screen timeout
alter table settings add column if not exists cashback_ledger_from timestamptz;
update settings set cashback_ledger_from = coalesce(cashback_ledger_from, now()) where id = 1;

-- Orders: received / problem / special-order payment window / pool switch / refund records / solo answer
alter table orders add column if not exists received_at timestamptz;
alter table orders add column if not exists problem text;
alter table orders add column if not exists problem_at timestamptz;
alter table orders add column if not exists problem_resolved_at timestamptz;
alter table orders add column if not exists problem_note text;
alter table orders add column if not exists cashback_posted boolean not null default false;
alter table orders add column if not exists quoted_at timestamptz;
alter table orders add column if not exists quote_pay_by timestamptz;
alter table orders add column if not exists carried_amount numeric not null default 0;
alter table orders add column if not exists moved_from uuid;
alter table orders add column if not exists refund_amount numeric;
alter table orders add column if not exists refund_ref text;
alter table orders add column if not exists refunded_at timestamptz;
alter table orders add column if not exists refunded_by text;
alter table orders add column if not exists solo_choice text;

-- Pricing: every customer pays the full trip once (spread over the meals on their code); cashback returns the shared part.
-- The only cap is a safety ceiling on the whole trip.
create or replace function fee_for(p_meals integer, p_trip numeric) returns numeric language sql stable security definer set search_path = public as $$
  select case when p_meals <= 0 then ceil(least(coalesce(p_trip, s.trip_cost), s.trip_max) * 2) / 2
              else ceil(least(coalesce(p_trip, s.trip_cost), s.trip_max) / p_meals * 2) / 2 end
  from settings s where s.id = 1;
$$;
create or replace function fee_for(p_meals integer) returns numeric language sql stable security definer set search_path = public as $$
  select fee_for(p_meals, null::numeric);
$$;
create or replace function pool_trip(p uuid) returns numeric language sql stable security definer set search_path = public as $$
  select case
    when pool_free(p) then 0
    when coalesce(k.lat, case when k.added_by_customer then st.lat end) is null or st.lat is null then least(s.trip_cost, s.trip_max)
    else least(s.trip_max, round(s.base_fare + s.per_km * dist_m(
           coalesce(k.lat, case when k.added_by_customer then st.lat end),
           coalesce(k.lng, case when k.added_by_customer then st.lng end),
           st.lat, st.lng) / 1000 * 1.3))
  end
  from pools pl join kitchens k on k.id = pl.kitchen_id join sites st on st.id = pl.site_id cross join settings s
  where pl.id = p and s.id = 1;
$$;

-- One order for the steps every screen shows
create or replace function step_rank(p text) returns int language sql immutable as $$
  select case p when 'waiting' then 0 when 'collecting' then 1 when 'accepted' then 2 when 'ready' then 3
                when 'picked_up' then 4 when 'arriving' then 5 when 'delivered' then 6 else -1 end;
$$;

-- Wallet = fixed entries only (cashback is posted once, as its own line, when the order is received)
create or replace function wallet_balance(p_user uuid) returns numeric language sql stable security definer set search_path = public as $$
  select round(coalesce((select sum(amount) from wallet_entries where user_id = p_user), 0), 2);
$$;
create or replace function my_wallet() returns json language plpgsql stable security definer set search_path = public as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'Sign in to see your wallet.'; end if;
  return json_build_object(
    'balance', wallet_balance(v_uid),
    'pending', coalesce((select round(sum(order_cashback(o.id)), 2) from orders o join pools p on p.id = o.pool_id cross join settings s
                         where s.id = 1 and o.user_id = v_uid and o.parent_id is null and o.status in ('paid', 'collected') and not o.cashback_posted
                           and p.status <> 'cancelled' and (now() at time zone 'utc') >= o.order_date + s.cutoff), 0),
    'entries', coalesce((select json_agg(x order by x.at desc) from (
        select created_at as at, amount, reason from wallet_entries where user_id = v_uid order by created_at desc limit 60) x), '[]'::json));
end $$;

-- "Got my food" / "Report a problem" (owner of the order: the account, or the phone holding the order's private ID)
create or replace function confirm_received(p_order uuid) returns void language plpgsql security definer set search_path = public as $$
begin
  update orders set received_at = coalesce(received_at, now())
   where id = p_order and parent_id is null and status = 'collected' and (user_id is null or user_id = auth.uid());
  perform housekeeping();
end $$;
create or replace function report_problem(p_order uuid, p_text text) returns void language plpgsql security definer set search_path = public as $$
begin
  if char_length(trim(coalesce(p_text, ''))) < 3 then raise exception 'Say what went wrong.'; end if;
  update orders set problem = left(trim(p_text), 500), problem_at = now(), problem_resolved_at = null
   where id = p_order and parent_id is null and status in ('paid', 'collected') and not cashback_posted
     and (user_id is null or user_id = auth.uid());
  if not found then raise exception 'This order can''t take a report any more.'; end if;
end $$;
create or replace function resolve_problem(p_order uuid, p_note text, p_credit numeric default 0) returns void language plpgsql security definer set search_path = public as $$
declare o orders;
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  if coalesce(p_credit, 0) <> 0 and not is_super() then raise exception 'Only the owner can add wallet credit.'; end if;
  update orders set problem_resolved_at = now(), problem_note = left(trim(coalesce(p_note, '')), 500) where id = p_order returning * into o;
  if coalesce(p_credit, 0) > 0 and o.user_id is not null then
    insert into wallet_entries (user_id, amount, reason, order_id) values (o.user_id, p_credit, 'Sorted: ' || coalesce(nullif(trim(p_note), ''), 'problem with code ' || o.code), o.id);
  end if;
  perform housekeeping();
end $$;

-- Solo-pool answer (Keep / Cancel / Switch), so the team can see it
create or replace function solo_choice(p_order uuid, p_choice text) returns void language plpgsql security definer set search_path = public as $$
begin
  if p_choice not in ('keep', 'cancel', 'switch', 'share') then raise exception 'Unknown choice.'; end if;
  update orders set solo_choice = p_choice where id = p_order and (user_id is null or user_id = auth.uid());
end $$;

-- Move an order to another open pool before cut-off: the money already paid moves across
create or replace function switch_order(p_from uuid, p_site uuid, p_item uuid, p_qty int, p_addons text[], p_note text, p_ref text default null)
returns json language plpgsql security definer set search_path = public as $$
declare o orders; s settings; v_paid numeric; r json; n orders; v_new_total numeric; v_diff numeric;
begin
  select * into s from settings where id = 1;
  select * into o from orders where id = p_from and parent_id is null for update;
  if not found then raise exception 'Order not found.'; end if;
  if o.user_id is not null and o.user_id is distinct from auth.uid() then raise exception 'Sign in with the account that placed this order.'; end if;
  if o.status not in ('pending', 'paid') then raise exception 'This order can''t be moved.'; end if;
  if exists (select 1 from orders c where c.parent_id = o.id and c.status <> 'cancelled') then raise exception 'Cancel the extra plates on this order first.'; end if;
  if (now() at time zone 'utc') >= o.order_date + s.cutoff then raise exception 'Orders have closed, so this order can''t move now.'; end if;
  v_paid := order_total(o);   -- everything paid for this order (MoMo, wallet and anything carried in from an earlier move)
  update orders set status = 'cancelled', cancel_reason = 'Moved to another pool', refund_needed = false, refund_due = 0, wallet_used = 0 where id = o.id;
  r := place_order(p_site, p_item, p_qty, o.customer_name, o.phone, coalesce(nullif(trim(coalesce(p_ref, '')), ''), o.momo_ref), p_addons, p_note, null, false, null);
  select * into n from orders where id = (r ->> 'id')::uuid for update;
  update orders set user_id = o.user_id, moved_from = o.id, carried_amount = least(v_paid, order_total(n)),
                    momo_ref = case when p_ref is not null and trim(p_ref) <> '' and o.momo_ref is not null then o.momo_ref || ' + ' || trim(p_ref) else n.momo_ref end,
                    status = case when o.status = 'paid' and order_total(n) <= v_paid then 'paid' else n.status end,
                    pay_issue = null
   where id = n.id returning * into n;
  v_new_total := order_total(n); v_diff := v_paid - v_new_total;
  if v_diff > 0 then
    if o.user_id is not null and o.status = 'paid' then
      insert into wallet_entries (user_id, amount, reason, order_id) values (o.user_id, v_diff, 'Money back: moved to a cheaper order, code ' || n.code, n.id);
    else
      update orders set refund_due = v_diff, refund_needed = true where id = o.id;
    end if;
  end if;
  return json_build_object('id', n.id, 'code', n.code, 'status', n.status, 'to_pay', greatest(0, -v_diff), 'refund', greatest(0, v_diff),
                           'meals', pool_meals(n.pool_id), 'pool_status', (select status from pools where id = n.pool_id), 'pool_seq', (select seq from pools where id = n.pool_id), 'order_date', n.order_date);
end $$;

-- Payments that arrived but couldn't become an order (sold out, closed): kept for a refund
create table if not exists unmatched_payments (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  name text, phone text, amount numeric, momo_ref text, reason text,
  refunded_at timestamptz, refund_ref text, refunded_by text
);
alter table unmatched_payments enable row level security;
drop policy if exists "team unmatched" on unmatched_payments;
create policy "team unmatched" on unmatched_payments for all to authenticated using (is_admin()) with check (is_admin());
create or replace function record_unmatched(p_name text, p_phone text, p_amount numeric, p_ref text, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare v_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
begin
  if char_length(trim(coalesce(p_ref, ''))) < 4 then return; end if;
  if (select count(*) from unmatched_payments where phone = v_phone and created_at > now() - interval '1 day') >= 5 then return; end if;
  if exists (select 1 from unmatched_payments where momo_ref = trim(p_ref)) then return; end if;
  insert into unmatched_payments (name, phone, amount, momo_ref, reason)
  values (left(trim(coalesce(p_name, '')), 80), v_phone, least(greatest(coalesce(p_amount, 0), 0), 5000), left(trim(p_ref), 60), left(coalesce(p_reason, ''), 200));
end $$;

-- MoMo references already used on another order (last 30 days)
create or replace function admin_refs_seen(p_refs text[], p_date date) returns json language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  return coalesce((select json_object_agg(ref, n) from (
    select trim(o.momo_ref) as ref, count(*) as n from orders o
     where trim(o.momo_ref) = any(p_refs) and o.order_date between p_date - 30 and p_date + 1 and o.status <> 'cancelled'
     group by 1 having count(*) > 1) x), '{}'::json);
end $$;

-- Payouts to sellers and riders, and what's still due
create table if not exists payouts (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  payee_type text not null check (payee_type in ('seller', 'rider')),
  kitchen_id uuid references kitchens(id),
  rider_id uuid references riders(id),
  amount numeric not null check (amount > 0),
  momo_ref text, note text, paid_by text
);
alter table payouts enable row level security;
drop policy if exists "team payouts read" on payouts;
drop policy if exists "owner payouts" on payouts;
create policy "team payouts read" on payouts for select to authenticated using (is_admin());
create policy "owner payouts" on payouts for all to authenticated using (is_super()) with check (is_super());

create or replace function admin_dues(p_from date, p_to date) returns json language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  return json_build_object(
    'sellers', coalesce((select json_agg(x order by x.due desc) from (
      select k.id, k.name, k.whatsapp,
             round(coalesce(sum(e.food) filter (where e.order_date between p_from and p_to), 0), 2) as food,
             round(coalesce(sum(e.fee) filter (where e.order_date between p_from and p_to), 0), 2) as fee,
             round(coalesce(sum(e.food - e.fee), 0) - coalesce((select sum(amount) from payouts py where py.kitchen_id = k.id and py.payee_type = 'seller'), 0), 2) as due,
             coalesce((select sum(amount) from payouts py where py.kitchen_id = k.id and py.payee_type = 'seller'), 0) as paid
        from kitchens k
        left join (select p.kitchen_id, p.order_date, p.id,
                          coalesce((select sum((coalesce(o.quote_price, o.unit_price) + o.addons_total) * o.qty) from orders o
                                     where o.pool_id = p.id and o.status in ('paid', 'collected') and (o.received_at is not null or o.cashback_posted)), 0) as food,
                          coalesce(pool_fee(p.id), 0) as fee
                     from pools p where p.status = 'delivered') e on e.kitchen_id = k.id
       group by k.id) x where x.food > 0 or x.due <> 0), '[]'::json),
    'riders', coalesce((select json_agg(x order by x.due desc) from (
      select r.id, r.name, r.phone,
             round(coalesce(sum(p.trip_cost) filter (where p.order_date between p_from and p_to), 0), 2) as trips,
             round(coalesce(sum(p.trip_cost), 0) - coalesce((select sum(amount) from payouts py where py.rider_id = r.id and py.payee_type = 'rider'), 0), 2) as due,
             coalesce((select sum(amount) from payouts py where py.rider_id = r.id and py.payee_type = 'rider'), 0) as paid
        from riders r left join pools p on p.rider_id = r.id and p.status = 'delivered'
       group by r.id) x where x.trips > 0 or x.due <> 0), '[]'::json));
end $$;

-- Activity log: who changed what, when (team actions only)
create table if not exists activity_log (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  actor text, entity text not null, entity_id text, action text not null, changes jsonb
);
alter table activity_log enable row level security;
drop policy if exists "owner log" on activity_log;
create policy "owner log" on activity_log for select to authenticated using (is_super());
create or replace function log_change() returns trigger language plpgsql security definer set search_path = public as $$
declare a jsonb := case when tg_op <> 'INSERT' then to_jsonb(old) end; b jsonb := case when tg_op <> 'DELETE' then to_jsonb(new) end; d jsonb := '{}'; k text;
begin
  if coalesce(current_setting('role', true), '') <> 'authenticated' or not is_admin() then return coalesce(new, old); end if;   -- team actions only
  if tg_op = 'UPDATE' then
    for k in select key from jsonb_each(b) loop
      if (a -> k) is distinct from (b -> k) then d := d || jsonb_build_object(k, jsonb_build_array(a -> k, b -> k)); end if;
    end loop;
    if d = '{}'::jsonb then return new; end if;
  else d := coalesce(b, a); end if;
  insert into activity_log (actor, entity, entity_id, action, changes)
  values (coalesce(auth.jwt() ->> 'email', 'unknown'), tg_table_name, coalesce(b ->> 'id', a ->> 'id'), lower(tg_op), d);
  return coalesce(new, old);
end $$;
do $$ declare t text; begin
  foreach t in array array['orders', 'wallet_entries', 'settings', 'pools', 'payouts', 'admins', 'kitchens', 'riders', 'sites', 'unmatched_payments'] loop
    execute format('drop trigger if exists log_change on %I', t);
    execute format('create trigger log_change after insert or update or delete on %I for each row execute function log_change()', t);
  end loop;
end $$;

-- Coordinators: also allowed to record refunds and close problem reports
create or replace function orders_coordinator_guard() returns trigger language plpgsql as $$
declare a jsonb; b jsonb; k text;
begin
  if current_user not in ('authenticated', 'anon') or is_super() then return new; end if;
  a := to_jsonb(old); b := to_jsonb(new);
  for k in select key from jsonb_each(b) loop
    if k in ('status', 'pay_issue', 'amount_received', 'refund_needed', 'collected_at', 'collected_by',
             'refund_amount', 'refund_ref', 'refunded_at', 'refunded_by', 'problem_resolved_at', 'problem_note') then continue; end if;
    if k = 'refund_due' and coalesce((b->>k)::numeric, 0) = 0 then continue; end if;
    if (a->k) is distinct from (b->k) then raise exception 'Coordinators can''t change % on an order. Ask the owner.', k; end if;
  end loop;
  return new;
end $$;

-- Pay for a priced special order only inside its payment window
create or replace function quote_window_guard() returns trigger language plpgsql as $$
begin
  if old.status = 'quoted' and new.status in ('pending', 'paid') and old.quote_pay_by is not null and now() > old.quote_pay_by + interval '30 seconds' then
    raise exception 'The time to pay for this special order has run out.';
  end if;
  return new;
end $$;
drop trigger if exists quote_window_guard on orders;
create trigger quote_window_guard before update on orders for each row execute function quote_window_guard();


-- ---------- updated functions ----------
CREATE OR REPLACE FUNCTION public.place_order(p_site uuid, p_item uuid, p_qty integer, p_name text, p_phone text, p_ref text, p_addons text[] DEFAULT '{}'::text[], p_note text DEFAULT NULL::text, p_special text DEFAULT NULL::text, p_use_wallet boolean DEFAULT false, p_join uuid DEFAULT NULL::uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  s settings; m menu_items; k kitchens; si sites; pl pools; par orders;
  d date := current_order_date();
  v_load int; v_code text; v_id uuid; v_add jsonb; v_add_total numeric; v_special text; v_pay json;
  v_open boolean; v_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
begin
  perform housekeeping();
  select * into s from settings where id = 1;
  select * into m from menu_items where id = p_item and active;
  if not found then raise exception 'That dish is no longer available.'; end if;
  select * into k from kitchens where id = m.kitchen_id and active;
  if not found then raise exception 'That vendor is not taking orders.'; end if;
  if p_qty is null or p_qty < 1 or p_qty > least(5, s.max_meals) then raise exception 'Choose between 1 and 5 meals.'; end if;

  v_special := nullif(trim(coalesce(p_special, '')), '');
  select coalesce(jsonb_agg(a), '[]'::jsonb), coalesce(sum((a ->> 'price')::numeric), 0)
    into v_add, v_add_total
  from jsonb_array_elements(m.addons) a where a ->> 'name' = any(coalesce(p_addons, '{}'));

  perform pg_advisory_xact_lock(hashtext('cp' || k.id::text || d::text));
  select coalesce(sum(qty), 0) into v_load from orders where kitchen_id = k.id and order_date = d and status <> 'cancelled'
     and not (status = 'pending' and pay_issue is not null and pay_issue <> 'short');   -- payments we couldn't find don't hold seats
  if v_load + p_qty > k.capacity then raise exception 'This menu is fully booked for today. Try another one.'; end if;

  if p_join is not null then
    -- Another plate for an order already placed: same code and bag, no extra delivery
    select * into par from orders where id = p_join and parent_id is null for update;
    if not found or par.status not in ('pending', 'paid') then raise exception 'That order can''t take another plate. Start a new order instead.'; end if;
    if not ((auth.uid() is not null and par.user_id = auth.uid()) or par.phone = v_phone) then
      raise exception 'Use the phone or account that placed the order.';
    end if;
    if par.kitchen_id <> k.id then raise exception 'Add a dish from the same vendor.'; end if;
    if par.order_date <> d or (now() at time zone 'utc') >= par.order_date + s.cutoff then
      raise exception 'Orders closed at %. You can''t add to this order now.', to_char(s.cutoff, 'HH24:MI');
    end if;
    if v_special is not null then raise exception 'Special requests can''t be added to an order. Choose from the menu.'; end if;
    select * into pl from pools where id = par.pool_id;
    if pl.status not in ('waiting', 'collecting') then raise exception 'This pool has closed. Start a new order instead.'; end if;
    if pool_meals(pl.id) + p_qty > s.max_meals then raise exception 'This pool is full. Start a new order for more plates.'; end if;
    insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                        addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status,
                        parent_id, fee_per_meal)
    values (d, pl.id, par.site_id, k.id, m.id, par.user_id, m.name, m.price, p_qty, v_add, v_add_total,
            nullif(trim(coalesce(p_note, '')), ''), null, par.customer_name, par.phone, par.code, 0, s.service_fee, 'pending',
            par.id, true)
    returning id, code into v_id, v_code;
  else
    if (select count(*) from orders where phone = v_phone and parent_id is null and status = 'pending' and created_at > now() - interval '1 day') >= 3 then
      raise exception 'You have 3 orders waiting for their payment to be checked. Wait for those before placing another.';
    end if;
    select * into si from sites where id = p_site and active;
    if not found then raise exception 'That drop point is not active.'; end if;
    if k.site_id is not null and k.site_id <> si.id then raise exception 'That vendor only delivers to another drop point.'; end if;
    if v_special is not null and d = (now() at time zone 'utc')::date and (now() at time zone 'utc')::time >= s.special_cutoff then
      raise exception 'Special requests close at %. You can still order from the menu.', to_char(s.special_cutoff, 'HH24:MI');
    end if;
    -- While the vendor hasn't confirmed, everyone at the building joins the same waiting pool
    v_open := kitchen_is_open(k.id, d);
    select p.* into pl from pools p
     where p.order_date = d and p.site_id = si.id and p.kitchen_id = k.id
       and p.status = case when v_open then 'collecting' else 'waiting' end
       and pool_meals(p.id) + p_qty <= s.max_meals
     order by p.seq limit 1;
    if not found then
      insert into pools (order_date, site_id, kitchen_id, seq, status)
      values (d, si.id, k.id, coalesce((select max(seq) from pools where order_date = d and site_id = si.id and kitchen_id = k.id and status <> 'cancelled'), 0) + 1,
              case when v_open then 'collecting' else 'waiting' end)
      returning * into pl;
    end if;
    v_code := new_code(si.id, d, pl.id);
    insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                        addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status, fee_per_meal)
    values (d, pl.id, si.id, k.id, m.id, auth.uid(), m.name, m.price, p_qty, v_add, v_add_total,
            nullif(trim(coalesce(p_note, '')), ''), v_special, trim(p_name), v_phone,
            v_code, ceil(fee_for(0, pool_trip(pl.id)) / p_qty * 2) / 2, s.service_fee, case when v_special is null then 'pending' else 'quote_requested' end, true)
    returning id into v_id;
  end if;

  if v_special is null then
    v_pay := settle_payment(v_id, p_ref, p_use_wallet);
  end if;

  return json_build_object('id', v_id, 'code', v_code, 'order_date', d, 'pool_seq', pl.seq, 'pool_status', pl.status,
    'pool_id', pl.id, 'meals', pool_meals(pl.id), 'status', (select status from orders where id = v_id), 'payment', v_pay,
    'parent_id', p_join);
end $function$;

drop function if exists public.my_orders(uuid[]);
CREATE OR REPLACE FUNCTION public.my_orders(p_ids uuid[])
 RETURNS TABLE(id uuid, order_date date, code text, status text, qty integer, item_name text, site_id uuid, kitchen_id uuid, pool_seq integer, pool_status text, special_request text, quote_price numeric, amount_due numeric, cancel_reason text, unit_price numeric, addons jsonb, addons_total numeric, max_fee numeric, service_fee numeric, wallet_used numeric, saving numeric, has_account boolean, refund_needed boolean, parent_id uuid, fee_per_meal boolean, item_id uuid, pool_id uuid, created_at timestamp with time zone, refund_due numeric, my_rating integer, my_photo text, pay_issue text, amount_received numeric, momo_ref text, wait_until timestamp with time zone, vendor_delivers boolean, received_at timestamp with time zone, problem text, problem_resolved boolean, quote_pay_by timestamp with time zone, carried_amount numeric, collected_at timestamp with time zone, cashback_posted boolean, solo_choice text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select o.id, o.order_date, o.code, o.status, o.qty, o.item_name, o.site_id, o.kitchen_id, p.seq, p.status,
         o.special_request, o.quote_price,
         order_total(o) - o.wallet_used - coalesce(o.carried_amount, 0),
         o.cancel_reason, o.unit_price, o.addons, o.addons_total, o.max_fee, o.service_fee, o.wallet_used,
         case when o.status in ('pending', 'paid', 'collected') and p.status <> 'cancelled' then order_cashback(o.id) else 0 end,
         o.user_id is not null, o.refund_needed, o.parent_id, o.fee_per_meal, o.item_id, o.pool_id, o.created_at, o.refund_due,
         r.rating, r.photo_url, o.pay_issue, o.amount_received, o.momo_ref,
         case when p.status = 'waiting' then wait_deadline(p.created_at, p.order_date) end, pool_free(p.id),
         o.received_at, o.problem, o.problem_resolved_at is not null, o.quote_pay_by, coalesce(o.carried_amount, 0), o.collected_at, o.cashback_posted, o.solo_choice
  from orders o join pools p on p.id = o.pool_id left join reviews r on r.order_id = o.id
  where (o.id = any(p_ids) or o.parent_id = any(p_ids) or (auth.uid() is not null and o.user_id = auth.uid()))
    and o.order_date >= (now() at time zone 'utc')::date - 1
  order by o.created_at desc;
$function$;

CREATE OR REPLACE FUNCTION public.kitchen_quote(p_token text, p_order uuid, p_price numeric)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if p_price is null or p_price <= 0 or p_price > 1000 then raise exception 'Enter a price per meal in cedis.'; end if;
  if exists (select 1 from orders o, settings s where o.id = p_order and s.id = 1
             and (now() at time zone 'utc') >= o.order_date + s.cutoff - make_interval(mins => s.quote_pay_min)) then
    raise exception 'Pricing for today has closed, so the customer would have no time to pay.';
  end if;
  update orders o set quote_price = p_price, status = 'quoted', quoted_at = now(),
         quote_pay_by = least(now() + make_interval(mins => (select quote_pay_min from settings where id = 1)),
                              (o.order_date + (select cutoff from settings where id = 1)) at time zone 'utc')
  from kitchens k
  where k.token = p_token and k.active and o.kitchen_id = k.id and o.id = p_order and o.status in ('quote_requested', 'quoted');
  if not found then raise exception 'That request can no longer be priced.'; end if;
end $function$;

CREATE OR REPLACE FUNCTION public.rider_update(p_token text, p_pool uuid, p_status text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if p_status not in ('picked_up', 'arriving', 'delivered') then raise exception 'Unknown step.'; end if;
  if exists (select 1 from pools where id = p_pool and step_rank(status) >= step_rank(p_status)) then return; end if;   -- steps only move forward
  update pools p set status = p_status,
    picked_up_at = case when p_status = 'picked_up' then now() else p.picked_up_at end,
    arriving_at  = case when p_status = 'arriving'  then now() else p.arriving_at end,
    delivered_at = case when p_status = 'delivered' then now() else p.delivered_at end
  from riders r
  where r.token = p_token and r.active and p.rider_id = r.id and p.id = p_pool;
  if not found then raise exception 'That pool is not assigned to you.'; end if;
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
        'site', si.name, 'drop_point', si.drop_point, 'site_lat', si.lat, 'site_lng', si.lng, 'picked_up_at', p.picked_up_at, 'handoff', si.handoff, 'host_label', si.host_label,
        'orders', (select json_agg(json_build_object('code', o.code, 'name', o.customer_name, 'qty', o.qty,
                                                     'item_name', o.item_name, 'collected', o.status = 'collected')
                                   order by o.customer_name)
                   from orders o where o.pool_id = p.id and o.status <> 'cancelled'))
        order by si.name, p.seq)
      from pools p join sites si on si.id = p.site_id join kitchens k on k.id = p.kitchen_id
      where p.rider_id = r.id and p.order_date = p_date and p.status not in ('cancelled', 'waiting')
    ), '[]'::json));
end $function$;

CREATE OR REPLACE FUNCTION public.request_site(p_name text, p_drop_point text, p_lat double precision, p_lng double precision, p_note text DEFAULT NULL::text, p_endpoint text DEFAULT NULL::text)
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
  -- Already requested? Same name, or a pending building within 80 m: join its waitlist instead
  select * into si from sites
   where status = 'pending' and not archived
     and (lower(regexp_replace(name, '\s+', ' ', 'g')) = lower(regexp_replace(trim(p_name), '\s+', ' ', 'g'))
          or (lat is not null and dist_m(lat, lng, p_lat, p_lng) <= 80))
   order by created_at limit 1;
  if found then
    v_joined := true;
  else
    if (select count(*) from site_waiters w where w.created_at > now() - interval '1 day'
        and ((auth.uid() is not null and w.user_id = auth.uid()) or (p_endpoint is not null and w.endpoint = p_endpoint))) >= 5
     or (select count(*) from sites where status = 'pending' and created_at > now() - interval '1 day') >= 300 then
      raise exception 'Too many building requests today. Please try again tomorrow.';
    end if;
    insert into sites (name, drop_point, lat, lng, status, requested_by, request_note)
    values (trim(p_name), trim(p_drop_point), p_lat, p_lng, 'pending', auth.uid(), nullif(trim(coalesce(p_note, '')), ''))
    returning * into si;
  end if;
  if auth.uid() is not null or p_endpoint is not null then
    insert into site_waiters (site_id, user_id, endpoint) values (si.id, auth.uid(), p_endpoint) on conflict do nothing;
  end if;
  select count(*) into v_n from site_waiters where site_id = si.id;
  return json_build_object('id', si.id, 'name', si.name, 'status', si.status, 'joined', v_joined, 'waiting', greatest(v_n, 1));
end $function$;


CREATE OR REPLACE FUNCTION public.kitchen_update(p_token text, p_pool uuid, p_status text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare p pools; k kitchens;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This seller link is not valid.'; end if;
  select * into p from pools where id = p_pool and kitchen_id = k.id;
  if not found then raise exception 'That pool is not for you.'; end if;
  if step_rank(p.status) >= step_rank(p_status) then return; end if;   -- steps only move forward
  if p_status = 'accepted' then
    if (now() at time zone 'utc') < p.order_date + (select cutoff from settings where id = 1) then
      raise exception 'Orders are still coming in. Confirm the final batch once the pool closes.';
    end if;
  elsif p_status in ('picked_up', 'arriving', 'delivered') then
    if k.delivery_mode <> 'runner' and not pool_free(p.id) then raise exception 'A ChopPool rider delivers this pool.'; end if;
  elsif p_status <> 'ready' then
    raise exception 'Unknown step.';
  end if;
  update pools set status = p_status,
    accepted_at  = case when p_status = 'accepted'  then coalesce(accepted_at, now()) else accepted_at end,
    ready_at     = case when p_status = 'ready'     then now() else ready_at end,
    picked_up_at = case when p_status = 'picked_up' then now() else picked_up_at end,
    arriving_at  = case when p_status = 'arriving'  then now() else arriving_at end,
    delivered_at = case when p_status = 'delivered' then now() else delivered_at end
  where id = p.id and status not in ('waiting', 'cancelled');
end $function$;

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
                                 'delivery_mode', k.delivery_mode, 'added_by_customer', k.added_by_customer,
                                 'open', kitchen_is_open(k.id, p_date), 'listing_status', k.listing_status, 'listing', k.listing,
                                 'auto_days', k.auto_days, 'paused', p_date = any(k.paused_dates),
                                 'confirmed', exists (select 1 from kitchen_days where kitchen_id = k.id and order_date = p_date),
                                 'has_pin', k.lat is not null, 'free_m', k.free_m, 'free_min', k.free_min, 'free_max_m', s.free_max_m,
                                 'fee_ack', k.fee_ack, 'fee_free_ack', k.fee_free_ack, 'fee_rate', s.vendor_fee_rate, 'fee_free', s.vendor_fee_free,
                                 'next_day_confirm_by', s.next_day_confirm_by),
    'menu', coalesce((select json_agg(json_build_object('id', id, 'name', name, 'price', price, 'addons', addons,
                                                        'photo_url', photo_url, 'icon', icon) order by name)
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
    ), '[]'::json));
end $function$;

CREATE OR REPLACE FUNCTION public.admin_weekly_report(p_week_start date)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s settings; w0 date := p_week_start; w1 date := p_week_start + 6; v0 date := p_week_start - 7; v1 date := p_week_start - 1;
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  select * into s from settings where id = 1;
  return (
  with o as (select o.*, p.status as pool_status from orders o join pools p on p.id = o.pool_id where o.order_date between v0 and w1),
  live as (select * from o where status in ('paid', 'collected', 'pending')),
  cur as (select * from live where order_date between w0 and w1),
  prev as (select * from live where order_date between v0 and v1),
  pl as (select p.*, pool_meals(p.id) as meals from pools p where p.order_date between v0 and w1),
  firsts as (select phone, min(order_date) as first_day from orders where status in ('paid', 'collected', 'pending') group by phone),
  head as (
    select wk, sum(qty)::int as meals, count(*) filter (where parent_id is null)::int as orders, count(distinct phone)::int as customers,
           count(distinct phone) filter (where (select first_day from firsts f where f.phone = x.phone) >= x.ws)::int as new_customers
    from (select *, 'cur' as wk, w0 as ws from cur union all select *, 'prev', v0 from prev) x group by wk),
  rep as (
    select wk, round(100.0 * count(*) filter (where n >= 2) / nullif(count(*), 0))::int as repeat_rate
    from (select 'cur' as wk, phone, count(distinct order_date) as n from live where order_date between w0 - 7 and w1 and phone in (select phone from cur) group by phone
          union all select 'prev', phone, count(distinct order_date) from live where order_date between v0 - 7 and v1 and phone in (select phone from prev) group by phone) r group by wk),
  pools_w as (
    select case when order_date >= w0 then 'cur' else 'prev' end as wk, round(avg(meals), 1) as avg_meals,
           count(*) filter (where meals >= s.max_meals)::int as filled, count(*)::int as pools
    from pl where status <> 'cancelled' and meals > 0 group by 1),
  canc as (select case when order_date >= w0 then 'cur' else 'prev' end as wk, count(*)::int as n from o where status = 'cancelled' group by 1)
  select json_build_object(
    'week_start', w0, 'week_end', w1,
    'headline', (select json_object_agg(h.wk, json_build_object('meals', h.meals, 'orders', h.orders, 'customers', h.customers, 'new_customers', h.new_customers,
                    'repeat_rate', (select repeat_rate from rep where rep.wk = h.wk), 'avg_meals', (select avg_meals from pools_w where pools_w.wk = h.wk),
                    'pools', (select pools from pools_w where pools_w.wk = h.wk), 'filled', (select filled from pools_w where pools_w.wk = h.wk),
                    'cancelled', coalesce((select n from canc where canc.wk = h.wk), 0))) from head h),
    'money', case when is_super() then (select json_build_object(
        'food', round(coalesce(sum((coalesce(quote_price, unit_price) + addons_total) * qty), 0), 2),
        'trip_estimate', round(coalesce((select sum(pool_trip(p2.id)) from pools p2 where p2.order_date between w0 and w1 and p2.status = 'delivered'), 0), 2),
        'trip_paid', round(coalesce((select sum(p2.trip_cost) from pools p2 where p2.order_date between w0 and w1 and p2.status = 'delivered'), 0), 2),
        'commission', round(coalesce((select sum(pool_fee(p2.id)) from pools p2 where p2.order_date between w0 and w1 and p2.status <> 'cancelled'), 0), 2),
        'service_fees', round(coalesce(sum(service_fee * case when fee_per_meal then qty else 1 end), 0), 2),
        'cashback', round(coalesce(sum(case when parent_id is null and status in ('paid', 'collected') then order_cashback(id) else 0 end), 0), 2),
        'refunds', round(coalesce((select sum(amount) from wallet_entries where amount > 0 and reason like 'Refund%' and created_at::date between w0 and w1 + 2), 0), 2),
        'momo_refunds', (select count(*) from orders where refund_needed and order_date between w0 and w1),
        'wallets_owed', round(coalesce((select sum(wallet_balance(u)) from (select distinct user_id as u from orders where user_id is not null union select distinct user_id from wallet_entries) us), 0), 2))
      from cur) end,
    'buildings', coalesce((select json_agg(b order by b.meals desc) from (
        select si.name, sum(c.qty)::int as meals, count(distinct c.pool_id)::int as pools,
               round(sum(c.qty)::numeric / nullif(count(distinct c.pool_id), 0), 1) as avg_pool,
               coalesce((select sum(qty) from prev where prev.site_id = si.id), 0)::int as prev_meals
        from cur c join sites si on si.id = c.site_id group by si.id, si.name order by 2 desc limit 15) b), '[]'::json),
    'quiet', coalesce((select json_agg(q) from (
        select si.name, sum(p.qty)::int as prev_meals from prev p join sites si on si.id = p.site_id
        where not exists (select 1 from cur c where c.site_id = p.site_id) group by si.name order by 2 desc) q), '[]'::json),
    'customers', coalesce((select json_agg(c2) from (
        select (array_agg(customer_name order by created_at desc))[1] as name,
               (select si.name from cur c3 join sites si on si.id = c3.site_id where c3.phone = c.phone group by si.name order by count(*) desc limit 1) as building,
               case when is_super() then c.phone end as phone,
               count(*) filter (where parent_id is null)::int as orders, sum(qty)::int as meals
        from cur c group by c.phone order by sum(qty) desc, count(*) desc limit 15) c2), '[]'::json),
    'vendors', coalesce((select json_agg(v order by v.meals desc) from (
        select k.public_name as name, coalesce(sum(c.qty), 0)::int as meals,
               (select count(*) from pl where pl.kitchen_id = k.id and pl.order_date >= w0 and pl.status <> 'cancelled' and pl.meals > 0)::int as pools,
               (select count(*) from pl where pl.kitchen_id = k.id and pl.order_date >= w0 and pl.status = 'cancelled'
                  and exists (select 1 from orders x where x.pool_id = pl.id and x.cancel_reason = 'The seller did not confirm in time'))::int as expired,
               (select round(100.0 * count(*) filter (where pl.delivered_at <= pl.order_date + s.delivery_time + interval '15 minutes') / nullif(count(*) filter (where pl.delivered_at is not null), 0))
                  from pl where pl.kitchen_id = k.id and pl.order_date >= w0)::int as on_time,
               (select count(*) from o where o.kitchen_id = k.id and o.order_date >= w0 and o.cancel_reason like 'The seller can''t%')::int as declined,
               (select count(*) from (select phone from live where live.kitchen_id = k.id and live.order_date between w0 - 28 and w1 group by phone having count(distinct order_date) >= 2) r)::int as repeat_customers,
               cardinality(k.auto_days) > 0 as always_cooking,
               (select round(avg(r.rating), 1) from reviews r where r.kitchen_id = k.id and not r.hidden and r.created_at::date between w0 and w1 + 2) as rating
        from kitchens k left join cur c on c.kitchen_id = k.id where k.active
        group by k.id, k.public_name, k.auto_days having coalesce(sum(c.qty), 0) > 0
           or exists (select 1 from pl where pl.kitchen_id = k.id and pl.order_date >= w0)) v), '[]'::json),
    'riders', coalesce((select json_agg(r) from (
        select rd.name, count(*)::int as deliveries,
               round(100.0 * count(*) filter (where pl.delivered_at <= pl.order_date + s.delivery_time + interval '15 minutes') / nullif(count(*), 0))::int as on_time
        from pl join riders rd on rd.id = pl.rider_id where pl.order_date >= w0 and pl.delivered_at is not null group by rd.name order by 2 desc) r), '[]'::json)
  ));
end $function$;


CREATE OR REPLACE FUNCTION public.housekeeping()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s settings;
begin
  select * into s from settings where id = 1;

  -- Vendors who didn't confirm in time: confirmed payments come back to the wallet (account holders) or by MoMo (guests)
  with expired as (
    update pools set status = 'cancelled'
    where status = 'waiting' and now() >= wait_deadline(created_at, order_date)
    returning id)
  update orders o set status = 'cancelled', cancel_reason = 'The seller did not confirm in time',
                      refund_due = case when o.status in ('paid', 'collected') then greatest(0, order_total(o) - o.wallet_used) else 0 end,
                      refund_needed = (o.momo_ref is not null and not (o.user_id is not null and o.status in ('paid', 'collected')))
  from expired e where o.pool_id = e.id and o.status <> 'cancelled';

  -- Payment never found by the time orders close: cancelled; anything that did arrive (short payment) goes back
  update orders set status = 'cancelled', cancel_reason = 'Payment not received',
                    refund_due = coalesce(amount_received, 0),
                    refund_needed = coalesce(amount_received, 0) > 0 and user_id is null
  where status = 'pending' and pay_issue is not null and (now() at time zone 'utc') >= order_date + s.cutoff;

  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.refund_due, 'Money back: payment was short, code ' || o.code, o.id
  from orders o
  where o.status = 'cancelled' and o.cancel_reason = 'Payment not received' and o.refund_due > 0 and o.user_id is not null and not o.refund_needed
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.reason like 'Money back:%');

  -- Wallet part of any cancelled order goes back to the wallet
  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.wallet_used, 'Refund: ' || coalesce(o.cancel_reason, 'order cancelled'), o.id
  from orders o
  where o.status = 'cancelled' and o.wallet_used > 0 and o.user_id is not null
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.amount > 0 and w.reason like 'Refund:%');

  -- MoMo part of a confirmed payment, for account holders, once (never when ChopPool refunds the MoMo instead)
  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.refund_due, 'Money back: the vendor didn''t confirm, code ' || o.code, o.id
  from orders o
  where o.status = 'cancelled' and o.refund_due > 0 and o.user_id is not null and not o.refund_needed
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.reason like 'Money back:%');

  update orders set status = 'cancelled', cancel_reason = 'Special request not paid before cut-off'
  where status in ('quote_requested', 'quoted')
    and (now() at time zone 'utc') >= order_date + s.cutoff;

  -- Special orders: the seller must price in time, and the customer must pay inside the payment window
  update orders o set status = 'cancelled', cancel_reason = 'The seller didn''t price your request in time'
   where o.status = 'quote_requested' and (now() at time zone 'utc') >= o.order_date + s.cutoff - make_interval(mins => s.quote_pay_min);
  update orders set status = 'cancelled', cancel_reason = 'Special request not paid in time'
   where status = 'quoted' and quote_pay_by is not null and now() > quote_pay_by + interval '30 seconds';

  -- "Got my food" confirms itself a while after handover, unless a problem was reported
  update orders set received_at = now()
   where parent_id is null and status = 'collected' and received_at is null and problem is null
     and collected_at is not null and collected_at + make_interval(mins => s.auto_receive_min) <= now();

  -- Cashback: posted once, as a fixed wallet line, when the order is received (or its pool was delivered a while ago).
  -- Orders from before the ledger started keep the old timing (after cut-off) so no balance changes.
  with e as (
    select o.id, o.user_id, o.code, order_cashback(o.id) as cb
      from orders o join pools p on p.id = o.pool_id
     where o.parent_id is null and o.user_id is not null and not o.cashback_posted
       and o.status in ('paid', 'collected') and p.status <> 'cancelled'
       and (o.problem is null or o.problem_resolved_at is not null)
       and ((s.cashback_ledger_from is not null and o.created_at < s.cashback_ledger_from and (now() at time zone 'utc') >= o.order_date + s.cutoff)
            or o.received_at is not null
            or (p.status = 'delivered' and p.delivered_at is not null and p.delivered_at + make_interval(mins => s.auto_receive_min) <= now()))
     for update of o skip locked),
  ins as (
    insert into wallet_entries (user_id, amount, reason, order_id)
    select e.user_id, e.cb, 'Delivery cashback, code ' || e.code, e.id from e where e.cb > 0
      and not exists (select 1 from wallet_entries w where w.order_id = e.id and w.reason like 'Delivery cashback%')
    returning 1)
  update orders set cashback_posted = true where id in (select id from e);
end $function$;

-- Old 11-column my_orders result shape is replaced above; refresh grants
revoke execute on function wallet_balance(uuid) from public, anon, authenticated;
revoke execute on function fee_for(integer) from public, anon, authenticated;
revoke execute on function fee_for(integer, numeric) from public, anon, authenticated;
revoke execute on function pool_trip(uuid) from public, anon, authenticated;

-- Keep alert subscriptions small: forget order IDs older than two days
create or replace function prune_push_subs() returns void language sql security definer set search_path = public as $$
  update push_subs ps set order_ids = coalesce((select array_agg(x) from unnest(ps.order_ids) x join orders o on o.id = x
                                                 where o.order_date >= (now() at time zone 'utc')::date - 2), '{}')
   where cardinality(ps.order_ids) > 0;
$$;
revoke execute on function prune_push_subs() from public, anon, authenticated;

-- Owner-only settings now also include the team screen timeout
create or replace function settings_owner_guard() returns trigger language plpgsql as $$
begin
  if current_user in ('authenticated', 'anon') and not is_super()
     and (new.vendor_fee_rate is distinct from old.vendor_fee_rate or new.vendor_fee_free is distinct from old.vendor_fee_free
          or new.admin_idle_min is distinct from old.admin_idle_min) then
    raise exception 'Only the owner can change this setting.';
  end if;
  return new;
end $$;

-- Handover of an unpaid order needs a choice (Collect cash / Hold the meal)
drop function if exists collect_code(text, text, date, uuid);
CREATE OR REPLACE FUNCTION public.collect_code(p_token text, p_code text, p_date date, p_pool uuid DEFAULT NULL::uuid, p_unpaid text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v text := norm_code(p_code); n int; v_done int; who text; v_ids uuid[]; v_name text; v_items text; v_qty int; v_paid boolean;
begin
  select count(*), count(*) filter (where o2.status = 'collected'),
         array_agg(o2.id order by o2.created_at) filter (where o2.status <> 'collected'),
         (array_agg(o2.customer_name order by o2.created_at))[1],
         string_agg(o2.qty || ' × ' || o2.item_name, ' + ' order by o2.created_at) filter (where o2.status <> 'collected'),
         sum(o2.qty) filter (where o2.status <> 'collected'),
         bool_and(o2.status in ('paid', 'collected'))
    into n, v_done, v_ids, v_name, v_items, v_qty, v_paid
    from orders o2
    join pools p on p.id = o2.pool_id
    left join riders r on r.id = p.rider_id
    join sites si on si.id = o2.site_id
    join kitchens k on k.id = o2.kitchen_id
   where o2.order_date = p_date and o2.code = v and o2.status in ('pending', 'paid', 'collected')
     and (p_pool is null or o2.pool_id = p_pool)
     and (r.token = p_token or si.host_token = p_token or (k.token = p_token and (k.delivery_mode = 'runner' or pool_free(p.id))));
  if n = 0 then raise exception 'No order with code % for you today.', coalesce(nullif(v, ''), p_code); end if;
  if v_done = n then raise exception 'Code % was already collected.', v; end if;
  -- Not paid yet: the person handing over chooses "Collect cash" or "Hold the meal" first
  if not v_paid and coalesce(p_unpaid, '') <> 'cash' then
    raise exception 'UNPAID:%:%', v_name, coalesce((select sum(order_total(o3) - o3.wallet_used - coalesce(o3.carried_amount, 0)) from orders o3 where o3.id = any(v_ids) and o3.status = 'pending'), 0);
  end if;
  who := case when exists (select 1 from riders where token = p_token) then 'rider'
              when exists (select 1 from kitchens where token = p_token) then 'runner' else 'host' end;
  update orders set status = 'collected', collected_at = now(), collected_by = who || case when p_unpaid = 'cash' and not v_paid then ' (cash)' else '' end where id = any(v_ids);
  return json_build_object('name', v_name, 'items', v_items, 'item_name', v_items, 'qty', v_qty, 'was_paid', v_paid, 'code', v);
end $function$;

-- ============================================================
-- ChopPool update 21 (Release C: name privacy, dish photo approval). Safe to run more than once.
-- ============================================================

-- Name in pools: a customer can hide their first name from other customers (riders and hosts still see it)
alter table orders add column if not exists hide_name boolean not null default false;
create or replace function set_name_privacy(p_ids uuid[], p_hide boolean) returns void language sql security definer set search_path = public as $$
  update orders set hide_name = coalesce(p_hide, false)
   where (id = any(p_ids) and (user_id is null or user_id = auth.uid())) or (auth.uid() is not null and user_id = auth.uid());
$$;
create or replace view public_reviews as
select r.id, r.kitchen_id, r.rating, r.comment, r.photo_url, r.created_at,
       case when o.hide_name then null else split_part(trim(o.customer_name), ' ', 1) end as name, o.item_name
  from reviews r join orders o on o.id = r.order_id
 where not r.hidden;
revoke insert, update, delete, truncate, references, trigger on public_reviews from anon, authenticated, public;
grant select on public_reviews to anon, authenticated;

-- Dish photos: shown to customers only once the team approves them
alter table menu_items add column if not exists photo_status text not null default 'approved';   -- existing photos stay as they are
create or replace function photo_pending_guard() returns trigger language plpgsql set search_path = public as $$
begin
  -- A new or changed photo from a seller link waits for approval; the team's own uploads are approved straight away
  if new.photo_url is distinct from old.photo_url and new.photo_url is not null then
    new.photo_status := case when current_setting('role', true) = 'authenticated' and is_admin() then 'approved' else 'pending' end;
  end if;
  return new;
end $$;
drop trigger if exists photo_pending_guard on menu_items;
create trigger photo_pending_guard before update on menu_items for each row execute function photo_pending_guard();

-- Weekly report: cashback already in wallets vs still waiting for the customer to get their lunch
CREATE OR REPLACE FUNCTION public.admin_weekly_report(p_week_start date)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s settings; w0 date := p_week_start; w1 date := p_week_start + 6; v0 date := p_week_start - 7; v1 date := p_week_start - 1;
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  select * into s from settings where id = 1;
  return (
  with o as (select o.*, p.status as pool_status from orders o join pools p on p.id = o.pool_id where o.order_date between v0 and w1),
  live as (select * from o where status in ('paid', 'collected', 'pending')),
  cur as (select * from live where order_date between w0 and w1),
  prev as (select * from live where order_date between v0 and v1),
  pl as (select p.*, pool_meals(p.id) as meals from pools p where p.order_date between v0 and w1),
  firsts as (select phone, min(order_date) as first_day from orders where status in ('paid', 'collected', 'pending') group by phone),
  head as (
    select wk, sum(qty)::int as meals, count(*) filter (where parent_id is null)::int as orders, count(distinct phone)::int as customers,
           count(distinct phone) filter (where (select first_day from firsts f where f.phone = x.phone) >= x.ws)::int as new_customers
    from (select *, 'cur' as wk, w0 as ws from cur union all select *, 'prev', v0 from prev) x group by wk),
  rep as (
    select wk, round(100.0 * count(*) filter (where n >= 2) / nullif(count(*), 0))::int as repeat_rate
    from (select 'cur' as wk, phone, count(distinct order_date) as n from live where order_date between w0 - 7 and w1 and phone in (select phone from cur) group by phone
          union all select 'prev', phone, count(distinct order_date) from live where order_date between v0 - 7 and v1 and phone in (select phone from prev) group by phone) r group by wk),
  pools_w as (
    select case when order_date >= w0 then 'cur' else 'prev' end as wk, round(avg(meals), 1) as avg_meals,
           count(*) filter (where meals >= s.max_meals)::int as filled, count(*)::int as pools
    from pl where status <> 'cancelled' and meals > 0 group by 1),
  canc as (select case when order_date >= w0 then 'cur' else 'prev' end as wk, count(*)::int as n from o where status = 'cancelled' group by 1)
  select json_build_object(
    'week_start', w0, 'week_end', w1,
    'headline', (select json_object_agg(h.wk, json_build_object('meals', h.meals, 'orders', h.orders, 'customers', h.customers, 'new_customers', h.new_customers,
                    'repeat_rate', (select repeat_rate from rep where rep.wk = h.wk), 'avg_meals', (select avg_meals from pools_w where pools_w.wk = h.wk),
                    'pools', (select pools from pools_w where pools_w.wk = h.wk), 'filled', (select filled from pools_w where pools_w.wk = h.wk),
                    'cancelled', coalesce((select n from canc where canc.wk = h.wk), 0))) from head h),
    'money', case when is_super() then (select json_build_object(
        'food', round(coalesce(sum((coalesce(quote_price, unit_price) + addons_total) * qty), 0), 2),
        'trip_estimate', round(coalesce((select sum(pool_trip(p2.id)) from pools p2 where p2.order_date between w0 and w1 and p2.status = 'delivered'), 0), 2),
        'trip_paid', round(coalesce((select sum(p2.trip_cost) from pools p2 where p2.order_date between w0 and w1 and p2.status = 'delivered'), 0), 2),
        'commission', round(coalesce((select sum(pool_fee(p2.id)) from pools p2 where p2.order_date between w0 and w1 and p2.status <> 'cancelled'), 0), 2),
        'service_fees', round(coalesce(sum(service_fee * case when fee_per_meal then qty else 1 end), 0), 2),
        'cashback', round(coalesce(sum(case when parent_id is null and status in ('paid', 'collected') and not (parent_id is null and status in ('paid', 'collected') and not cashback_posted and created_at >= coalesce(s.cashback_ledger_from, '-infinity'::timestamptz)) then order_cashback(id) else 0 end), 0), 2),
        'cashback_pending', round(coalesce(sum(case when parent_id is null and status in ('paid', 'collected') and not cashback_posted and created_at >= coalesce(s.cashback_ledger_from, '-infinity'::timestamptz) then order_cashback(id) else 0 end), 0), 2),
        'refunds', round(coalesce((select sum(amount) from wallet_entries where amount > 0 and reason like 'Refund%' and created_at::date between w0 and w1 + 2), 0), 2),
        'momo_refunds', (select count(*) from orders where refund_needed and order_date between w0 and w1),
        'wallets_owed', round(coalesce((select sum(wallet_balance(u)) from (select distinct user_id as u from orders where user_id is not null union select distinct user_id from wallet_entries) us), 0), 2))
      from cur) end,
    'buildings', coalesce((select json_agg(b order by b.meals desc) from (
        select si.name, sum(c.qty)::int as meals, count(distinct c.pool_id)::int as pools,
               round(sum(c.qty)::numeric / nullif(count(distinct c.pool_id), 0), 1) as avg_pool,
               coalesce((select sum(qty) from prev where prev.site_id = si.id), 0)::int as prev_meals
        from cur c join sites si on si.id = c.site_id group by si.id, si.name order by 2 desc limit 15) b), '[]'::json),
    'quiet', coalesce((select json_agg(q) from (
        select si.name, sum(p.qty)::int as prev_meals from prev p join sites si on si.id = p.site_id
        where not exists (select 1 from cur c where c.site_id = p.site_id) group by si.name order by 2 desc) q), '[]'::json),
    'customers', coalesce((select json_agg(c2) from (
        select (array_agg(customer_name order by created_at desc))[1] as name,
               (select si.name from cur c3 join sites si on si.id = c3.site_id where c3.phone = c.phone group by si.name order by count(*) desc limit 1) as building,
               case when is_super() then c.phone end as phone,
               count(*) filter (where parent_id is null)::int as orders, sum(qty)::int as meals
        from cur c group by c.phone order by sum(qty) desc, count(*) desc limit 15) c2), '[]'::json),
    'vendors', coalesce((select json_agg(v order by v.meals desc) from (
        select k.public_name as name, coalesce(sum(c.qty), 0)::int as meals,
               (select count(*) from pl where pl.kitchen_id = k.id and pl.order_date >= w0 and pl.status <> 'cancelled' and pl.meals > 0)::int as pools,
               (select count(*) from pl where pl.kitchen_id = k.id and pl.order_date >= w0 and pl.status = 'cancelled'
                  and exists (select 1 from orders x where x.pool_id = pl.id and x.cancel_reason = 'The seller did not confirm in time'))::int as expired,
               (select round(100.0 * count(*) filter (where pl.delivered_at <= pl.order_date + s.delivery_time + interval '15 minutes') / nullif(count(*) filter (where pl.delivered_at is not null), 0))
                  from pl where pl.kitchen_id = k.id and pl.order_date >= w0)::int as on_time,
               (select count(*) from o where o.kitchen_id = k.id and o.order_date >= w0 and o.cancel_reason like 'The seller can''t%')::int as declined,
               (select count(*) from (select phone from live where live.kitchen_id = k.id and live.order_date between w0 - 28 and w1 group by phone having count(distinct order_date) >= 2) r)::int as repeat_customers,
               cardinality(k.auto_days) > 0 as always_cooking,
               (select round(avg(r.rating), 1) from reviews r where r.kitchen_id = k.id and not r.hidden and r.created_at::date between w0 and w1 + 2) as rating
        from kitchens k left join cur c on c.kitchen_id = k.id where k.active
        group by k.id, k.public_name, k.auto_days having coalesce(sum(c.qty), 0) > 0
           or exists (select 1 from pl where pl.kitchen_id = k.id and pl.order_date >= w0)) v), '[]'::json),
    'riders', coalesce((select json_agg(r) from (
        select rd.name, count(*)::int as deliveries,
               round(100.0 * count(*) filter (where pl.delivered_at <= pl.order_date + s.delivery_time + interval '15 minutes') / nullif(count(*), 0))::int as on_time
        from pl join riders rd on rd.id = pl.rider_id where pl.order_date >= w0 and pl.delivered_at is not null group by rd.name order by 2 desc) r), '[]'::json)
  ));
end $function$;

-- Security Advisor: pin the search path on helper and guard functions
alter function public.dist_m(lat1 double precision, lng1 double precision, lat2 double precision, lng2 double precision) set search_path = public;
alter function public.order_total(o orders) set search_path = public;
alter function public.norm_code(p text) set search_path = public;
alter function public.orders_coordinator_guard() set search_path = public;
alter function public.quote_window_guard() set search_path = public;
alter function public.settings_owner_guard() set search_path = public;
alter function public.step_rank(p text) set search_path = public;

-- ============================================================
-- ChopPool update 22 (rider taps Delivered; customer confirms Got my food; auto after 2 hours). Safe to run more than once.
-- ============================================================

-- "Got my food" works as soon as the rider has marked the pool Delivered, whether or not the code was checked.
-- It also counts as the handover, so the pool can finish.
create or replace function confirm_received(p_order uuid) returns void language plpgsql security definer set search_path = public as $$
declare o orders;
begin
  select * into o from orders where id = p_order and parent_id is null and (user_id is null or user_id = auth.uid());
  if not found then raise exception 'Order not found.'; end if;
  if o.status not in ('paid', 'collected') then raise exception 'This order can''t be confirmed.'; end if;
  if o.status = 'paid' and not exists (select 1 from pools p where p.id = o.pool_id and p.status = 'delivered') then
    raise exception 'Your lunch hasn''t been delivered yet.';
  end if;
  update orders set received_at = coalesce(received_at, now()), status = 'collected',
         collected_at = coalesce(collected_at, now()), collected_by = coalesce(collected_by, 'customer')
   where id = o.id;
  update orders set status = 'collected', collected_at = coalesce(collected_at, now()), collected_by = coalesce(collected_by, 'with main order')
   where parent_id = o.id and status = 'paid';
  perform housekeeping();
end $$;

CREATE OR REPLACE FUNCTION public.housekeeping()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s settings;
begin
  select * into s from settings where id = 1;

  -- Vendors who didn't confirm in time: confirmed payments come back to the wallet (account holders) or by MoMo (guests)
  with expired as (
    update pools set status = 'cancelled'
    where status = 'waiting' and now() >= wait_deadline(created_at, order_date)
    returning id)
  update orders o set status = 'cancelled', cancel_reason = 'The seller did not confirm in time',
                      refund_due = case when o.status in ('paid', 'collected') then greatest(0, order_total(o) - o.wallet_used) else 0 end,
                      refund_needed = (o.momo_ref is not null and not (o.user_id is not null and o.status in ('paid', 'collected')))
  from expired e where o.pool_id = e.id and o.status <> 'cancelled';

  -- Payment never found by the time orders close: cancelled; anything that did arrive (short payment) goes back
  update orders set status = 'cancelled', cancel_reason = 'Payment not received',
                    refund_due = coalesce(amount_received, 0),
                    refund_needed = coalesce(amount_received, 0) > 0 and user_id is null
  where status = 'pending' and pay_issue is not null and (now() at time zone 'utc') >= order_date + s.cutoff;

  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.refund_due, 'Money back: payment was short, code ' || o.code, o.id
  from orders o
  where o.status = 'cancelled' and o.cancel_reason = 'Payment not received' and o.refund_due > 0 and o.user_id is not null and not o.refund_needed
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.reason like 'Money back:%');

  -- Wallet part of any cancelled order goes back to the wallet
  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.wallet_used, 'Refund: ' || coalesce(o.cancel_reason, 'order cancelled'), o.id
  from orders o
  where o.status = 'cancelled' and o.wallet_used > 0 and o.user_id is not null
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.amount > 0 and w.reason like 'Refund:%');

  -- MoMo part of a confirmed payment, for account holders, once (never when ChopPool refunds the MoMo instead)
  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.refund_due, 'Money back: the vendor didn''t confirm, code ' || o.code, o.id
  from orders o
  where o.status = 'cancelled' and o.refund_due > 0 and o.user_id is not null and not o.refund_needed
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.reason like 'Money back:%');

  update orders set status = 'cancelled', cancel_reason = 'Special request not paid before cut-off'
  where status in ('quote_requested', 'quoted')
    and (now() at time zone 'utc') >= order_date + s.cutoff;

  -- Special orders: the seller must price in time, and the customer must pay inside the payment window
  update orders o set status = 'cancelled', cancel_reason = 'The seller didn''t price your request in time'
   where o.status = 'quote_requested' and (now() at time zone 'utc') >= o.order_date + s.cutoff - make_interval(mins => s.quote_pay_min);
  update orders set status = 'cancelled', cancel_reason = 'Special request not paid in time'
   where status = 'quoted' and quote_pay_by is not null and now() > quote_pay_by + interval '30 seconds';

  -- "Got my food" confirms itself a while after handover, unless a problem was reported
  -- Counted from when the rider marks the pool Delivered (or from the code check, whichever came first)
  update orders o set received_at = now(), status = 'collected', collected_at = coalesce(o.collected_at, now()), collected_by = coalesce(o.collected_by, 'auto')
    from pools p
   where p.id = o.pool_id and o.parent_id is null and o.status in ('paid', 'collected') and o.received_at is null and o.problem is null
     and ((p.status = 'delivered' and p.delivered_at is not null and p.delivered_at + make_interval(mins => s.auto_receive_min) <= now())
          or (o.collected_at is not null and o.collected_at + make_interval(mins => s.auto_receive_min) <= now()));
  -- Extra plates in the same bag follow their main order
  update orders c set status = 'collected', collected_at = coalesce(c.collected_at, now()), collected_by = coalesce(c.collected_by, 'with main order')
    from orders m
   where c.parent_id = m.id and c.status = 'paid' and m.received_at is not null;

  -- Cashback: posted once, as a fixed wallet line, when the order is received (or its pool was delivered a while ago).
  -- Orders from before the ledger started keep the old timing (after cut-off) so no balance changes.
  with e as (
    select o.id, o.user_id, o.code, order_cashback(o.id) as cb
      from orders o join pools p on p.id = o.pool_id
     where o.parent_id is null and o.user_id is not null and not o.cashback_posted
       and o.status in ('paid', 'collected') and p.status <> 'cancelled'
       and (o.problem is null or o.problem_resolved_at is not null)
       and ((s.cashback_ledger_from is not null and o.created_at < s.cashback_ledger_from and (now() at time zone 'utc') >= o.order_date + s.cutoff)
            or o.received_at is not null
            or (p.status = 'delivered' and p.delivered_at is not null and p.delivered_at + make_interval(mins => s.auto_receive_min) <= now()))
     for update of o skip locked),
  ins as (
    insert into wallet_entries (user_id, amount, reason, order_id)
    select e.user_id, e.cb, 'Delivery cashback, code ' || e.code, e.id from e where e.cb > 0
      and not exists (select 1 from wallet_entries w where w.order_id = e.id and w.reason like 'Delivery cashback%')
    returning 1)
  update orders set cashback_posted = true where id in (select id from e);
end $function$;

-- ============================================================
-- ChopPool update 23 (tray checkout, vendor confirm window, payer number). Safe to run more than once.
-- ============================================================

-- Vendor confirm window. Orders for a later day: until the confirm-by time that morning (8:30).
-- Same-day orders placed before 8:30: also until 8:30. After that: the usual minutes, never past the order cut-off.
create or replace function wait_deadline(p_created timestamptz, p_date date) returns timestamptz
language sql stable security definer set search_path = public as $$
  select case when p_date > (p_created at time zone 'utc')::date
              then (p_date + least(s.next_day_confirm_by, s.cutoff)) at time zone 'utc'
              else least((p_date + s.cutoff) at time zone 'utc',
                         greatest(p_created + make_interval(mins => s.accept_timeout_min),
                                  (p_date + least(s.next_day_confirm_by, s.cutoff)) at time zone 'utc')) end
  from settings s where s.id = 1;
$$;
revoke execute on function wait_deadline(timestamptz, date) from public, anon, authenticated;

-- Tray orders: extra dishes paid together with the first one (one payment, one code)
alter table orders add column if not exists basket boolean not null default false;
-- The mobile money number the customer paid from (refunds go back there)
alter table orders add column if not exists payer_phone text;
alter table orders add column if not exists payer_network text;
-- Saved payment methods (up to 3 mobile money numbers, one default), so they follow the account to any phone
alter table profiles add column if not exists pay_methods jsonb not null default '[]'::jsonb;

-- Several dishes from one vendor, one payment. Lines: [{item, qty, addons[], note}]
create or replace function place_basket(p_site uuid, p_lines jsonb, p_name text, p_phone text, p_ref text,
                                        p_use_wallet boolean default false, p_payer_phone text default null, p_payer_network text default null)
returns json language plpgsql security definer set search_path = public as $$
declare
  ln jsonb; n int := 0; r json; v_main uuid; v_code text; v_ids uuid[] := '{}'; v_total numeric := 0; v_use numeric := 0; v_left numeric;
  v_uid uuid := auth.uid(); o record; v_part numeric; v_meals int := 0; v_kitchen uuid; v_pp text := regexp_replace(coalesce(p_payer_phone, ''), '\D', '', 'g');
  s settings;
begin
  select * into s from settings where id = 1;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then raise exception 'Your tray is empty.'; end if;
  if jsonb_array_length(p_lines) > 8 then raise exception 'Up to 8 different dishes in one order.'; end if;
  select coalesce(sum(greatest(1, coalesce((x ->> 'qty')::int, 1))), 0) into v_meals from jsonb_array_elements(p_lines) x;
  if v_meals > least(10, s.max_meals) then raise exception 'Up to % meals in one order.', least(10, s.max_meals); end if;
  if (select count(distinct m.kitchen_id) from jsonb_array_elements(p_lines) x join menu_items m on m.id = (x ->> 'item')::uuid) > 1 then
    raise exception 'Order from one vendor at a time.';
  end if;
  if v_pp <> '' and v_pp !~ '^0\d{9}$' then raise exception 'Enter the 10-digit mobile money number you paid from.'; end if;

  for ln in select * from jsonb_array_elements(p_lines) loop
    n := n + 1;
    r := place_order(p_site, (ln ->> 'item')::uuid, greatest(1, coalesce((ln ->> 'qty')::int, 1)), p_name, p_phone, 'BASKET',
                     coalesce((select array_agg(a) from jsonb_array_elements_text(coalesce(ln -> 'addons', '[]'::jsonb)) a), '{}'),
                     ln ->> 'note', null, false, v_main);
    if n = 1 then v_main := (r ->> 'id')::uuid; v_code := r ->> 'code'; end if;
    v_ids := v_ids || (r ->> 'id')::uuid;
  end loop;

  -- One payment for everything under this code: wallet first, the rest by mobile money
  update orders set momo_ref = null, status = 'pending', basket = (id <> v_main),
         payer_phone = nullif(v_pp, ''), payer_network = nullif(trim(coalesce(p_payer_network, '')), '')
   where id = any(v_ids);
  select coalesce(sum(order_total(x)), 0) into v_total from orders x where x.id = any(v_ids);
  if p_use_wallet and v_uid is not null and exists (select 1 from orders where id = v_main and user_id = v_uid) then
    v_use := greatest(0, least(wallet_balance(v_uid), v_total));
    if v_use > 0 then
      insert into wallet_entries (user_id, amount, reason, order_id) values (v_uid, -v_use, 'Paid for order ' || v_code, v_main);
    end if;
  end if;
  if v_use < v_total and (p_ref is null or char_length(trim(p_ref)) < 4) then
    raise exception 'Enter the mobile money transaction ID for the remaining %.', to_char(v_total - v_use, 'FM999990.00');
  end if;
  -- Spread the wallet part across the dishes (first dish first) so refunds stay exact
  v_left := v_use;
  for o in select x.id, order_total(x) as t from orders x where x.id = any(v_ids) order by (x.id <> v_main), x.created_at loop
    v_part := least(v_left, o.t); v_left := v_left - v_part;
    update orders set wallet_used = v_part,
           status = case when v_part >= o.t then 'paid' else 'pending' end,
           momo_ref = case when o.id = v_main and v_use < v_total then trim(p_ref) else null end
     where id = o.id;
  end loop;
  return json_build_object('id', v_main, 'code', v_code, 'ids', v_ids, 'total', v_total, 'wallet_used', v_use, 'momo_due', v_total - v_use,
                           'status', (select status from orders where id = v_main), 'order_date', (select order_date from orders where id = v_main));
end $$;
grant execute on function place_basket(uuid, jsonb, text, text, text, boolean, text, text) to anon, authenticated;

-- Tray dishes follow the first dish: paid together, cancelled together if the payment never arrives
create or replace function basket_follow() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.parent_id is null and new.status is distinct from old.status then
    if new.status = 'paid' and old.status = 'pending' then
      update orders set status = 'paid' where parent_id = new.id and basket and status = 'pending';
    elsif new.status = 'cancelled' and new.cancel_reason = 'Payment not received' then
      update orders set status = 'cancelled', cancel_reason = 'Payment not received', refund_due = 0, refund_needed = false
       where parent_id = new.id and basket and status = 'pending';
    end if;
  end if;
  return null;
end $$;
drop trigger if exists basket_follow on orders;
create trigger basket_follow after update of status on orders for each row execute function basket_follow();

-- Cancel reasons: room for the customer's own words ("Other: ...")
create or replace function cancel_order(p_order uuid, p_reason text, p_refund text default 'wallet')
returns json language plpgsql security definer set search_path = public as $$
declare o orders; s settings; v_total numeric; v_momo numeric; v_credit numeric := 0; v_to text; c record; r json;
        v_wallet numeric := 0; v_momo_all numeric := 0;
begin
  select * into s from settings where id = 1;
  select * into o from orders where id = p_order for update;
  if not found then raise exception 'Order not found.'; end if;
  if o.user_id is not null and o.user_id is distinct from auth.uid() then raise exception 'Sign in with the account that placed this order.'; end if;
  if o.status not in ('pending', 'paid', 'quote_requested', 'quoted') then raise exception 'This order can no longer be cancelled.'; end if;
  if (now() at time zone 'utc') >= o.order_date + s.cutoff then
    raise exception 'Orders close at %. The kitchen is already cooking, so it can''t be cancelled now.', to_char(s.cutoff, 'HH24:MI');
  end if;

  v_total := order_total(o);
  v_momo := greatest(0, v_total - o.wallet_used);

  if o.status in ('quote_requested', 'quoted') then
    v_to := 'nothing';
  elsif o.status = 'paid' and v_momo > 0 and o.user_id is not null and coalesce(p_refund, 'wallet') = 'wallet' then
    v_credit := v_momo; v_to := 'wallet';
  elsif v_momo > 0 then
    v_to := 'momo';
  else
    v_to := 'wallet';
  end if;
  v_credit := v_credit + o.wallet_used;

  update orders set status = 'cancelled',
         cancel_reason = 'You cancelled' || coalesce(' (' || nullif(left(trim(p_reason), 200), '') || ')', ''),
         refund_needed = (v_to = 'momo')
  where id = o.id;

  if v_credit > 0 and o.user_id is not null then
    insert into wallet_entries (user_id, amount, reason, order_id)
    values (o.user_id, v_credit, 'Refund: cancelled order ' || o.code, o.id);
  end if;
  v_wallet := case when o.user_id is not null then v_credit else 0 end;
  v_momo_all := case when v_to = 'momo' then v_momo else 0 end;

  -- Cancelling the main order cancels the plates added under its code
  for c in select id from orders where parent_id = o.id and status in ('pending', 'paid') loop
    r := cancel_order(c.id, p_reason, p_refund);
    v_wallet := v_wallet + coalesce((r ->> 'wallet_credit')::numeric, 0);
    v_momo_all := v_momo_all + coalesce((r ->> 'momo')::numeric, 0);
    if (r ->> 'refund') = 'momo' then v_to := 'momo'; end if;
  end loop;

  update pools set status = 'cancelled' where id = o.pool_id and status = 'waiting' and pool_meals(id) = 0;

  return json_build_object('refund', v_to, 'wallet_credit', v_wallet, 'momo', v_momo_all);
end $$;


-- Say mobile money, not MoMo (MTN's brand), in messages customers see
create or replace function settle_payment(p_order uuid, p_ref text, p_use_wallet boolean)
returns json language plpgsql security definer set search_path = public as $$
declare o orders; v_total numeric; v_bal numeric; v_use numeric := 0; v_uid uuid := auth.uid();
begin
  select * into o from orders where id = p_order;
  v_total := order_total(o);
  if p_use_wallet and v_uid is not null and o.user_id = v_uid then
    v_bal := wallet_balance(v_uid);
    v_use := greatest(0, least(v_bal, v_total));
    if v_use > 0 then
      insert into wallet_entries (user_id, amount, reason, order_id) values (v_uid, -v_use, 'Paid for order ' || o.code, o.id);
    end if;
  end if;
  if v_use < v_total and (p_ref is null or char_length(trim(p_ref)) < 4) then
    raise exception 'Enter the mobile money transaction ID for the remaining %.', to_char(v_total - v_use, 'FM999990.00');
  end if;
  update orders set wallet_used = wallet_used + v_use,
    momo_ref = case when v_use < v_total then trim(p_ref) else momo_ref end,
    status = case when v_use >= v_total then 'paid' else 'pending' end
  where id = o.id;
  return json_build_object('total', v_total, 'wallet_used', v_use, 'momo_due', v_total - v_use);
end $$;

create or replace function fix_payment(p_order uuid, p_phone text, p_ref text)
returns json language plpgsql security definer set search_path = public as $$
declare o orders; s settings; v_ref text := upper(regexp_replace(coalesce(p_ref, ''), '\s', '', 'g'));
begin
  select * into o from orders where id = p_order;
  if not found then raise exception 'Order not found.'; end if;
  if not ((auth.uid() is not null and o.user_id = auth.uid())
          or regexp_replace(coalesce(p_phone, ''), '\D', '', 'g') = regexp_replace(coalesce(o.phone, ''), '\D', '', 'g')) then
    raise exception 'This order isn''t yours.';
  end if;
  if o.status <> 'pending' or o.pay_issue is null then raise exception 'This payment doesn''t need fixing.'; end if;
  select * into s from settings where id = 1;
  if (now() at time zone 'utc') >= o.order_date + s.cutoff then raise exception 'Orders have closed for this day.'; end if;
  if v_ref !~ '^[A-Z0-9.]{6,30}$' then raise exception 'Enter the mobile money transaction ID from your payment message.'; end if;
  update orders set momo_ref = case when o.pay_issue = 'short' and o.momo_ref is not null then left(o.momo_ref || ' + ' || v_ref, 120) else v_ref end,
                    pay_issue = null
  where id = o.id;
  return json_build_object('ok', true);
end $$;

-- Admin: which of these orders can get a phone alert (the customer turned alerts on for them)
create or replace function admin_alert_reach(p_ids uuid[]) returns uuid[]
language sql stable security definer set search_path = public as $$
  select case when not is_admin() then '{}'::uuid[] else coalesce(array_agg(o.id), '{}') end
  from orders o
  where o.id = any(p_ids)
    and exists (select 1 from push_subs ps where o.id = any(ps.order_ids) or (o.user_id is not null and ps.user_id = o.user_id));
$$;
grant execute on function admin_alert_reach(uuid[]) to authenticated;

-- ============================================================
-- ChopPool update 24
-- Tray checkout: when the wallet covers only part of the total, every dish stays waiting for the
-- mobile money check (before, the first dish could show as paid on its own).
-- Handing over a code moves the pool to Delivered if nobody tapped it.
-- Vendors can say "not cooking today" while customers wait (kitchen_skip_day); a paused day takes no orders.
create or replace function place_basket(p_site uuid, p_lines jsonb, p_name text, p_phone text, p_ref text,
                                        p_use_wallet boolean default false, p_payer_phone text default null, p_payer_network text default null)
returns json language plpgsql security definer set search_path = public as $$
declare
  ln jsonb; n int := 0; r json; v_main uuid; v_code text; v_ids uuid[] := '{}'; v_total numeric := 0; v_use numeric := 0; v_left numeric;
  v_uid uuid := auth.uid(); o record; v_part numeric; v_meals int := 0; v_kitchen uuid; v_pp text := regexp_replace(coalesce(p_payer_phone, ''), '\D', '', 'g');
  s settings;
begin
  select * into s from settings where id = 1;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then raise exception 'Your tray is empty.'; end if;
  if jsonb_array_length(p_lines) > 8 then raise exception 'Up to 8 different dishes in one order.'; end if;
  select coalesce(sum(greatest(1, coalesce((x ->> 'qty')::int, 1))), 0) into v_meals from jsonb_array_elements(p_lines) x;
  if v_meals > least(10, s.max_meals) then raise exception 'Up to % meals in one order.', least(10, s.max_meals); end if;
  if (select count(distinct m.kitchen_id) from jsonb_array_elements(p_lines) x join menu_items m on m.id = (x ->> 'item')::uuid) > 1 then
    raise exception 'Order from one vendor at a time.';
  end if;
  if v_pp <> '' and v_pp !~ '^0\d{9}$' then raise exception 'Enter the 10-digit mobile money number you paid from.'; end if;

  for ln in select * from jsonb_array_elements(p_lines) loop
    n := n + 1;
    r := place_order(p_site, (ln ->> 'item')::uuid, greatest(1, coalesce((ln ->> 'qty')::int, 1)), p_name, p_phone, 'BASKET',
                     coalesce((select array_agg(a) from jsonb_array_elements_text(coalesce(ln -> 'addons', '[]'::jsonb)) a), '{}'),
                     ln ->> 'note', null, false, v_main);
    if n = 1 then v_main := (r ->> 'id')::uuid; v_code := r ->> 'code'; end if;
    v_ids := v_ids || (r ->> 'id')::uuid;
  end loop;

  -- One payment for everything under this code: wallet first, the rest by mobile money
  update orders set momo_ref = null, status = 'pending', basket = (id <> v_main),
         payer_phone = nullif(v_pp, ''), payer_network = nullif(trim(coalesce(p_payer_network, '')), '')
   where id = any(v_ids);
  select coalesce(sum(order_total(x)), 0) into v_total from orders x where x.id = any(v_ids);
  if p_use_wallet and v_uid is not null and exists (select 1 from orders where id = v_main and user_id = v_uid) then
    v_use := greatest(0, least(wallet_balance(v_uid), v_total));
    if v_use > 0 then
      insert into wallet_entries (user_id, amount, reason, order_id) values (v_uid, -v_use, 'Paid for order ' || v_code, v_main);
    end if;
  end if;
  if v_use < v_total and (p_ref is null or char_length(trim(p_ref)) < 4) then
    raise exception 'Enter the mobile money transaction ID for the remaining %.', to_char(v_total - v_use, 'FM999990.00');
  end if;
  -- Spread the wallet part across the dishes (first dish first) so refunds stay exact
  v_left := v_use;
  for o in select x.id, order_total(x) as t from orders x where x.id = any(v_ids) order by (x.id <> v_main), x.created_at loop
    v_part := least(v_left, o.t); v_left := v_left - v_part;
    update orders set wallet_used = v_part,
           status = case when v_use >= v_total then 'paid' else 'pending' end,   -- one payment: all dishes paid together
           momo_ref = case when o.id = v_main and v_use < v_total then trim(p_ref) else null end
     where id = o.id;
  end loop;
  return json_build_object('id', v_main, 'code', v_code, 'ids', v_ids, 'total', v_total, 'wallet_used', v_use, 'momo_due', v_total - v_use,
                           'status', (select status from orders where id = v_main), 'order_date', (select order_date from orders where id = v_main));
end $$;

-- A code handed over at the drop point also marks the bag as delivered (the rider may have forgotten to tap it)
CREATE OR REPLACE FUNCTION public.collect_code(p_token text, p_code text, p_date date, p_pool uuid DEFAULT NULL::uuid, p_unpaid text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v text := norm_code(p_code); n int; v_done int; who text; v_ids uuid[]; v_name text; v_items text; v_qty int; v_paid boolean;
begin
  select count(*), count(*) filter (where o2.status = 'collected'),
         array_agg(o2.id order by o2.created_at) filter (where o2.status <> 'collected'),
         (array_agg(o2.customer_name order by o2.created_at))[1],
         string_agg(o2.qty || ' × ' || o2.item_name, ' + ' order by o2.created_at) filter (where o2.status <> 'collected'),
         sum(o2.qty) filter (where o2.status <> 'collected'),
         bool_and(o2.status in ('paid', 'collected'))
    into n, v_done, v_ids, v_name, v_items, v_qty, v_paid
    from orders o2
    join pools p on p.id = o2.pool_id
    left join riders r on r.id = p.rider_id
    join sites si on si.id = o2.site_id
    join kitchens k on k.id = o2.kitchen_id
   where o2.order_date = p_date and o2.code = v and o2.status in ('pending', 'paid', 'collected')
     and (p_pool is null or o2.pool_id = p_pool)
     and (r.token = p_token or si.host_token = p_token or (k.token = p_token and (k.delivery_mode = 'runner' or pool_free(p.id))));
  if n = 0 then raise exception 'No order with code % for you today.', coalesce(nullif(v, ''), p_code); end if;
  if v_done = n then raise exception 'Code % was already collected.', v; end if;
  -- Not paid yet: the person handing over chooses "Collect cash" or "Hold the meal" first
  if not v_paid and coalesce(p_unpaid, '') <> 'cash' then
    raise exception 'UNPAID:%:%', v_name, coalesce((select sum(order_total(o3) - o3.wallet_used - coalesce(o3.carried_amount, 0)) from orders o3 where o3.id = any(v_ids) and o3.status = 'pending'), 0);
  end if;
  who := case when exists (select 1 from riders where token = p_token) then 'rider'
              when exists (select 1 from kitchens where token = p_token) then 'runner' else 'host' end;
  update orders set status = 'collected', collected_at = now(), collected_by = who || case when p_unpaid = 'cash' and not v_paid then ' (cash)' else '' end where id = any(v_ids);
  -- A meal handed over means the bag is here: move the pool to Delivered if nobody tapped it yet
  update pools set status = 'delivered', delivered_at = coalesce(delivered_at, now())
   where id in (select pool_id from orders where id = any(v_ids)) and status in ('accepted', 'ready', 'picked_up', 'arriving');
  return json_build_object('name', v_name, 'items', v_items, 'item_name', v_items, 'qty', v_qty, 'was_paid', v_paid, 'code', v);
end $function$;

-- A vendor who can't cook can say so straight away, instead of customers waiting until the confirm time runs out.
-- Waiting pools are cancelled with the same money-back rules as a vendor who didn't confirm, and the day is paused.
create or replace function kitchen_skip_day(p_token text, p_date date)
returns json language plpgsql security definer set search_path = public as $$
declare k kitchens; v_pools uuid[]; v_n int := 0;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  if exists (select 1 from pools p where p.kitchen_id = k.id and p.order_date = p_date and p.status not in ('waiting', 'cancelled') and pool_meals(p.id) > 0) then
    raise exception 'You already confirmed this day and have orders. Message ChopPool if you can''t cook them.';
  end if;
  with gone as (
    update pools set status = 'cancelled' where kitchen_id = k.id and order_date = p_date and status = 'waiting' returning id)
  select coalesce(array_agg(id), '{}') into v_pools from gone;
  update orders o set status = 'cancelled', cancel_reason = 'The vendor isn''t cooking today',
                      refund_due = case when o.status in ('paid', 'collected') then greatest(0, order_total(o) - o.wallet_used) else 0 end,
                      refund_needed = (o.momo_ref is not null and not (o.user_id is not null and o.status in ('paid', 'collected')))
   where o.pool_id = any(v_pools) and o.status <> 'cancelled';
  get diagnostics v_n = row_count;
  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.wallet_used, 'Refund: the vendor isn''t cooking today', o.id from orders o
   where o.pool_id = any(v_pools) and o.status = 'cancelled' and o.wallet_used > 0 and o.user_id is not null
     and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.amount > 0 and w.reason like 'Refund:%');
  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.refund_due, 'Money back: the vendor isn''t cooking today, code ' || o.code, o.id from orders o
   where o.pool_id = any(v_pools) and o.status = 'cancelled' and o.refund_due > 0 and o.user_id is not null and not o.refund_needed
     and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.reason like 'Money back:%');
  update kitchens set paused_dates = array(select distinct x from unnest(paused_dates || p_date) x where x >= (now() at time zone 'utc')::date - 1) where id = k.id;
  delete from kitchen_days where kitchen_id = k.id and order_date = p_date;
  return json_build_object('orders', v_n, 'pools', coalesce(array_length(v_pools, 1), 0));
end $$;
revoke all on function kitchen_skip_day(text, date) from public;
grant execute on function kitchen_skip_day(text, date) to anon, authenticated;

-- A vendor who paused a day ("not cooking") can't receive orders for it, and the menu says so
create or replace function order_paused_guard() returns trigger language plpgsql security definer set search_path = public as $$
declare k kitchens;
begin
  select * into k from kitchens where id = new.kitchen_id;
  if found and new.order_date = any(k.paused_dates)
     and not exists (select 1 from kitchen_days where kitchen_id = k.id and order_date = new.order_date) then
    raise exception '% isn''t cooking %. Choose another vendor.', k.public_name,
      case when new.order_date = (now() at time zone 'utc')::date then 'today' else 'on that day' end;
  end if;
  return new;
end $$;
drop trigger if exists order_paused_guard on orders;
create trigger order_paused_guard before insert on orders for each row execute function order_paused_guard();

create or replace function board_data(p_date date) returns json
language plpgsql volatile security definer set search_path = public as $$
begin
  perform housekeeping();
  return json_build_object(
    'pools', coalesce((select json_agg(x) from (select p.id, p.order_date, p.site_id, p.kitchen_id, p.seq, p.status, p.created_at, pool_meals(p.id) as meals,
                                                       case when p.status = 'waiting' then wait_deadline(p.created_at, p.order_date) end as wait_until,
                                                       pool_free(p.id) as free
                                                  from pools p where p.order_date = p_date and p.status <> 'cancelled') x), '[]'::json),
    'load', coalesce((select json_object_agg(kitchen_id, meals) from (select kitchen_id, sum(qty)::int as meals from orders
                                                  where order_date = p_date and status <> 'cancelled' group by 1) l), '{}'::json),
    'activity', coalesce((select json_agg(a order by a.created_at desc) from (select * from recent_activity order by created_at desc limit 50) a), '[]'::json),
    'open', coalesce((select json_agg(k.id) from kitchens k where k.active and kitchen_is_open(k.id, p_date)), '[]'::json),
    'off', coalesce((select json_agg(k.id) from kitchens k where k.active and p_date = any(k.paused_dates)
                       and not exists (select 1 from kitchen_days d where d.kitchen_id = k.id and d.order_date = p_date)), '[]'::json));
end $$;

-- No cancelling once the vendor has confirmed the final batch (the app already hides the button)
create or replace function cancel_order(p_order uuid, p_reason text, p_refund text default 'wallet')
returns json language plpgsql security definer set search_path = public as $$
declare o orders; s settings; v_total numeric; v_momo numeric; v_credit numeric := 0; v_to text; c record; r json;
        v_wallet numeric := 0; v_momo_all numeric := 0;
begin
  select * into s from settings where id = 1;
  select * into o from orders where id = p_order for update;
  if not found then raise exception 'Order not found.'; end if;
  if o.user_id is not null and o.user_id is distinct from auth.uid() then raise exception 'Sign in with the account that placed this order.'; end if;
  if o.status not in ('pending', 'paid', 'quote_requested', 'quoted') then raise exception 'This order can no longer be cancelled.'; end if;
  if exists (select 1 from pools p where p.id = o.pool_id and p.status not in ('waiting', 'collecting')) then
    raise exception 'The vendor is already cooking this order, so it can''t be cancelled now.';
  end if;
  if (now() at time zone 'utc') >= o.order_date + s.cutoff then
    raise exception 'Orders close at %. The kitchen is already cooking, so it can''t be cancelled now.', to_char(s.cutoff, 'HH24:MI');
  end if;

  v_total := order_total(o);
  v_momo := greatest(0, v_total - o.wallet_used);

  if o.status in ('quote_requested', 'quoted') then
    v_to := 'nothing';
  elsif o.status = 'paid' and v_momo > 0 and o.user_id is not null and coalesce(p_refund, 'wallet') = 'wallet' then
    v_credit := v_momo; v_to := 'wallet';
  elsif v_momo > 0 then
    v_to := 'momo';
  else
    v_to := 'wallet';
  end if;
  v_credit := v_credit + o.wallet_used;

  update orders set status = 'cancelled',
         cancel_reason = 'You cancelled' || coalesce(' (' || nullif(left(trim(p_reason), 200), '') || ')', ''),
         refund_needed = (v_to = 'momo')
  where id = o.id;

  if v_credit > 0 and o.user_id is not null then
    insert into wallet_entries (user_id, amount, reason, order_id)
    values (o.user_id, v_credit, 'Refund: cancelled order ' || o.code, o.id);
  end if;
  v_wallet := case when o.user_id is not null then v_credit else 0 end;
  v_momo_all := case when v_to = 'momo' then v_momo else 0 end;

  -- Cancelling the main order cancels the plates added under its code
  for c in select id from orders where parent_id = o.id and status in ('pending', 'paid') loop
    r := cancel_order(c.id, p_reason, p_refund);
    v_wallet := v_wallet + coalesce((r ->> 'wallet_credit')::numeric, 0);
    v_momo_all := v_momo_all + coalesce((r ->> 'momo')::numeric, 0);
    if (r ->> 'refund') = 'momo' then v_to := 'momo'; end if;
  end loop;

  update pools set status = 'cancelled' where id = o.pool_id and status = 'waiting' and pool_meals(id) = 0;

  return json_build_object('refund', v_to, 'wallet_credit', v_wallet, 'momo', v_momo_all);
end $$;

-- ============================================================
-- ChopPool update 25
-- "Special request" is now "Custom order" in every message the database sends (wording only:
-- no tables or data change; older cancelled orders keep their old reason, the app shows it with the new words).

CREATE OR REPLACE FUNCTION public.housekeeping()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s settings;
begin
  select * into s from settings where id = 1;

  -- Vendors who didn't confirm in time: confirmed payments come back to the wallet (account holders) or by MoMo (guests)
  with expired as (
    update pools set status = 'cancelled'
    where status = 'waiting' and now() >= wait_deadline(created_at, order_date)
    returning id)
  update orders o set status = 'cancelled', cancel_reason = 'The seller did not confirm in time',
                      refund_due = case when o.status in ('paid', 'collected') then greatest(0, order_total(o) - o.wallet_used) else 0 end,
                      refund_needed = (o.momo_ref is not null and not (o.user_id is not null and o.status in ('paid', 'collected')))
  from expired e where o.pool_id = e.id and o.status <> 'cancelled';

  -- Payment never found by the time orders close: cancelled; anything that did arrive (short payment) goes back
  update orders set status = 'cancelled', cancel_reason = 'Payment not received',
                    refund_due = coalesce(amount_received, 0),
                    refund_needed = coalesce(amount_received, 0) > 0 and user_id is null
  where status = 'pending' and pay_issue is not null and (now() at time zone 'utc') >= order_date + s.cutoff;

  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.refund_due, 'Money back: payment was short, code ' || o.code, o.id
  from orders o
  where o.status = 'cancelled' and o.cancel_reason = 'Payment not received' and o.refund_due > 0 and o.user_id is not null and not o.refund_needed
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.reason like 'Money back:%');

  -- Wallet part of any cancelled order goes back to the wallet
  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.wallet_used, 'Refund: ' || coalesce(o.cancel_reason, 'order cancelled'), o.id
  from orders o
  where o.status = 'cancelled' and o.wallet_used > 0 and o.user_id is not null
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.amount > 0 and w.reason like 'Refund:%');

  -- MoMo part of a confirmed payment, for account holders, once (never when ChopPool refunds the MoMo instead)
  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.refund_due, 'Money back: the vendor didn''t confirm, code ' || o.code, o.id
  from orders o
  where o.status = 'cancelled' and o.refund_due > 0 and o.user_id is not null and not o.refund_needed
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.reason like 'Money back:%');

  update orders set status = 'cancelled', cancel_reason = 'Custom order not paid before cut-off'
  where status in ('quote_requested', 'quoted')
    and (now() at time zone 'utc') >= order_date + s.cutoff;

  -- Custom orders: the seller must price in time, and the customer must pay inside the payment window
  update orders o set status = 'cancelled', cancel_reason = 'The seller didn''t price your request in time'
   where o.status = 'quote_requested' and (now() at time zone 'utc') >= o.order_date + s.cutoff - make_interval(mins => s.quote_pay_min);
  update orders set status = 'cancelled', cancel_reason = 'Custom order not paid in time'
   where status = 'quoted' and quote_pay_by is not null and now() > quote_pay_by + interval '30 seconds';

  -- "Got my food" confirms itself a while after handover, unless a problem was reported
  -- Counted from when the rider marks the pool Delivered (or from the code check, whichever came first)
  update orders o set received_at = now(), status = 'collected', collected_at = coalesce(o.collected_at, now()), collected_by = coalesce(o.collected_by, 'auto')
    from pools p
   where p.id = o.pool_id and o.parent_id is null and o.status in ('paid', 'collected') and o.received_at is null and o.problem is null
     and ((p.status = 'delivered' and p.delivered_at is not null and p.delivered_at + make_interval(mins => s.auto_receive_min) <= now())
          or (o.collected_at is not null and o.collected_at + make_interval(mins => s.auto_receive_min) <= now()));
  -- Extra plates in the same bag follow their main order
  update orders c set status = 'collected', collected_at = coalesce(c.collected_at, now()), collected_by = coalesce(c.collected_by, 'with main order')
    from orders m
   where c.parent_id = m.id and c.status = 'paid' and m.received_at is not null;

  -- Cashback: posted once, as a fixed wallet line, when the order is received (or its pool was delivered a while ago).
  -- Orders from before the ledger started keep the old timing (after cut-off) so no balance changes.
  with e as (
    select o.id, o.user_id, o.code, order_cashback(o.id) as cb
      from orders o join pools p on p.id = o.pool_id
     where o.parent_id is null and o.user_id is not null and not o.cashback_posted
       and o.status in ('paid', 'collected') and p.status <> 'cancelled'
       and (o.problem is null or o.problem_resolved_at is not null)
       and ((s.cashback_ledger_from is not null and o.created_at < s.cashback_ledger_from and (now() at time zone 'utc') >= o.order_date + s.cutoff)
            or o.received_at is not null
            or (p.status = 'delivered' and p.delivered_at is not null and p.delivered_at + make_interval(mins => s.auto_receive_min) <= now()))
     for update of o skip locked),
  ins as (
    insert into wallet_entries (user_id, amount, reason, order_id)
    select e.user_id, e.cb, 'Delivery cashback, code ' || e.code, e.id from e where e.cb > 0
      and not exists (select 1 from wallet_entries w where w.order_id = e.id and w.reason like 'Delivery cashback%')
    returning 1)
  update orders set cashback_posted = true where id in (select id from e);
end $function$;

CREATE OR REPLACE FUNCTION public.place_order(p_site uuid, p_item uuid, p_qty integer, p_name text, p_phone text, p_ref text, p_addons text[] DEFAULT '{}'::text[], p_note text DEFAULT NULL::text, p_special text DEFAULT NULL::text, p_use_wallet boolean DEFAULT false, p_join uuid DEFAULT NULL::uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  s settings; m menu_items; k kitchens; si sites; pl pools; par orders;
  d date := current_order_date();
  v_load int; v_code text; v_id uuid; v_add jsonb; v_add_total numeric; v_special text; v_pay json;
  v_open boolean; v_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
begin
  perform housekeeping();
  select * into s from settings where id = 1;
  select * into m from menu_items where id = p_item and active;
  if not found then raise exception 'That dish is no longer available.'; end if;
  select * into k from kitchens where id = m.kitchen_id and active;
  if not found then raise exception 'That vendor is not taking orders.'; end if;
  if p_qty is null or p_qty < 1 or p_qty > least(5, s.max_meals) then raise exception 'Choose between 1 and 5 meals.'; end if;

  v_special := nullif(trim(coalesce(p_special, '')), '');
  select coalesce(jsonb_agg(a), '[]'::jsonb), coalesce(sum((a ->> 'price')::numeric), 0)
    into v_add, v_add_total
  from jsonb_array_elements(m.addons) a where a ->> 'name' = any(coalesce(p_addons, '{}'));

  perform pg_advisory_xact_lock(hashtext('cp' || k.id::text || d::text));
  select coalesce(sum(qty), 0) into v_load from orders where kitchen_id = k.id and order_date = d and status <> 'cancelled'
     and not (status = 'pending' and pay_issue is not null and pay_issue <> 'short');   -- payments we couldn't find don't hold seats
  if v_load + p_qty > k.capacity then raise exception 'This menu is fully booked for today. Try another one.'; end if;

  if p_join is not null then
    -- Another plate for an order already placed: same code and bag, no extra delivery
    select * into par from orders where id = p_join and parent_id is null for update;
    if not found or par.status not in ('pending', 'paid') then raise exception 'That order can''t take another plate. Start a new order instead.'; end if;
    if not ((auth.uid() is not null and par.user_id = auth.uid()) or par.phone = v_phone) then
      raise exception 'Use the phone or account that placed the order.';
    end if;
    if par.kitchen_id <> k.id then raise exception 'Add a dish from the same vendor.'; end if;
    if par.order_date <> d or (now() at time zone 'utc') >= par.order_date + s.cutoff then
      raise exception 'Orders closed at %. You can''t add to this order now.', to_char(s.cutoff, 'HH24:MI');
    end if;
    if v_special is not null then raise exception 'Custom orders can''t be added to an order. Choose from the menu.'; end if;
    select * into pl from pools where id = par.pool_id;
    if pl.status not in ('waiting', 'collecting') then raise exception 'This pool has closed. Start a new order instead.'; end if;
    if pool_meals(pl.id) + p_qty > s.max_meals then raise exception 'This pool is full. Start a new order for more plates.'; end if;
    insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                        addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status,
                        parent_id, fee_per_meal)
    values (d, pl.id, par.site_id, k.id, m.id, par.user_id, m.name, m.price, p_qty, v_add, v_add_total,
            nullif(trim(coalesce(p_note, '')), ''), null, par.customer_name, par.phone, par.code, 0, s.service_fee, 'pending',
            par.id, true)
    returning id, code into v_id, v_code;
  else
    if (select count(*) from orders where phone = v_phone and parent_id is null and status = 'pending' and created_at > now() - interval '1 day') >= 3 then
      raise exception 'You have 3 orders waiting for their payment to be checked. Wait for those before placing another.';
    end if;
    select * into si from sites where id = p_site and active;
    if not found then raise exception 'That drop point is not active.'; end if;
    if k.site_id is not null and k.site_id <> si.id then raise exception 'That vendor only delivers to another drop point.'; end if;
    if v_special is not null and d = (now() at time zone 'utc')::date and (now() at time zone 'utc')::time >= s.special_cutoff then
      raise exception 'Custom orders close at %. You can still order from the menu.', to_char(s.special_cutoff, 'HH24:MI');
    end if;
    -- While the vendor hasn't confirmed, everyone at the building joins the same waiting pool
    v_open := kitchen_is_open(k.id, d);
    select p.* into pl from pools p
     where p.order_date = d and p.site_id = si.id and p.kitchen_id = k.id
       and p.status = case when v_open then 'collecting' else 'waiting' end
       and pool_meals(p.id) + p_qty <= s.max_meals
     order by p.seq limit 1;
    if not found then
      insert into pools (order_date, site_id, kitchen_id, seq, status)
      values (d, si.id, k.id, coalesce((select max(seq) from pools where order_date = d and site_id = si.id and kitchen_id = k.id and status <> 'cancelled'), 0) + 1,
              case when v_open then 'collecting' else 'waiting' end)
      returning * into pl;
    end if;
    v_code := new_code(si.id, d, pl.id);
    insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                        addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status, fee_per_meal)
    values (d, pl.id, si.id, k.id, m.id, auth.uid(), m.name, m.price, p_qty, v_add, v_add_total,
            nullif(trim(coalesce(p_note, '')), ''), v_special, trim(p_name), v_phone,
            v_code, ceil(fee_for(0, pool_trip(pl.id)) / p_qty * 2) / 2, s.service_fee, case when v_special is null then 'pending' else 'quote_requested' end, true)
    returning id into v_id;
  end if;

  if v_special is null then
    v_pay := settle_payment(v_id, p_ref, p_use_wallet);
  end if;

  return json_build_object('id', v_id, 'code', v_code, 'order_date', d, 'pool_seq', pl.seq, 'pool_status', pl.status,
    'pool_id', pl.id, 'meals', pool_meals(pl.id), 'status', (select status from orders where id = v_id), 'payment', v_pay,
    'parent_id', p_join);
end $function$;

CREATE OR REPLACE FUNCTION public.quote_window_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
begin
  if old.status = 'quoted' and new.status in ('pending', 'paid') and old.quote_pay_by is not null and now() > old.quote_pay_by + interval '30 seconds' then
    raise exception 'The time to pay for this custom order has run out.';
  end if;
  return new;
end $function$;

-- ============================================================
-- ChopPool update 26
-- Remove some plates, not the whole order: a customer can take, say, 1 of 3 plates off before cut-off.
-- The food (and per-meal service fee) for the removed plates is refunded; the delivery already paid stays with the order.
-- Only for orders whose payment is confirmed (a waiting payment can still be cancelled whole, as before).

create or replace function reduce_plates(p_order uuid, p_remove int, p_reason text default null, p_refund text default 'wallet')
returns json language plpgsql security definer set search_path = public as $$
declare o orders; s settings; v_new int; v_per numeric; v_back numeric; v_w numeric; v_m numeric; v_credit numeric := 0; v_to text := 'wallet';
begin
  select * into s from settings where id = 1;
  select * into o from orders where id = p_order for update;
  if not found then raise exception 'Order not found.'; end if;
  if o.user_id is not null and o.user_id is distinct from auth.uid() then raise exception 'Sign in with the account that placed this order.'; end if;
  if o.status = 'pending' then raise exception 'Your payment is still being checked. You can remove plates once it''s confirmed, or cancel this order.'; end if;
  if o.status <> 'paid' or o.special_request is not null then raise exception 'Plates can''t be removed from this order.'; end if;
  if exists (select 1 from pools p where p.id = o.pool_id and p.status not in ('waiting', 'collecting')) then
    raise exception 'The vendor is already cooking this order, so it can''t be changed now.';
  end if;
  if (now() at time zone 'utc') >= o.order_date + s.cutoff then
    raise exception 'Orders close at %. The kitchen is already cooking, so it can''t be changed now.', to_char(s.cutoff, 'HH24:MI');
  end if;
  if p_remove is null or p_remove < 1 or p_remove >= o.qty then
    raise exception 'Choose between 1 and % plates to remove. To remove them all, cancel the order.', o.qty - 1;
  end if;

  v_new := o.qty - p_remove;
  v_per := o.unit_price + o.addons_total + case when o.fee_per_meal then o.service_fee else 0 end;
  v_back := round(v_per * p_remove, 2);

  -- Wallet money goes back to the wallet first, then the rest as the customer chose
  v_w := least(v_back, o.wallet_used);
  v_m := v_back - v_w;
  if o.user_id is not null then v_credit := v_w; end if;
  if v_m > 0 and o.user_id is not null and coalesce(p_refund, 'wallet') = 'wallet' then v_credit := v_credit + v_m; v_m := 0; end if;
  if v_m > 0 then v_to := 'momo'; end if;

  update orders set qty = v_new,
         -- the main order carries the delivery: keep the full trip it paid for
         max_fee = case when parent_id is null and max_fee > 0 then max_fee * o.qty / v_new else max_fee end,
         wallet_used = wallet_used - v_w,
         refund_needed = refund_needed or v_m > 0,
         refund_due = case when v_m > 0 then (case when refund_needed then coalesce(refund_due, 0) else 0 end) + v_m else refund_due end,
         note = note
   where id = o.id;

  if v_credit > 0 then
    insert into wallet_entries (user_id, amount, reason, order_id)
    values (o.user_id, v_credit, 'Refund: removed ' || p_remove || ' plate' || case when p_remove = 1 then '' else 's' end || ' from code ' || o.code
            || coalesce(' (' || nullif(left(trim(p_reason), 200), '') || ')', ''), o.id);
  end if;

  return json_build_object('refund', v_to, 'wallet_credit', v_credit, 'momo', v_m, 'qty', v_new);
end $$;
revoke all on function reduce_plates(uuid, int, text, text) from public;
grant execute on function reduce_plates(uuid, int, text, text) to anon, authenticated;

-- ============================================================
-- ChopPool update 27 (tester feedback)

-- Adding several dishes to an order you already have (joining your own code): one payment for all of them.
-- place_basket gains p_join; the first new dish carries the payment and the others follow it (same code, packed together).
drop function if exists place_basket(uuid, jsonb, text, text, text, boolean, text, text);
create or replace function place_basket(p_site uuid, p_lines jsonb, p_name text, p_phone text, p_ref text,
                                        p_use_wallet boolean default false, p_payer_phone text default null, p_payer_network text default null,
                                        p_join uuid default null)
returns json language plpgsql security definer set search_path = public as $$
declare
  ln jsonb; n int := 0; r json; v_main uuid; v_code text; v_ids uuid[] := '{}'; v_total numeric := 0; v_use numeric := 0; v_left numeric;
  v_uid uuid := auth.uid(); o record; v_payer uuid; v_part numeric; v_meals int := 0; v_kitchen uuid; v_pp text := regexp_replace(coalesce(p_payer_phone, ''), '\D', '', 'g');
  s settings;
begin
  select * into s from settings where id = 1;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then raise exception 'Your tray is empty.'; end if;
  if jsonb_array_length(p_lines) > 8 then raise exception 'Up to 8 different dishes in one order.'; end if;
  select coalesce(sum(greatest(1, coalesce((x ->> 'qty')::int, 1))), 0) into v_meals from jsonb_array_elements(p_lines) x;
  if v_meals > least(10, s.max_meals) then raise exception 'Up to % meals in one order.', least(10, s.max_meals); end if;
  if (select count(distinct m.kitchen_id) from jsonb_array_elements(p_lines) x join menu_items m on m.id = (x ->> 'item')::uuid) > 1
     or (p_join is not null and exists (select 1 from jsonb_array_elements(p_lines) x join menu_items m on m.id = (x ->> 'item')::uuid
                                         where m.kitchen_id <> (select kitchen_id from orders where id = p_join))) then
    raise exception 'Order from one vendor at a time.';
  end if;
  if v_pp <> '' and v_pp !~ '^0\d{9}$' then raise exception 'Enter the 10-digit mobile money number you paid from.'; end if;

  for ln in select * from jsonb_array_elements(p_lines) loop
    n := n + 1;
    r := place_order(p_site, (ln ->> 'item')::uuid, greatest(1, coalesce((ln ->> 'qty')::int, 1)), p_name, p_phone, 'BASKET',
                     coalesce((select array_agg(a) from jsonb_array_elements_text(coalesce(ln -> 'addons', '[]'::jsonb)) a), '{}'),
                     ln ->> 'note', null, false, coalesce(p_join, v_main));
    if n = 1 then v_main := (r ->> 'id')::uuid; v_code := r ->> 'code'; end if;   -- with p_join: the first new dish is the one that carries the payment
    v_ids := v_ids || (r ->> 'id')::uuid;
  end loop;

  -- One payment for everything under this code: wallet first, the rest by mobile money
  update orders set momo_ref = null, status = 'pending', basket = (id <> v_main),
         payer_phone = nullif(v_pp, ''), payer_network = nullif(trim(coalesce(p_payer_network, '')), '')
   where id = any(v_ids);
  select coalesce(sum(order_total(x)), 0) into v_total from orders x where x.id = any(v_ids);
  if p_use_wallet and v_uid is not null and exists (select 1 from orders where id = v_main and user_id = v_uid) then
    v_use := greatest(0, least(wallet_balance(v_uid), v_total));
    if v_use > 0 then
      insert into wallet_entries (user_id, amount, reason, order_id) values (v_uid, -v_use, 'Paid for order ' || v_code, v_main);
    end if;
  end if;
  if v_use < v_total and (p_ref is null or char_length(trim(p_ref)) < 4) then
    raise exception 'Enter the mobile money transaction ID for the remaining %.', to_char(v_total - v_use, 'FM999990.00');
  end if;
  -- Spread the wallet part across the dishes (first dish first) so refunds stay exact
  v_left := v_use;
  for o in select x.id, order_total(x) as t from orders x where x.id = any(v_ids) order by (x.id <> v_main), x.created_at loop
    v_part := least(v_left, o.t); v_left := v_left - v_part;
    update orders set wallet_used = v_part,
           status = case when v_use >= v_total then 'paid' else 'pending' end,   -- one payment: all dishes paid together
           momo_ref = case when o.id = v_main and v_use < v_total then trim(p_ref) else null end
     where id = o.id;
  end loop;
  return json_build_object('id', v_main, 'code', v_code, 'ids', v_ids, 'total', v_total, 'wallet_used', v_use, 'momo_due', v_total - v_use,
                           'status', (select status from orders where id = v_main), 'order_date', (select order_date from orders where id = v_main));
end $$;

revoke all on function place_basket(uuid, jsonb, text, text, text, boolean, text, text, uuid) from public;
grant execute on function place_basket(uuid, jsonb, text, text, text, boolean, text, text, uuid) to anon, authenticated;

create or replace function basket_follow() returns trigger language plpgsql security definer set search_path = public as $$
begin
  -- The dish carrying a payment decides for the dishes paid with it: the code's added dishes (new order),
  -- or the dishes added together to an existing code (same parent, placed in the same moment)
  if new.status is distinct from old.status then
    if new.status = 'paid' and old.status = 'pending' then
      update orders set status = 'paid' where basket and status = 'pending'
         and (parent_id = new.id or (new.parent_id is not null and parent_id = new.parent_id and created_at = new.created_at and id <> new.id));
    elsif new.status = 'cancelled' and new.cancel_reason = 'Payment not received' then
      update orders set status = 'cancelled', cancel_reason = 'Payment not received', refund_due = 0, refund_needed = false
       where basket and status = 'pending'
         and (parent_id = new.id or (new.parent_id is not null and parent_id = new.parent_id and created_at = new.created_at and id <> new.id));
    end if;
  end if;
  return null;
end $$;

-- Vendor fee: a vendor's automatic cooking days only open once they've accepted the current ChopPool fee
-- (before, automatic days kept running at the old 0% because the "Accept terms" step never came up)
create or replace function kitchen_is_open(p_kitchen uuid, p_date date) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from kitchen_days where kitchen_id = p_kitchen and order_date = p_date)
      or exists (select 1 from kitchens k, settings s where s.id = 1 and k.id = p_kitchen and k.active
                   and extract(isodow from p_date)::int = any(k.auto_days) and not (p_date = any(k.paused_dates))
                   and s.vendor_fee_rate <= coalesce(k.fee_ack, 0) and s.vendor_fee_free >= coalesce(k.fee_free_ack, 5));
$$;

-- Rider sign-up: Ghana Card number, driving licence number and expiry (seen only by the ChopPool team)
alter table riders add column if not exists ghana_card text;
alter table riders add column if not exists licence_no text;
alter table riders add column if not exists licence_expiry date;
drop function if exists rider_apply(text, text, text, text, text);
create or replace function rider_apply(p_name text, p_phone text, p_bike text, p_area text, p_momo text,
                                       p_ghana_card text default null, p_licence_no text default null, p_licence_expiry date default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
        v_card text := upper(regexp_replace(coalesce(p_ghana_card, ''), '[^0-9A-Za-z]', '', 'g'));
        v_lic text := upper(left(trim(coalesce(p_licence_no, '')), 20));
begin
  if length(trim(coalesce(p_name, ''))) < 2 then raise exception 'Add your full name.'; end if;
  if v_phone !~ '^0\d{9}$' then raise exception 'Enter your 10-digit phone number, like 024 123 4567.'; end if;
  if v_card !~ '^GHA\d{10}$' then raise exception 'Enter your Ghana Card number, like GHA-123456789-0.'; end if;
  if length(regexp_replace(v_lic, '[^0-9A-Z]', '', 'g')) < 5 then raise exception 'Enter your driving licence number.'; end if;
  if p_licence_expiry is null or p_licence_expiry < (now() at time zone 'utc')::date then raise exception 'Your driving licence has expired. Renew it, then apply.'; end if;
  if exists (select 1 from riders where regexp_replace(coalesce(phone, ''), '\D', '', 'g') = v_phone) then raise exception 'This phone number has already applied.'; end if;
  if exists (select 1 from riders where ghana_card = 'GHA-' || substr(v_card, 4, 9) || '-' || substr(v_card, 13, 1)) then raise exception 'This Ghana Card has already applied.'; end if;
  if (select count(*) from riders where status = 'pending' and created_at > now() - interval '1 day') > 50 then raise exception 'Too many applications today. Please try tomorrow.'; end if;
  insert into riders (name, phone, bike, area, momo, status, active, ghana_card, licence_no, licence_expiry)
  values (left(trim(p_name), 60), v_phone, left(trim(coalesce(p_bike, '')), 60), left(trim(coalesce(p_area, '')), 60), left(regexp_replace(coalesce(p_momo, ''), '[^0-9 ]', '', 'g'), 20), 'pending', false,
          'GHA-' || substr(v_card, 4, 9) || '-' || substr(v_card, 13, 1), v_lic, p_licence_expiry);
end $$;
revoke all on function rider_apply(text, text, text, text, text, text, text, date) from public;
grant execute on function rider_apply(text, text, text, text, text, text, text, date) to anon, authenticated;

-- Buildings customers add go live straight away (an existing one nearby or with the same name is reused)
CREATE OR REPLACE FUNCTION public.request_site(p_name text, p_drop_point text, p_lat double precision, p_lng double precision, p_note text DEFAULT NULL::text, p_endpoint text DEFAULT NULL::text)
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
  -- Already on ChopPool (or already asked for)? Same name, or a building within 80 m: use that one instead of a copy
  select * into si from sites
   where status in ('active', 'pending') and not archived
     and (lower(regexp_replace(name, '\s+', ' ', 'g')) = lower(regexp_replace(trim(p_name), '\s+', ' ', 'g'))
          or (lat is not null and dist_m(lat, lng, p_lat, p_lng) <= 80))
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
    insert into sites (name, drop_point, lat, lng, status, requested_by, request_note)
    values (trim(p_name), trim(p_drop_point), p_lat, p_lng, 'active', auth.uid(), coalesce(nullif(trim(coalesce(p_note, '')), ''), 'Added by a customer'))
    returning * into si;
  end if;
  if auth.uid() is not null or p_endpoint is not null then
    insert into site_waiters (site_id, user_id, endpoint) values (si.id, auth.uid(), p_endpoint) on conflict do nothing;
  end if;
  select count(*) into v_n from site_waiters where site_id = si.id;
  return json_build_object('id', si.id, 'name', si.name, 'status', si.status, 'joined', v_joined, 'waiting', greatest(v_n, 1));
end $function$;
-- Buildings already waiting for approval go live now too
update sites set status = 'active' where status = 'pending' and not archived;

-- ---------- update 28 ----------
-- ChopPool update 28: vendors set meals per pool and meals per day (or no daily limit)
-- Safe to run more than once.

-- Settings: the default pool size (was the app-wide 15 seats) and the most any vendor can choose
alter table settings add column if not exists pool_ceiling int not null default 15;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'settings_pool_ceiling_chk') then
    alter table settings add constraint settings_pool_ceiling_chk check (pool_ceiling between 5 and 50);
  end if;
end $$;

-- Vendors: their own pool size (empty = the default) and an optional "no daily limit"
alter table kitchens add column if not exists pool_size int;
alter table kitchens add column if not exists no_daily_limit boolean not null default false;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'kitchens_pool_size_chk') then
    alter table kitchens add constraint kitchens_pool_size_chk check (pool_size is null or pool_size between 5 and 50);
  end if;
end $$;
-- One-time switch from 15 seats to a default of 10 (only before anyone has chosen a size)
update settings set max_meals = 10 where id = 1 and max_meals = 15 and not exists (select 1 from kitchens where pool_size is not null);

-- The size of this vendor's pools: their choice, or the default, never above the ceiling or below 5
create or replace function kitchen_pool_size(p_kitchen uuid) returns int language sql stable security definer set search_path = public as $$
  select greatest(5, least(coalesce(k.pool_size, s.max_meals), s.pool_ceiling))
  from kitchens k cross join settings s where k.id = p_kitchen and s.id = 1;
$$;
grant execute on function kitchen_pool_size(uuid) to anon, authenticated;

-- What customers see about each vendor now includes the pool size and the daily limit
create or replace view public_menus as
  select k.id, k.public_name, k.tagline, k.capacity, k.site_id, k.added_by_customer, k.lat, k.lng,
         case when k.free_m > 0 then least(k.free_m, s.free_max_m) end as free_m, k.free_min,
         greatest(5, least(coalesce(k.pool_size, s.max_meals), s.pool_ceiling)) as pool_size, k.no_daily_limit, k.pool_size as pool_size_own
  from kitchens k cross join settings s where k.active and s.id = 1;
grant select on public_menus to anon, authenticated;

-- Vendor sets meals per pool (empty = ChopPool's default) and meals per day (or no limit)
create or replace function vendor_set_capacity(p_token text, p_pool int, p_daily int, p_no_limit boolean)
returns json language plpgsql security definer set search_path = public as $$
declare k kitchens; s settings;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  select * into s from settings where id = 1;
  if p_pool is not null and (p_pool < 5 or p_pool > s.pool_ceiling) then
    raise exception 'Meals per pool must be between 5 and %.', s.pool_ceiling;
  end if;
  if not coalesce(p_no_limit, false) and (p_daily is null or p_daily < 5 or p_daily > 1000) then
    raise exception 'Enter how many meals you can make in a day (5 or more), or tick No daily limit.';
  end if;
  update kitchens set pool_size = case when p_pool = s.max_meals then null else p_pool end,
                      no_daily_limit = coalesce(p_no_limit, false),
                      capacity = case when coalesce(p_no_limit, false) then capacity else p_daily end
  where id = k.id returning * into k;
  return json_build_object('pool_size', kitchen_pool_size(k.id), 'pool_size_own', k.pool_size, 'capacity', k.capacity, 'no_daily_limit', k.no_daily_limit);
end $$;
revoke execute on function vendor_set_capacity(text, int, int, boolean) from public;
grant execute on function vendor_set_capacity(text, int, int, boolean) to anon, authenticated;

CREATE OR REPLACE FUNCTION public.place_order(p_site uuid, p_item uuid, p_qty integer, p_name text, p_phone text, p_ref text, p_addons text[] DEFAULT '{}'::text[], p_note text DEFAULT NULL::text, p_special text DEFAULT NULL::text, p_use_wallet boolean DEFAULT false, p_join uuid DEFAULT NULL::uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  s settings; m menu_items; k kitchens; si sites; pl pools; par orders;
  d date := current_order_date();
  v_load int; v_code text; v_id uuid; v_add jsonb; v_add_total numeric; v_special text; v_pay json;
  v_open boolean; v_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  v_ps int; v_need int;
begin
  perform housekeeping();
  select * into s from settings where id = 1;
  select * into m from menu_items where id = p_item and active;
  if not found then raise exception 'That dish is no longer available.'; end if;
  select * into k from kitchens where id = m.kitchen_id and active;
  if not found then raise exception 'That vendor is not taking orders.'; end if;
  v_ps := kitchen_pool_size(k.id);
  if p_qty is null or p_qty < 1 or p_qty > least(5, v_ps) then raise exception 'Choose between 1 and % meals.', least(5, v_ps); end if;
  -- A tray of several dishes needs one pool with room for all of it
  v_need := greatest(p_qty, coalesce(nullif(current_setting('cp.basket_meals', true), '')::int, 0));

  v_special := nullif(trim(coalesce(p_special, '')), '');
  select coalesce(jsonb_agg(a), '[]'::jsonb), coalesce(sum((a ->> 'price')::numeric), 0)
    into v_add, v_add_total
  from jsonb_array_elements(m.addons) a where a ->> 'name' = any(coalesce(p_addons, '{}'));

  perform pg_advisory_xact_lock(hashtext('cp' || k.id::text || d::text));
  select coalesce(sum(qty), 0) into v_load from orders where kitchen_id = k.id and order_date = d and status <> 'cancelled'
     and not (status = 'pending' and pay_issue is not null and pay_issue <> 'short');   -- payments we couldn't find don't hold seats
  if not k.no_daily_limit and v_load + p_qty > k.capacity then raise exception 'This menu is fully booked for today. Try another one.'; end if;

  if p_join is not null then
    -- Another plate for an order already placed: same code and bag, no extra delivery
    select * into par from orders where id = p_join and parent_id is null for update;
    if not found or par.status not in ('pending', 'paid') then raise exception 'That order can''t take another plate. Start a new order instead.'; end if;
    if not ((auth.uid() is not null and par.user_id = auth.uid()) or par.phone = v_phone) then
      raise exception 'Use the phone or account that placed the order.';
    end if;
    if par.kitchen_id <> k.id then raise exception 'Add a dish from the same vendor.'; end if;
    if par.order_date <> d or (now() at time zone 'utc') >= par.order_date + s.cutoff then
      raise exception 'Orders closed at %. You can''t add to this order now.', to_char(s.cutoff, 'HH24:MI');
    end if;
    if v_special is not null then raise exception 'Custom orders can''t be added to an order. Choose from the menu.'; end if;
    select * into pl from pools where id = par.pool_id;
    if pl.status not in ('waiting', 'collecting') then raise exception 'This pool has closed. Start a new order instead.'; end if;
    if pool_meals(pl.id) + p_qty > v_ps then raise exception 'This pool is full. Start a new order for more plates.'; end if;
    insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                        addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status,
                        parent_id, fee_per_meal)
    values (d, pl.id, par.site_id, k.id, m.id, par.user_id, m.name, m.price, p_qty, v_add, v_add_total,
            nullif(trim(coalesce(p_note, '')), ''), null, par.customer_name, par.phone, par.code, 0, s.service_fee, 'pending',
            par.id, true)
    returning id, code into v_id, v_code;
  else
    if (select count(*) from orders where phone = v_phone and parent_id is null and status = 'pending' and created_at > now() - interval '1 day') >= 3 then
      raise exception 'You have 3 orders waiting for their payment to be checked. Wait for those before placing another.';
    end if;
    select * into si from sites where id = p_site and active;
    if not found then raise exception 'That drop point is not active.'; end if;
    if k.site_id is not null and k.site_id <> si.id then raise exception 'That vendor only delivers to another drop point.'; end if;
    if v_special is not null and d = (now() at time zone 'utc')::date and (now() at time zone 'utc')::time >= s.special_cutoff then
      raise exception 'Custom orders close at %. You can still order from the menu.', to_char(s.special_cutoff, 'HH24:MI');
    end if;
    -- While the vendor hasn't confirmed, everyone at the building joins the same waiting pool
    v_open := kitchen_is_open(k.id, d);
    select p.* into pl from pools p
     where p.order_date = d and p.site_id = si.id and p.kitchen_id = k.id
       and p.status = case when v_open then 'collecting' else 'waiting' end
       and pool_meals(p.id) + v_need <= v_ps
     order by p.seq limit 1;
    if not found then
      insert into pools (order_date, site_id, kitchen_id, seq, status)
      values (d, si.id, k.id, coalesce((select max(seq) from pools where order_date = d and site_id = si.id and kitchen_id = k.id and status <> 'cancelled'), 0) + 1,
              case when v_open then 'collecting' else 'waiting' end)
      returning * into pl;
    end if;
    v_code := new_code(si.id, d, pl.id);
    insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                        addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status, fee_per_meal)
    values (d, pl.id, si.id, k.id, m.id, auth.uid(), m.name, m.price, p_qty, v_add, v_add_total,
            nullif(trim(coalesce(p_note, '')), ''), v_special, trim(p_name), v_phone,
            v_code, ceil(fee_for(0, pool_trip(pl.id)) / p_qty * 2) / 2, s.service_fee, case when v_special is null then 'pending' else 'quote_requested' end, true)
    returning id into v_id;
  end if;

  if v_special is null then
    v_pay := settle_payment(v_id, p_ref, p_use_wallet);
  end if;

  return json_build_object('id', v_id, 'code', v_code, 'order_date', d, 'pool_seq', pl.seq, 'pool_status', pl.status,
    'pool_id', pl.id, 'meals', pool_meals(pl.id), 'status', (select status from orders where id = v_id), 'payment', v_pay,
    'parent_id', p_join);
end $function$;

CREATE OR REPLACE FUNCTION public.place_basket(p_site uuid, p_lines jsonb, p_name text, p_phone text, p_ref text, p_use_wallet boolean DEFAULT false, p_payer_phone text DEFAULT NULL::text, p_payer_network text DEFAULT NULL::text, p_join uuid DEFAULT NULL::uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  ln jsonb; n int := 0; r json; v_main uuid; v_code text; v_ids uuid[] := '{}'; v_total numeric := 0; v_use numeric := 0; v_left numeric;
  v_uid uuid := auth.uid(); o record; v_payer uuid; v_part numeric; v_meals int := 0; v_kitchen uuid; v_pp text := regexp_replace(coalesce(p_payer_phone, ''), '\D', '', 'g');
  s settings; v_ps int;
begin
  select * into s from settings where id = 1;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then raise exception 'Your tray is empty.'; end if;
  if jsonb_array_length(p_lines) > 8 then raise exception 'Up to 8 different dishes in one order.'; end if;
  select coalesce(sum(greatest(1, coalesce((x ->> 'qty')::int, 1))), 0) into v_meals from jsonb_array_elements(p_lines) x;
  -- One order can't be bigger than the vendor's pool
  select kitchen_pool_size(min(m.kitchen_id::text)::uuid) into v_ps from jsonb_array_elements(p_lines) x join menu_items m on m.id = (x ->> 'item')::uuid;
  if v_meals > least(10, coalesce(v_ps, s.max_meals)) then raise exception 'Up to % meals in one order from this vendor.', least(10, coalesce(v_ps, s.max_meals)); end if;
  if p_join is null then perform set_config('cp.basket_meals', v_meals::text, true); end if;
  if (select count(distinct m.kitchen_id) from jsonb_array_elements(p_lines) x join menu_items m on m.id = (x ->> 'item')::uuid) > 1
     or (p_join is not null and exists (select 1 from jsonb_array_elements(p_lines) x join menu_items m on m.id = (x ->> 'item')::uuid
                                         where m.kitchen_id <> (select kitchen_id from orders where id = p_join))) then
    raise exception 'Order from one vendor at a time.';
  end if;
  if v_pp <> '' and v_pp !~ '^0\d{9}$' then raise exception 'Enter the 10-digit mobile money number you paid from.'; end if;

  for ln in select * from jsonb_array_elements(p_lines) loop
    n := n + 1;
    r := place_order(p_site, (ln ->> 'item')::uuid, greatest(1, coalesce((ln ->> 'qty')::int, 1)), p_name, p_phone, 'BASKET',
                     coalesce((select array_agg(a) from jsonb_array_elements_text(coalesce(ln -> 'addons', '[]'::jsonb)) a), '{}'),
                     ln ->> 'note', null, false, coalesce(p_join, v_main));
    if n = 1 then v_main := (r ->> 'id')::uuid; v_code := r ->> 'code'; end if;   -- with p_join: the first new dish is the one that carries the payment
    v_ids := v_ids || (r ->> 'id')::uuid;
  end loop;

  perform set_config('cp.basket_meals', '', true);
  -- One payment for everything under this code: wallet first, the rest by mobile money
  update orders set momo_ref = null, status = 'pending', basket = (id <> v_main),
         payer_phone = nullif(v_pp, ''), payer_network = nullif(trim(coalesce(p_payer_network, '')), '')
   where id = any(v_ids);
  select coalesce(sum(order_total(x)), 0) into v_total from orders x where x.id = any(v_ids);
  if p_use_wallet and v_uid is not null and exists (select 1 from orders where id = v_main and user_id = v_uid) then
    v_use := greatest(0, least(wallet_balance(v_uid), v_total));
    if v_use > 0 then
      insert into wallet_entries (user_id, amount, reason, order_id) values (v_uid, -v_use, 'Paid for order ' || v_code, v_main);
    end if;
  end if;
  if v_use < v_total and (p_ref is null or char_length(trim(p_ref)) < 4) then
    raise exception 'Enter the mobile money transaction ID for the remaining %.', to_char(v_total - v_use, 'FM999990.00');
  end if;
  -- Spread the wallet part across the dishes (first dish first) so refunds stay exact
  v_left := v_use;
  for o in select x.id, order_total(x) as t from orders x where x.id = any(v_ids) order by (x.id <> v_main), x.created_at loop
    v_part := least(v_left, o.t); v_left := v_left - v_part;
    update orders set wallet_used = v_part,
           status = case when v_use >= v_total then 'paid' else 'pending' end,   -- one payment: all dishes paid together
           momo_ref = case when o.id = v_main and v_use < v_total then trim(p_ref) else null end
     where id = o.id;
  end loop;
  return json_build_object('id', v_main, 'code', v_code, 'ids', v_ids, 'total', v_total, 'wallet_used', v_use, 'momo_due', v_total - v_use,
                           'status', (select status from orders where id = v_main), 'order_date', (select order_date from orders where id = v_main));
end $function$;

CREATE OR REPLACE FUNCTION public.admin_weekly_report(p_week_start date)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s settings; w0 date := p_week_start; w1 date := p_week_start + 6; v0 date := p_week_start - 7; v1 date := p_week_start - 1;
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  select * into s from settings where id = 1;
  return (
  with o as (select o.*, p.status as pool_status from orders o join pools p on p.id = o.pool_id where o.order_date between v0 and w1),
  live as (select * from o where status in ('paid', 'collected', 'pending')),
  cur as (select * from live where order_date between w0 and w1),
  prev as (select * from live where order_date between v0 and v1),
  pl as (select p.*, pool_meals(p.id) as meals from pools p where p.order_date between v0 and w1),
  firsts as (select phone, min(order_date) as first_day from orders where status in ('paid', 'collected', 'pending') group by phone),
  head as (
    select wk, sum(qty)::int as meals, count(*) filter (where parent_id is null)::int as orders, count(distinct phone)::int as customers,
           count(distinct phone) filter (where (select first_day from firsts f where f.phone = x.phone) >= x.ws)::int as new_customers
    from (select *, 'cur' as wk, w0 as ws from cur union all select *, 'prev', v0 from prev) x group by wk),
  rep as (
    select wk, round(100.0 * count(*) filter (where n >= 2) / nullif(count(*), 0))::int as repeat_rate
    from (select 'cur' as wk, phone, count(distinct order_date) as n from live where order_date between w0 - 7 and w1 and phone in (select phone from cur) group by phone
          union all select 'prev', phone, count(distinct order_date) from live where order_date between v0 - 7 and v1 and phone in (select phone from prev) group by phone) r group by wk),
  pools_w as (
    select case when order_date >= w0 then 'cur' else 'prev' end as wk, round(avg(meals), 1) as avg_meals,
           count(*) filter (where meals >= kitchen_pool_size(kitchen_id))::int as filled, count(*)::int as pools
    from pl where status <> 'cancelled' and meals > 0 group by 1),
  canc as (select case when order_date >= w0 then 'cur' else 'prev' end as wk, count(*)::int as n from o where status = 'cancelled' group by 1)
  select json_build_object(
    'week_start', w0, 'week_end', w1,
    'headline', (select json_object_agg(h.wk, json_build_object('meals', h.meals, 'orders', h.orders, 'customers', h.customers, 'new_customers', h.new_customers,
                    'repeat_rate', (select repeat_rate from rep where rep.wk = h.wk), 'avg_meals', (select avg_meals from pools_w where pools_w.wk = h.wk),
                    'pools', (select pools from pools_w where pools_w.wk = h.wk), 'filled', (select filled from pools_w where pools_w.wk = h.wk),
                    'cancelled', coalesce((select n from canc where canc.wk = h.wk), 0))) from head h),
    'money', case when is_super() then (select json_build_object(
        'food', round(coalesce(sum((coalesce(quote_price, unit_price) + addons_total) * qty), 0), 2),
        'trip_estimate', round(coalesce((select sum(pool_trip(p2.id)) from pools p2 where p2.order_date between w0 and w1 and p2.status = 'delivered'), 0), 2),
        'trip_paid', round(coalesce((select sum(p2.trip_cost) from pools p2 where p2.order_date between w0 and w1 and p2.status = 'delivered'), 0), 2),
        'commission', round(coalesce((select sum(pool_fee(p2.id)) from pools p2 where p2.order_date between w0 and w1 and p2.status <> 'cancelled'), 0), 2),
        'service_fees', round(coalesce(sum(service_fee * case when fee_per_meal then qty else 1 end), 0), 2),
        'cashback', round(coalesce(sum(case when parent_id is null and status in ('paid', 'collected') and not (parent_id is null and status in ('paid', 'collected') and not cashback_posted and created_at >= coalesce(s.cashback_ledger_from, '-infinity'::timestamptz)) then order_cashback(id) else 0 end), 0), 2),
        'cashback_pending', round(coalesce(sum(case when parent_id is null and status in ('paid', 'collected') and not cashback_posted and created_at >= coalesce(s.cashback_ledger_from, '-infinity'::timestamptz) then order_cashback(id) else 0 end), 0), 2),
        'refunds', round(coalesce((select sum(amount) from wallet_entries where amount > 0 and reason like 'Refund%' and created_at::date between w0 and w1 + 2), 0), 2),
        'momo_refunds', (select count(*) from orders where refund_needed and order_date between w0 and w1),
        'wallets_owed', round(coalesce((select sum(wallet_balance(u)) from (select distinct user_id as u from orders where user_id is not null union select distinct user_id from wallet_entries) us), 0), 2))
      from cur) end,
    'buildings', coalesce((select json_agg(b order by b.meals desc) from (
        select si.name, sum(c.qty)::int as meals, count(distinct c.pool_id)::int as pools,
               round(sum(c.qty)::numeric / nullif(count(distinct c.pool_id), 0), 1) as avg_pool,
               coalesce((select sum(qty) from prev where prev.site_id = si.id), 0)::int as prev_meals
        from cur c join sites si on si.id = c.site_id group by si.id, si.name order by 2 desc limit 15) b), '[]'::json),
    'quiet', coalesce((select json_agg(q) from (
        select si.name, sum(p.qty)::int as prev_meals from prev p join sites si on si.id = p.site_id
        where not exists (select 1 from cur c where c.site_id = p.site_id) group by si.name order by 2 desc) q), '[]'::json),
    'customers', coalesce((select json_agg(c2) from (
        select (array_agg(customer_name order by created_at desc))[1] as name,
               (select si.name from cur c3 join sites si on si.id = c3.site_id where c3.phone = c.phone group by si.name order by count(*) desc limit 1) as building,
               case when is_super() then c.phone end as phone,
               count(*) filter (where parent_id is null)::int as orders, sum(qty)::int as meals
        from cur c group by c.phone order by sum(qty) desc, count(*) desc limit 15) c2), '[]'::json),
    'vendors', coalesce((select json_agg(v order by v.meals desc) from (
        select k.public_name as name, coalesce(sum(c.qty), 0)::int as meals,
               (select count(*) from pl where pl.kitchen_id = k.id and pl.order_date >= w0 and pl.status <> 'cancelled' and pl.meals > 0)::int as pools,
               (select count(*) from pl where pl.kitchen_id = k.id and pl.order_date >= w0 and pl.status = 'cancelled'
                  and exists (select 1 from orders x where x.pool_id = pl.id and x.cancel_reason = 'The seller did not confirm in time'))::int as expired,
               (select round(100.0 * count(*) filter (where pl.delivered_at <= pl.order_date + s.delivery_time + interval '15 minutes') / nullif(count(*) filter (where pl.delivered_at is not null), 0))
                  from pl where pl.kitchen_id = k.id and pl.order_date >= w0)::int as on_time,
               (select count(*) from o where o.kitchen_id = k.id and o.order_date >= w0 and o.cancel_reason like 'The seller can''t%')::int as declined,
               (select count(*) from (select phone from live where live.kitchen_id = k.id and live.order_date between w0 - 28 and w1 group by phone having count(distinct order_date) >= 2) r)::int as repeat_customers,
               cardinality(k.auto_days) > 0 as always_cooking,
               (select round(avg(r.rating), 1) from reviews r where r.kitchen_id = k.id and not r.hidden and r.created_at::date between w0 and w1 + 2) as rating
        from kitchens k left join cur c on c.kitchen_id = k.id where k.active
        group by k.id, k.public_name, k.auto_days having coalesce(sum(c.qty), 0) > 0
           or exists (select 1 from pl where pl.kitchen_id = k.id and pl.order_date >= w0)) v), '[]'::json),
    'riders', coalesce((select json_agg(r) from (
        select rd.name, count(*)::int as deliveries,
               round(100.0 * count(*) filter (where pl.delivered_at <= pl.order_date + s.delivery_time + interval '15 minutes') / nullif(count(*), 0))::int as on_time
        from pl join riders rd on rd.id = pl.rider_id where pl.order_date >= w0 and pl.delivered_at is not null group by rd.name order by 2 desc) r), '[]'::json)
  ));
end $function$;


-- The vendor page shows their pool size and daily limit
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
                                 'fee_ack', k.fee_ack, 'fee_free_ack', k.fee_free_ack, 'fee_rate', s.vendor_fee_rate, 'fee_free', s.vendor_fee_free,
                                 'next_day_confirm_by', s.next_day_confirm_by),
    'menu', coalesce((select json_agg(json_build_object('id', id, 'name', name, 'price', price, 'addons', addons,
                                                        'photo_url', photo_url, 'icon', icon) order by name)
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
    ), '[]'::json));
end $function$;

-- ---------- update 29 ----------
-- ChopPool update 29: a delivered pool's trip cost fills itself in (no typing it by hand)
-- Safe to run more than once.

-- When a pool is marked delivered and nobody has entered a trip cost, use the trip price for that vendor and building
-- (the same base fare + rate per km the app charges). Vendors who deliver with their own runner, and free-delivery
-- pools, owe no rider. A cost you type yourself is never overwritten.
create or replace function pool_trip_on_delivery() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'delivered' and old.status is distinct from 'delivered' and new.trip_cost is null
     and not exists (select 1 from kitchens k where k.id = new.kitchen_id and k.delivery_mode = 'runner')
     and not pool_free(new.id) then
    new.trip_cost := pool_trip(new.id);
  end if;
  return new;
end $$;
drop trigger if exists pool_trip_on_delivery on pools;
create trigger pool_trip_on_delivery before update on pools for each row execute function pool_trip_on_delivery();

-- Pools already delivered without a trip cost: fill them in the same way
update pools pl set trip_cost = pool_trip(pl.id)
 where pl.status = 'delivered' and pl.trip_cost is null
   and not exists (select 1 from kitchens k where k.id = pl.kitchen_id and k.delivery_mode = 'runner')
   and not pool_free(pl.id);


-- ---------- update 30 ----------
-- ChopPool update 30: a lowest trip price (minimum fare), like Bolt and Yango
-- Safe to run more than once.

-- Trips cost base fare + rate per km, never below the lowest trip price and never above the highest.
-- Starts at GHS 10, so nothing changes until you lower the base fare.
alter table settings add column if not exists trip_min numeric not null default 10;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'settings_trip_min_chk') then
    alter table settings add constraint settings_trip_min_chk check (trip_min >= 0);
  end if;
end $$;

create or replace function pool_trip(p uuid) returns numeric language sql stable security definer set search_path = public as $$
  select case
    when pool_free(p) then 0
    when coalesce(k.lat, case when k.added_by_customer then st.lat end) is null or st.lat is null then greatest(s.trip_min, least(s.trip_cost, s.trip_max))
    else greatest(s.trip_min, least(s.trip_max, round(s.base_fare + s.per_km * dist_m(
           coalesce(k.lat, case when k.added_by_customer then st.lat end),
           coalesce(k.lng, case when k.added_by_customer then st.lng end),
           st.lat, st.lng) / 1000 * 1.3)))
  end
  from pools pl join kitchens k on k.id = pl.kitchen_id join sites st on st.id = pl.site_id cross join settings s
  where pl.id = p and s.id = 1;
$$;


-- ChopPool update 31: "Send feedback" from every screen (customers, vendors, riders, team), with up to 3 photos.
-- Photos go to a private bucket that only the team can open. Safe to run more than once.

create table if not exists feedback (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  role text not null check (role in ('customer', 'guest', 'vendor', 'rider', 'team')),
  user_id uuid,
  kitchen_id uuid references kitchens(id) on delete set null,
  rider_id uuid references riders(id) on delete set null,
  name text,
  contact text,
  kind text not null default 'problem' check (kind in ('problem', 'idea', 'other')),
  message text not null check (char_length(message) between 2 and 2000),
  screen text,
  device text,
  app_version text,
  images text[] not null default '{}',
  status text not null default 'new' check (status in ('new', 'seen', 'done')),
  team_note text
);
create index if not exists feedback_created_idx on feedback (created_at desc);
alter table feedback enable row level security;
drop policy if exists "team reads feedback" on feedback;
create policy "team reads feedback" on feedback for select to authenticated using (is_admin());
drop policy if exists "team updates feedback" on feedback;
create policy "team updates feedback" on feedback for update to authenticated using (is_admin()) with check (is_admin());
revoke insert, delete on feedback from anon, authenticated;

-- Everyone sends through this, so the sender is worked out here (a vendor or rider by their link, the team by their sign-in)
create or replace function send_feedback(p_kind text, p_message text, p_screen text default null, p_device text default null, p_version text default null,
  p_images text[] default '{}', p_name text default null, p_contact text default null, p_as text default null, p_token text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_role text; v_kitchen uuid; v_rider uuid; v_user uuid := auth.uid(); v_id uuid; v_img text; v_n int;
begin
  if coalesce(p_kind, '') not in ('problem', 'idea', 'other') then raise exception 'Choose what kind of feedback this is.'; end if;
  if char_length(trim(coalesce(p_message, ''))) < 2 then raise exception 'Tell us a little more.'; end if;
  if char_length(p_message) > 2000 then raise exception 'Keep it under 2,000 characters.'; end if;
  if coalesce(array_length(p_images, 1), 0) > 3 then raise exception 'Add up to 3 photos.'; end if;
  foreach v_img in array coalesce(p_images, '{}') loop
    if v_img !~ '^fb/[0-9a-f-]{36}/[A-Za-z0-9._-]{1,80}$' then raise exception 'Upload the photos from the feedback form.'; end if;
  end loop;
  if p_as = 'vendor' then
    select id into v_kitchen from kitchens where token = p_token and active; if v_kitchen is null then raise exception 'This vendor link is not valid.'; end if; v_role := 'vendor';
  elsif p_as = 'rider' then
    select id into v_rider from riders where token = p_token and active; if v_rider is null then raise exception 'This rider link is not valid.'; end if; v_role := 'rider';
  elsif p_as = 'team' then
    if not is_admin() then raise exception 'Sign in to the team screen first.'; end if; v_role := 'team';
  elsif v_user is not null then v_role := 'customer';
  else v_role := 'guest';
  end if;
  -- Spam guard: 10 an hour per sender, 30 an hour from guests altogether
  select count(*) into v_n from feedback where created_at > now() - interval '1 hour' and (
    (v_kitchen is not null and kitchen_id = v_kitchen) or (v_rider is not null and rider_id = v_rider)
    or (v_role in ('customer', 'team') and user_id = v_user) or (v_role = 'guest' and role = 'guest'));
  if v_n >= (case when v_role = 'guest' then 30 else 10 end) then raise exception 'Thanks, we have your feedback. Try again in a little while.'; end if;
  insert into feedback (role, user_id, kitchen_id, rider_id, name, contact, kind, message, screen, device, app_version, images)
  values (v_role, case when v_role in ('customer', 'team') then v_user end, v_kitchen, v_rider, left(nullif(trim(p_name), ''), 80), left(nullif(trim(p_contact), ''), 120),
    p_kind, trim(p_message), left(p_screen, 80), left(p_device, 200), left(p_version, 40), coalesce(p_images, '{}'))
  returning id into v_id;
  return v_id;
end $$;
revoke all on function send_feedback(text, text, text, text, text, text[], text, text, text, text) from public;
grant execute on function send_feedback(text, text, text, text, text, text[], text, text, text, text) to anon, authenticated;

-- Private bucket: anyone can add a photo under fb/ (max 1.5 MB, images only); only the team can view them
do $$ begin
  if to_regclass('storage.buckets') is not null then
    insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    values ('feedback', 'feedback', false, 1572864, array['image/webp', 'image/jpeg', 'image/png'])
    on conflict (id) do update set public = false, file_size_limit = 1572864, allowed_mime_types = array['image/webp', 'image/jpeg', 'image/png'];
    execute 'drop policy if exists "feedback photos add" on storage.objects';
    execute 'create policy "feedback photos add" on storage.objects for insert to anon, authenticated with check (bucket_id = ''feedback'' and (storage.foldername(name))[1] = ''fb'')';
    execute 'drop policy if exists "feedback photos team" on storage.objects';
    execute 'create policy "feedback photos team" on storage.objects for select to authenticated using (bucket_id = ''feedback'' and public.is_admin())';
  end if;
end $$;

-- ChopPool update 32: extras with the same name (Fish at GHS 15, 20, 30...) are charged one at a time
-- Before this, picking one "Fish" charged every Fish on the list. Safe to run more than once.

CREATE OR REPLACE FUNCTION public.place_order(p_site uuid, p_item uuid, p_qty integer, p_name text, p_phone text, p_ref text, p_addons text[] DEFAULT '{}'::text[], p_note text DEFAULT NULL::text, p_special text DEFAULT NULL::text, p_use_wallet boolean DEFAULT false, p_join uuid DEFAULT NULL::uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  s settings; m menu_items; k kitchens; si sites; pl pools; par orders;
  d date := current_order_date();
  v_load int; v_code text; v_id uuid; v_add jsonb; v_add_total numeric; v_special text; v_pay json;
  v_open boolean; v_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  v_ps int; v_need int;
begin
  perform housekeeping();
  select * into s from settings where id = 1;
  select * into m from menu_items where id = p_item and active;
  if not found then raise exception 'That dish is no longer available.'; end if;
  select * into k from kitchens where id = m.kitchen_id and active;
  if not found then raise exception 'That vendor is not taking orders.'; end if;
  v_ps := kitchen_pool_size(k.id);
  if p_qty is null or p_qty < 1 or p_qty > least(5, v_ps) then raise exception 'Choose between 1 and % meals.', least(5, v_ps); end if;
  -- A tray of several dishes needs one pool with room for all of it
  v_need := greatest(p_qty, coalesce(nullif(current_setting('cp.basket_meals', true), '')::int, 0));

  v_special := nullif(trim(coalesce(p_special, '')), '');
  select coalesce(jsonb_agg(a), '[]'::jsonb), coalesce(sum((a ->> 'price')::numeric), 0)
    into v_add, v_add_total
  from jsonb_array_elements(m.addons) with ordinality x(a, i)
  -- Each extra is picked by name, or by name#price when a dish lists the same name more than once (e.g. Fish at 15, 20, 30);
  -- a bare name that appears more than once counts once (the first), never all of them
  where (a ->> 'name') || '#' || trim_scale(coalesce(nullif(a ->> 'price', '')::numeric, 0))::text = any(coalesce(p_addons, '{}'))
     or (a ->> 'name' = any(coalesce(p_addons, '{}')) and i = (select min(j) from jsonb_array_elements(m.addons) with ordinality y(b, j) where b ->> 'name' = a ->> 'name'));

  perform pg_advisory_xact_lock(hashtext('cp' || k.id::text || d::text));
  select coalesce(sum(qty), 0) into v_load from orders where kitchen_id = k.id and order_date = d and status <> 'cancelled'
     and not (status = 'pending' and pay_issue is not null and pay_issue <> 'short');   -- payments we couldn't find don't hold seats
  if not k.no_daily_limit and v_load + p_qty > k.capacity then raise exception 'This menu is fully booked for today. Try another one.'; end if;

  if p_join is not null then
    -- Another plate for an order already placed: same code and bag, no extra delivery
    select * into par from orders where id = p_join and parent_id is null for update;
    if not found or par.status not in ('pending', 'paid') then raise exception 'That order can''t take another plate. Start a new order instead.'; end if;
    if not ((auth.uid() is not null and par.user_id = auth.uid()) or par.phone = v_phone) then
      raise exception 'Use the phone or account that placed the order.';
    end if;
    if par.kitchen_id <> k.id then raise exception 'Add a dish from the same vendor.'; end if;
    if par.order_date <> d or (now() at time zone 'utc') >= par.order_date + s.cutoff then
      raise exception 'Orders closed at %. You can''t add to this order now.', to_char(s.cutoff, 'HH24:MI');
    end if;
    if v_special is not null then raise exception 'Custom orders can''t be added to an order. Choose from the menu.'; end if;
    select * into pl from pools where id = par.pool_id;
    if pl.status not in ('waiting', 'collecting') then raise exception 'This pool has closed. Start a new order instead.'; end if;
    if pool_meals(pl.id) + p_qty > v_ps then raise exception 'This pool is full. Start a new order for more plates.'; end if;
    insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                        addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status,
                        parent_id, fee_per_meal)
    values (d, pl.id, par.site_id, k.id, m.id, par.user_id, m.name, m.price, p_qty, v_add, v_add_total,
            nullif(trim(coalesce(p_note, '')), ''), null, par.customer_name, par.phone, par.code, 0, s.service_fee, 'pending',
            par.id, true)
    returning id, code into v_id, v_code;
  else
    if (select count(*) from orders where phone = v_phone and parent_id is null and status = 'pending' and created_at > now() - interval '1 day') >= 3 then
      raise exception 'You have 3 orders waiting for their payment to be checked. Wait for those before placing another.';
    end if;
    select * into si from sites where id = p_site and active;
    if not found then raise exception 'That drop point is not active.'; end if;
    if k.site_id is not null and k.site_id <> si.id then raise exception 'That vendor only delivers to another drop point.'; end if;
    if v_special is not null and d = (now() at time zone 'utc')::date and (now() at time zone 'utc')::time >= s.special_cutoff then
      raise exception 'Custom orders close at %. You can still order from the menu.', to_char(s.special_cutoff, 'HH24:MI');
    end if;
    -- While the vendor hasn't confirmed, everyone at the building joins the same waiting pool
    v_open := kitchen_is_open(k.id, d);
    select p.* into pl from pools p
     where p.order_date = d and p.site_id = si.id and p.kitchen_id = k.id
       and p.status = case when v_open then 'collecting' else 'waiting' end
       and pool_meals(p.id) + v_need <= v_ps
     order by p.seq limit 1;
    if not found then
      insert into pools (order_date, site_id, kitchen_id, seq, status)
      values (d, si.id, k.id, coalesce((select max(seq) from pools where order_date = d and site_id = si.id and kitchen_id = k.id and status <> 'cancelled'), 0) + 1,
              case when v_open then 'collecting' else 'waiting' end)
      returning * into pl;
    end if;
    v_code := new_code(si.id, d, pl.id);
    insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                        addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status, fee_per_meal)
    values (d, pl.id, si.id, k.id, m.id, auth.uid(), m.name, m.price, p_qty, v_add, v_add_total,
            nullif(trim(coalesce(p_note, '')), ''), v_special, trim(p_name), v_phone,
            v_code, ceil(fee_for(0, pool_trip(pl.id)) / p_qty * 2) / 2, s.service_fee, case when v_special is null then 'pending' else 'quote_requested' end, true)
    returning id into v_id;
  end if;

  if v_special is null then
    v_pay := settle_payment(v_id, p_ref, p_use_wallet);
  end if;

  return json_build_object('id', v_id, 'code', v_code, 'order_date', d, 'pool_seq', pl.seq, 'pool_status', pl.status,
    'pool_id', pl.id, 'meals', pool_meals(pl.id), 'status', (select status from orders where id = v_id), 'payment', v_pay,
    'parent_id', p_join);
end $function$;

-- ChopPool update 33: extras with a count (2 x Fried eggs on each plate, up to 5), charged price x count.
-- Older orders without a count read as 1. Safe to run more than once.

CREATE OR REPLACE FUNCTION public.place_order(p_site uuid, p_item uuid, p_qty integer, p_name text, p_phone text, p_ref text, p_addons text[] DEFAULT '{}'::text[], p_note text DEFAULT NULL::text, p_special text DEFAULT NULL::text, p_use_wallet boolean DEFAULT false, p_join uuid DEFAULT NULL::uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  s settings; m menu_items; k kitchens; si sites; pl pools; par orders;
  d date := current_order_date();
  v_load int; v_code text; v_id uuid; v_add jsonb; v_add_total numeric; v_special text; v_pay json;
  v_open boolean; v_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  v_ps int; v_need int;
begin
  perform housekeeping();
  select * into s from settings where id = 1;
  select * into m from menu_items where id = p_item and active;
  if not found then raise exception 'That dish is no longer available.'; end if;
  select * into k from kitchens where id = m.kitchen_id and active;
  if not found then raise exception 'That vendor is not taking orders.'; end if;
  v_ps := kitchen_pool_size(k.id);
  if p_qty is null or p_qty < 1 or p_qty > least(5, v_ps) then raise exception 'Choose between 1 and % meals.', least(5, v_ps); end if;
  -- A tray of several dishes needs one pool with room for all of it
  v_need := greatest(p_qty, coalesce(nullif(current_setting('cp.basket_meals', true), '')::int, 0));

  v_special := nullif(trim(coalesce(p_special, '')), '');
  -- Extras: picked by name, or by name#price when a dish lists the same name more than once (Fish at 15, 20, 30).
  -- Sending a pick twice means two of it on each plate (2 eggs), up to 5; each extra is saved with its count.
  select coalesce(jsonb_agg(a || jsonb_build_object('qty', c)), '[]'::jsonb), coalesce(sum(coalesce(nullif(a ->> 'price', '')::numeric, 0) * c), 0)
    into v_add, v_add_total
  from (select a, least(5, (select count(*) from unnest(coalesce(p_addons, '{}')) u(pick)
                  where pick = (a ->> 'name') || '#' || trim_scale(coalesce(nullif(a ->> 'price', '')::numeric, 0))::text
                     or (pick = a ->> 'name' and i = (select min(j) from jsonb_array_elements(m.addons) with ordinality y(b, j) where b ->> 'name' = a ->> 'name')))) as c
        from jsonb_array_elements(m.addons) with ordinality x(a, i)) z
  where c > 0;

  perform pg_advisory_xact_lock(hashtext('cp' || k.id::text || d::text));
  select coalesce(sum(qty), 0) into v_load from orders where kitchen_id = k.id and order_date = d and status <> 'cancelled'
     and not (status = 'pending' and pay_issue is not null and pay_issue <> 'short');   -- payments we couldn't find don't hold seats
  if not k.no_daily_limit and v_load + p_qty > k.capacity then raise exception 'This menu is fully booked for today. Try another one.'; end if;

  if p_join is not null then
    -- Another plate for an order already placed: same code and bag, no extra delivery
    select * into par from orders where id = p_join and parent_id is null for update;
    if not found or par.status not in ('pending', 'paid') then raise exception 'That order can''t take another plate. Start a new order instead.'; end if;
    if not ((auth.uid() is not null and par.user_id = auth.uid()) or par.phone = v_phone) then
      raise exception 'Use the phone or account that placed the order.';
    end if;
    if par.kitchen_id <> k.id then raise exception 'Add a dish from the same vendor.'; end if;
    if par.order_date <> d or (now() at time zone 'utc') >= par.order_date + s.cutoff then
      raise exception 'Orders closed at %. You can''t add to this order now.', to_char(s.cutoff, 'HH24:MI');
    end if;
    if v_special is not null then raise exception 'Custom orders can''t be added to an order. Choose from the menu.'; end if;
    select * into pl from pools where id = par.pool_id;
    if pl.status not in ('waiting', 'collecting') then raise exception 'This pool has closed. Start a new order instead.'; end if;
    if pool_meals(pl.id) + p_qty > v_ps then raise exception 'This pool is full. Start a new order for more plates.'; end if;
    insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                        addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status,
                        parent_id, fee_per_meal)
    values (d, pl.id, par.site_id, k.id, m.id, par.user_id, m.name, m.price, p_qty, v_add, v_add_total,
            nullif(trim(coalesce(p_note, '')), ''), null, par.customer_name, par.phone, par.code, 0, s.service_fee, 'pending',
            par.id, true)
    returning id, code into v_id, v_code;
  else
    if (select count(*) from orders where phone = v_phone and parent_id is null and status = 'pending' and created_at > now() - interval '1 day') >= 3 then
      raise exception 'You have 3 orders waiting for their payment to be checked. Wait for those before placing another.';
    end if;
    select * into si from sites where id = p_site and active;
    if not found then raise exception 'That drop point is not active.'; end if;
    if k.site_id is not null and k.site_id <> si.id then raise exception 'That vendor only delivers to another drop point.'; end if;
    if v_special is not null and d = (now() at time zone 'utc')::date and (now() at time zone 'utc')::time >= s.special_cutoff then
      raise exception 'Custom orders close at %. You can still order from the menu.', to_char(s.special_cutoff, 'HH24:MI');
    end if;
    -- While the vendor hasn't confirmed, everyone at the building joins the same waiting pool
    v_open := kitchen_is_open(k.id, d);
    select p.* into pl from pools p
     where p.order_date = d and p.site_id = si.id and p.kitchen_id = k.id
       and p.status = case when v_open then 'collecting' else 'waiting' end
       and pool_meals(p.id) + v_need <= v_ps
     order by p.seq limit 1;
    if not found then
      insert into pools (order_date, site_id, kitchen_id, seq, status)
      values (d, si.id, k.id, coalesce((select max(seq) from pools where order_date = d and site_id = si.id and kitchen_id = k.id and status <> 'cancelled'), 0) + 1,
              case when v_open then 'collecting' else 'waiting' end)
      returning * into pl;
    end if;
    v_code := new_code(si.id, d, pl.id);
    insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                        addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status, fee_per_meal)
    values (d, pl.id, si.id, k.id, m.id, auth.uid(), m.name, m.price, p_qty, v_add, v_add_total,
            nullif(trim(coalesce(p_note, '')), ''), v_special, trim(p_name), v_phone,
            v_code, ceil(fee_for(0, pool_trip(pl.id)) / p_qty * 2) / 2, s.service_fee, case when v_special is null then 'pending' else 'quote_requested' end, true)
    returning id into v_id;
  end if;

  if v_special is null then
    v_pay := settle_payment(v_id, p_ref, p_use_wallet);
  end if;

  return json_build_object('id', v_id, 'code', v_code, 'order_date', d, 'pool_seq', pl.seq, 'pool_status', pl.status,
    'pool_id', pl.id, 'meals', pool_meals(pl.id), 'status', (select status from orders where id = v_id), 'payment', v_pay,
    'parent_id', p_join);
end $function$;

-- ChopPool update 34: tester agreement. Customers, vendors and riders accept it once before using the app;
-- each acceptance is kept (who, when, which version). The owner can switch it off at launch. Safe to run more than once.

alter table settings add column if not exists tester_terms_on boolean not null default true;
alter table settings add column if not exists tester_terms_version int not null default 1;

create table if not exists tester_acceptances (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  role text not null check (role in ('customer', 'vendor', 'rider')),
  user_id uuid,
  kitchen_id uuid references kitchens(id) on delete cascade,
  rider_id uuid references riders(id) on delete cascade,
  email text,
  name text,
  version int not null,
  device text
);
create unique index if not exists tester_acc_user_v on tester_acceptances (user_id, version) where user_id is not null;
create unique index if not exists tester_acc_kitchen_v on tester_acceptances (kitchen_id, version) where kitchen_id is not null;
create unique index if not exists tester_acc_rider_v on tester_acceptances (rider_id, version) where rider_id is not null;
alter table tester_acceptances enable row level security;
drop policy if exists "team reads acceptances" on tester_acceptances;
create policy "team reads acceptances" on tester_acceptances for select to authenticated using (is_admin());
revoke insert, update, delete on tester_acceptances from anon, authenticated;

-- Has this person (signed-in customer, or vendor/rider by their link) accepted the current version? null = nothing to accept
create or replace function tester_terms_due(p_as text default null, p_token text default null) returns int
language plpgsql stable security definer set search_path = public as $$
declare s settings; v_k uuid; v_r uuid;
begin
  select * into s from settings where id = 1;
  if not s.tester_terms_on then return null; end if;
  if p_as = 'vendor' then select id into v_k from kitchens where token = p_token and active; if v_k is null then return null; end if;
    return case when exists (select 1 from tester_acceptances where kitchen_id = v_k and version = s.tester_terms_version) then null else s.tester_terms_version end;
  elsif p_as = 'rider' then select id into v_r from riders where token = p_token and active; if v_r is null then return null; end if;
    return case when exists (select 1 from tester_acceptances where rider_id = v_r and version = s.tester_terms_version) then null else s.tester_terms_version end;
  elsif auth.uid() is not null then
    return case when exists (select 1 from tester_acceptances where user_id = auth.uid() and version = s.tester_terms_version) then null else s.tester_terms_version end;
  end if;
  return null;
end $$;

create or replace function accept_tester_terms(p_version int, p_as text default null, p_token text default null, p_name text default null, p_device text default null) returns boolean
language plpgsql security definer set search_path = public as $$
declare s settings; v_k kitchens; v_r riders;
begin
  select * into s from settings where id = 1;
  if p_version is distinct from s.tester_terms_version then raise exception 'The agreement was just updated. Please read it again.'; end if;
  if p_as = 'vendor' then
    select * into v_k from kitchens where token = p_token and active; if not found then raise exception 'This vendor link is not valid.'; end if;
    insert into tester_acceptances (role, kitchen_id, name, version, device) values ('vendor', v_k.id, coalesce(nullif(trim(p_name), ''), v_k.public_name), p_version, left(p_device, 200)) on conflict do nothing;
  elsif p_as = 'rider' then
    select * into v_r from riders where token = p_token and active; if not found then raise exception 'This rider link is not valid.'; end if;
    insert into tester_acceptances (role, rider_id, name, version, device) values ('rider', v_r.id, coalesce(nullif(trim(p_name), ''), v_r.name), p_version, left(p_device, 200)) on conflict do nothing;
  else
    if auth.uid() is null then raise exception 'Sign in first.'; end if;
    insert into tester_acceptances (role, user_id, email, name, version, device)
    values ('customer', auth.uid(), lower(auth.jwt() ->> 'email'), left(nullif(trim(p_name), ''), 80), p_version, left(p_device, 200)) on conflict do nothing;
  end if;
  return true;
end $$;
revoke all on function tester_terms_due(text, text) from public;
revoke all on function accept_tester_terms(int, text, text, text, text) from public;
grant execute on function tester_terms_due(text, text) to anon, authenticated;
grant execute on function accept_tester_terms(int, text, text, text, text) to anon, authenticated;

-- ChopPool update 35: every alert is saved on the server, so the bell shows the same list on every phone
-- (app or browser), including alerts that never popped up. Only the last 7 days are kept. Safe to run more than once.

create table if not exists notifications (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  user_id uuid,                                                   -- a customer with an account
  order_id uuid,                                                  -- a customer without one (their order)
  kitchen_id uuid references kitchens(id) on delete cascade,
  rider_id uuid references riders(id) on delete cascade,
  title text not null,
  body text,
  url text,
  tag text,
  type text,
  read_at timestamptz
);
create index if not exists notifications_user_idx on notifications (user_id, created_at desc) where user_id is not null;
create index if not exists notifications_order_idx on notifications (order_id) where order_id is not null;
create index if not exists notifications_kitchen_idx on notifications (kitchen_id, created_at desc) where kitchen_id is not null;
create index if not exists notifications_rider_idx on notifications (rider_id, created_at desc) where rider_id is not null;
create index if not exists notifications_created_idx on notifications (created_at);
alter table notifications enable row level security;   -- no policies: only the notify function (service key) writes; people read through the functions below
revoke all on notifications from anon, authenticated;

-- Your alerts from the last 7 days: a signed-in customer (plus orders placed on this phone), or a vendor/rider by their link
create or replace function my_notifications(p_order_ids uuid[] default '{}', p_as text default null, p_token text default null)
returns setof notifications language plpgsql stable security definer set search_path = public as $$
declare v_k uuid; v_r uuid;
begin
  if p_as = 'vendor' then select id into v_k from kitchens where token = p_token and active; if v_k is null then return; end if;
    return query select * from notifications where kitchen_id = v_k and created_at > now() - interval '7 days' order by created_at desc limit 100;
  elsif p_as = 'rider' then select id into v_r from riders where token = p_token and active; if v_r is null then return; end if;
    return query select * from notifications where rider_id = v_r and created_at > now() - interval '7 days' order by created_at desc limit 100;
  else
    return query select * from notifications where created_at > now() - interval '7 days'
      and ((auth.uid() is not null and user_id = auth.uid()) or order_id = any(coalesce(p_order_ids, '{}'))) order by created_at desc limit 100;
  end if;
end $$;

create or replace function read_notifications(p_order_ids uuid[] default '{}', p_as text default null, p_token text default null)
returns int language plpgsql security definer set search_path = public as $$
declare v_k uuid; v_r uuid; n int;
begin
  if p_as = 'vendor' then select id into v_k from kitchens where token = p_token and active;
    update notifications set read_at = now() where kitchen_id = v_k and read_at is null and created_at > now() - interval '7 days';
  elsif p_as = 'rider' then select id into v_r from riders where token = p_token and active;
    update notifications set read_at = now() where rider_id = v_r and read_at is null and created_at > now() - interval '7 days';
  else
    update notifications set read_at = now() where read_at is null and created_at > now() - interval '7 days'
      and ((auth.uid() is not null and user_id = auth.uid()) or order_id = any(coalesce(p_order_ids, '{}')));
  end if;
  get diagnostics n = row_count; return n;
end $$;

-- Daily clean-up (called by the notify function once a day)
create or replace function prune_notifications() returns int language plpgsql security definer set search_path = public as $$
declare n int; begin delete from notifications where created_at < now() - interval '7 days'; get diagnostics n = row_count; return n; end $$;

revoke all on function my_notifications(uuid[], text, text) from public;
revoke all on function read_notifications(uuid[], text, text) from public;
revoke all on function prune_notifications() from public, anon, authenticated;
grant execute on function my_notifications(uuid[], text, text) to anon, authenticated;
grant execute on function read_notifications(uuid[], text, text) to anon, authenticated;

-- ChopPool update 36: the team can correct an extra's name on open orders (the vendor sees the new name).
-- Prices, counts and totals on those orders never change. Safe to run more than once.

create or replace function admin_rename_addons(p_item uuid, p_renames jsonb) returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; c int;
begin
  if not is_admin() then raise exception 'Only the ChopPool team can do this.'; end if;
  for r in select * from jsonb_to_recordset(coalesce(p_renames, '[]'::jsonb)) as x("from" text, "to" text, price numeric) loop
    if char_length(trim(coalesce(r."to", ''))) < 2 or char_length(r."to") > 80 then raise exception 'Each extra needs a name.'; end if;
    if r."from" is null or r."from" = r."to" then continue; end if;
    update orders o set addons = (
        select jsonb_agg(case when e ->> 'name' = r."from" and coalesce(nullif(e ->> 'price', '')::numeric, 0) = coalesce(r.price, 0)
                              then jsonb_set(e, '{name}', to_jsonb(trim(r."to"))) else e end order by i)
        from jsonb_array_elements(o.addons) with ordinality t(e, i))
    where o.item_id = p_item and o.order_date >= (now() at time zone 'utc')::date and o.status not in ('cancelled', 'collected')
      and exists (select 1 from jsonb_array_elements(o.addons) e where e ->> 'name' = r."from" and coalesce(nullif(e ->> 'price', '')::numeric, 0) = coalesce(r.price, 0));
    get diagnostics c = row_count; n := n + c;
  end loop;
  return n;
end $$;
revoke all on function admin_rename_addons(uuid, jsonb) from public, anon;
grant execute on function admin_rename_addons(uuid, jsonb) to authenticated;

-- ChopPool update 37: mobile money payments (and refunds sent back to mobile money) listed in the customer's Activity.
-- Read-only; safe to run more than once.

-- One line per order code: what was paid by mobile money, and any refund sent back to mobile money. Last 6 months.
create or replace function my_payments()
returns table (at timestamptz, order_date date, code text, items text, paid numeric, refunded numeric, refunded_at timestamptz)
language sql stable security definer set search_path = public as $$
  with mine as (
    select o.*, greatest(order_total(o) - coalesce(o.wallet_used, 0) - coalesce(o.carried_amount, 0), 0) as momo
    from orders o
    where auth.uid() is not null and o.user_id = auth.uid() and o.created_at > now() - interval '180 days'
      and (o.status in ('paid', 'collected')
           or (o.status = 'cancelled' and (o.refund_needed or o.refunded_at is not null
               or exists (select 1 from wallet_entries w where w.order_id = o.id and w.amount > 0 and (w.reason like 'Refund%' or w.reason like 'Money back%')))))
  )
  select min(created_at), order_date, code,
         string_agg(qty || ' × ' || item_name, ', ' order by created_at),
         round(sum(momo), 2),
         round(sum(coalesce(refund_amount, 0)) filter (where refunded_at is not null), 2),
         max(refunded_at)
  from mine group by order_date, code having sum(momo) > 0
  order by 1 desc limit 200;
$$;
revoke all on function my_payments() from public, anon;
grant execute on function my_payments() to authenticated;

-- ChopPool update 38: owner's daily money report for any period (one row per day, totals, what each vendor and rider earned).
-- Read-only; same rules as the dashboard. Safe to run more than once.

create or replace function admin_money_days(p_from date, p_to date) returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_super() then raise exception 'Only the owner can see the money report.'; end if;
  if p_to < p_from then raise exception 'The end date is before the start date.'; end if;
  if p_to - p_from > 370 then raise exception 'Pick a period of a year or less.'; end if;
  return json_build_object(
    'days', coalesce((select json_agg(d order by d.day) from (
      with paid as (select o.* from orders o where o.order_date between p_from and p_to and o.status in ('paid', 'collected')),
      pl as (select p.*, (select sum(qty) from paid where paid.pool_id = p.id) as meals,
                    (exists (select 1 from kitchens k where k.id = p.kitchen_id and k.delivery_mode = 'runner') or pool_free(p.id)) as no_trip
               from pools p where p.order_date between p_from and p_to and p.status <> 'cancelled' and exists (select 1 from paid where paid.pool_id = p.id)),
      days as (select generate_series(p_from, p_to, interval '1 day')::date as day)
      select dd.day,
        (select count(distinct code) from paid where order_date = dd.day) as orders,
        coalesce((select sum(qty) from paid where order_date = dd.day), 0) as meals,
        round(coalesce((select sum(order_total(paid)) from paid where order_date = dd.day), 0), 2) as received,
        round(coalesce((select sum(wallet_used) from paid where order_date = dd.day), 0), 2) as wallet_used,
        round(coalesce((select sum((coalesce(quote_price, unit_price) + addons_total) * qty) from paid where order_date = dd.day), 0), 2) as food,
        round(coalesce((select sum(pool_fee(pl.id)) from pl where order_date = dd.day), 0), 2) as vendor_fee,
        round(coalesce((select sum(service_fee * case when fee_per_meal then qty else 1 end) from paid where order_date = dd.day), 0), 2) as service,
        round(coalesce((select sum(max_fee * qty) from paid where order_date = dd.day), 0), 2) as delivery_in,
        round(coalesce((select sum(coalesce(trip_cost, pool_trip(pl.id))) from pl where order_date = dd.day and not no_trip and rider_id is not null), 0), 2) as trips_riders,
        round(coalesce((select sum(coalesce(trip_cost, pool_trip(pl.id))) from pl where order_date = dd.day and not no_trip and rider_id is null), 0), 2) as trips_apps,
        (select count(*) from pl where order_date = dd.day and not no_trip and trip_cost is null) as trips_estimated,
        round(coalesce((select sum(w.amount) from wallet_entries w join orders o on o.id = w.order_id where o.order_date = dd.day and w.reason like 'Delivery cashback%'), 0), 2) as cashback,
        round(coalesce((select sum(w.amount) from wallet_entries w join orders o on o.id = w.order_id where o.order_date = dd.day and w.amount > 0 and (w.reason like 'Refund%' or w.reason like 'Money back%')), 0)
            + coalesce((select sum(refund_amount) from orders where order_date = dd.day and refunded_at is not null), 0), 2) as refunds,
        round(coalesce((select sum(amount) from payouts where payee_type = 'seller' and (created_at at time zone 'utc')::date = dd.day), 0), 2) as paid_vendors,
        round(coalesce((select sum(amount) from payouts where payee_type = 'rider' and (created_at at time zone 'utc')::date = dd.day), 0), 2) as paid_riders
      from days dd) d where d.orders > 0 or d.paid_vendors > 0 or d.paid_riders > 0 or d.refunds > 0), '[]'::json),
    'vendors', coalesce((select json_agg(x order by x.food desc) from (
      select k.id, k.name, round(sum(f.food), 2) as food, round(sum(f.fee), 2) as fee, round(sum(f.food - f.fee), 2) as earned,
             round(coalesce((select sum(amount) from payouts py where py.kitchen_id = k.id and py.payee_type = 'seller' and (py.created_at at time zone 'utc')::date between p_from and p_to), 0), 2) as paid
        from kitchens k join (select p.kitchen_id, pool_fee(p.id) as fee,
               (select coalesce(sum((coalesce(quote_price, unit_price) + addons_total) * qty), 0) from orders o where o.pool_id = p.id and o.status in ('paid', 'collected')) as food
             from pools p where p.order_date between p_from and p_to and p.status <> 'cancelled') f on f.kitchen_id = k.id
       group by k.id having sum(f.food) > 0) x), '[]'::json),
    'riders', coalesce((select json_agg(x order by x.trips desc) from (
      select r.id, r.name, count(p.id) as deliveries, round(sum(coalesce(p.trip_cost, pool_trip(p.id))), 2) as trips,
             round(coalesce((select sum(amount) from payouts py where py.rider_id = r.id and py.payee_type = 'rider' and (py.created_at at time zone 'utc')::date between p_from and p_to), 0), 2) as paid
        from riders r join pools p on p.rider_id = r.id and p.order_date between p_from and p_to and p.status = 'delivered'
       group by r.id) x), '[]'::json));
end $$;
revoke all on function admin_money_days(date, date) from public, anon;
grant execute on function admin_money_days(date, date) to authenticated;

-- ChopPool update 39: a quick check for the team that the bell history is being saved (Settings > Alerts check). Read-only.

create or replace function bell_status() returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  return json_build_object('last_at', (select max(created_at) from notifications),
                           'today', (select count(*) from notifications where created_at > now() - interval '24 hours'));
end $$;
revoke all on function bell_status() from public, anon;
grant execute on function bell_status() to authenticated;

-- ChopPool update 40: each pool keeps the trip price from when its orders closed, so changing delivery pricing later
-- never changes past days on the dashboard or in reports. A trip cost entered later (the real ride) still replaces it. Safe to run more than once.

alter table pools add column if not exists trip_price numeric;

-- What the pool's customers were charged for the full trip (the price at the time they ordered)
create or replace function pool_trip_charged(p uuid) returns numeric language sql stable security definer set search_path = public as $$
  select max(max_fee * qty) from orders where pool_id = p and max_fee > 0 and status <> 'cancelled' and parent_id is null;
$$;

-- When a pool's orders close (it leaves "waiting"/"collecting"), keep its trip price
create or replace function pool_keep_trip_price() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.trip_price is null and new.status not in ('waiting', 'collecting') and old.status in ('waiting', 'collecting') then
    new.trip_price := case when exists (select 1 from kitchens k where k.id = new.kitchen_id and k.delivery_mode = 'runner') or pool_free(new.id) then 0
                           else coalesce(pool_trip_charged(new.id), pool_trip(new.id)) end;
  end if;
  return new;
end $$;
drop trigger if exists pool_keep_trip_price on pools;
create trigger pool_keep_trip_price before update on pools for each row execute function pool_keep_trip_price();

-- On delivery the automatic trip cost now uses the kept price, not today's pricing
create or replace function pool_trip_on_delivery() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'delivered' and old.status is distinct from 'delivered' and new.trip_cost is null
     and not exists (select 1 from kitchens k where k.id = new.kitchen_id and k.delivery_mode = 'runner')
     and not pool_free(new.id) then
    new.trip_cost := coalesce(new.trip_price, pool_trip_charged(new.id), pool_trip(new.id));
  end if;
  return new;
end $$;

-- Past and closed pools: keep the price their customers were charged
update pools p set trip_price = case when exists (select 1 from kitchens k where k.id = p.kitchen_id and k.delivery_mode = 'runner') or pool_free(p.id) then 0
                                     else coalesce(pool_trip_charged(p.id), pool_trip(p.id)) end
 where p.trip_price is null and (p.order_date < (now() at time zone 'utc')::date or p.status not in ('waiting', 'collecting'));

-- Daily money report: kept trip price before today's pricing
create or replace function admin_money_days(p_from date, p_to date) returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_super() then raise exception 'Only the owner can see the money report.'; end if;
  if p_to < p_from then raise exception 'The end date is before the start date.'; end if;
  if p_to - p_from > 370 then raise exception 'Pick a period of a year or less.'; end if;
  return json_build_object(
    'days', coalesce((select json_agg(d order by d.day) from (
      with paid as (select o.* from orders o where o.order_date between p_from and p_to and o.status in ('paid', 'collected')),
      pl as (select p.*, (select sum(qty) from paid where paid.pool_id = p.id) as meals,
                    (exists (select 1 from kitchens k where k.id = p.kitchen_id and k.delivery_mode = 'runner') or pool_free(p.id)) as no_trip
               from pools p where p.order_date between p_from and p_to and p.status <> 'cancelled' and exists (select 1 from paid where paid.pool_id = p.id)),
      days as (select generate_series(p_from, p_to, interval '1 day')::date as day)
      select dd.day,
        (select count(distinct code) from paid where order_date = dd.day) as orders,
        coalesce((select sum(qty) from paid where order_date = dd.day), 0) as meals,
        round(coalesce((select sum(order_total(paid)) from paid where order_date = dd.day), 0), 2) as received,
        round(coalesce((select sum(wallet_used) from paid where order_date = dd.day), 0), 2) as wallet_used,
        round(coalesce((select sum((coalesce(quote_price, unit_price) + addons_total) * qty) from paid where order_date = dd.day), 0), 2) as food,
        round(coalesce((select sum(pool_fee(pl.id)) from pl where order_date = dd.day), 0), 2) as vendor_fee,
        round(coalesce((select sum(service_fee * case when fee_per_meal then qty else 1 end) from paid where order_date = dd.day), 0), 2) as service,
        round(coalesce((select sum(max_fee * qty) from paid where order_date = dd.day), 0), 2) as delivery_in,
        round(coalesce((select sum(coalesce(trip_cost, trip_price, pool_trip(pl.id))) from pl where order_date = dd.day and not no_trip and rider_id is not null), 0), 2) as trips_riders,
        round(coalesce((select sum(coalesce(trip_cost, trip_price, pool_trip(pl.id))) from pl where order_date = dd.day and not no_trip and rider_id is null), 0), 2) as trips_apps,
        (select count(*) from pl where order_date = dd.day and not no_trip and trip_cost is null and trip_price is null) as trips_estimated,
        round(coalesce((select sum(w.amount) from wallet_entries w join orders o on o.id = w.order_id where o.order_date = dd.day and w.reason like 'Delivery cashback%'), 0), 2) as cashback,
        round(coalesce((select sum(w.amount) from wallet_entries w join orders o on o.id = w.order_id where o.order_date = dd.day and w.amount > 0 and (w.reason like 'Refund%' or w.reason like 'Money back%')), 0)
            + coalesce((select sum(refund_amount) from orders where order_date = dd.day and refunded_at is not null), 0), 2) as refunds,
        round(coalesce((select sum(amount) from payouts where payee_type = 'seller' and (created_at at time zone 'utc')::date = dd.day), 0), 2) as paid_vendors,
        round(coalesce((select sum(amount) from payouts where payee_type = 'rider' and (created_at at time zone 'utc')::date = dd.day), 0), 2) as paid_riders
      from days dd) d where d.orders > 0 or d.paid_vendors > 0 or d.paid_riders > 0 or d.refunds > 0), '[]'::json),
    'vendors', coalesce((select json_agg(x order by x.food desc) from (
      select k.id, k.name, round(sum(f.food), 2) as food, round(sum(f.fee), 2) as fee, round(sum(f.food - f.fee), 2) as earned,
             round(coalesce((select sum(amount) from payouts py where py.kitchen_id = k.id and py.payee_type = 'seller' and (py.created_at at time zone 'utc')::date between p_from and p_to), 0), 2) as paid
        from kitchens k join (select p.kitchen_id, pool_fee(p.id) as fee,
               (select coalesce(sum((coalesce(quote_price, unit_price) + addons_total) * qty), 0) from orders o where o.pool_id = p.id and o.status in ('paid', 'collected')) as food
             from pools p where p.order_date between p_from and p_to and p.status <> 'cancelled') f on f.kitchen_id = k.id
       group by k.id having sum(f.food) > 0) x), '[]'::json),
    'riders', coalesce((select json_agg(x order by x.trips desc) from (
      select r.id, r.name, count(p.id) as deliveries, round(sum(coalesce(p.trip_cost, p.trip_price, pool_trip(p.id))), 2) as trips,
             round(coalesce((select sum(amount) from payouts py where py.rider_id = r.id and py.payee_type = 'rider' and (py.created_at at time zone 'utc')::date between p_from and p_to), 0), 2) as paid
        from riders r join pools p on p.rider_id = r.id and p.order_date between p_from and p_to and p.status = 'delivered'
       group by r.id) x), '[]'::json));
end $$;
revoke all on function admin_money_days(date, date) from public, anon;
grant execute on function admin_money_days(date, date) to authenticated;

-- ChopPool update 41: extras can be switched off; vendors edit their own menu with price increases approved by the owner;
-- past orders for the last 3 months; a daily lunch reminder time. Safe to run more than once.

alter table settings add column if not exists reminder_time time not null default '09:00';

-- Price increases and new paid items from vendors wait for the owner
create table if not exists price_requests (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  kitchen_id uuid not null references kitchens(id) on delete cascade,
  item_id uuid references menu_items(id) on delete cascade,
  kind text not null check (kind in ('dish', 'extra', 'new_extra', 'new_dish')),
  name text not null,
  old_price numeric,
  new_price numeric not null,
  status text not null default 'pending' check (status in ('pending', 'approved', 'declined', 'replaced')),
  note text,
  decided_at timestamptz,
  decided_by text
);
create index if not exists price_requests_kitchen_idx on price_requests (kitchen_id, created_at desc);
alter table price_requests enable row level security;
drop policy if exists "team reads price requests" on price_requests;
create policy "team reads price requests" on price_requests for select to authenticated using (is_admin());
revoke insert, update, delete on price_requests from anon, authenticated;

-- One pending request per thing: a newer one replaces the older
create or replace function price_request_add(p_k uuid, p_item uuid, p_kind text, p_name text, p_old numeric, p_new numeric) returns void
language plpgsql security definer set search_path = public as $$
begin
  update price_requests set status = 'replaced', decided_at = now() where kitchen_id = p_k and status = 'pending'
    and coalesce(item_id, '00000000-0000-0000-0000-000000000000') = coalesce(p_item, '00000000-0000-0000-0000-000000000000')
    and kind = p_kind and (p_kind in ('dish', 'new_dish') or (name = p_name and coalesce(old_price, -1) = coalesce(p_old, -1)));
  insert into price_requests (kitchen_id, item_id, kind, name, old_price, new_price) values (p_k, p_item, p_kind, p_name, p_old, p_new);
end $$;
revoke all on function price_request_add(uuid, uuid, text, text, numeric, numeric) from public, anon, authenticated;

-- Vendors save their menu (every vendor now, not only those added by customers).
-- Lower prices, names, order, on/off apply at once; a higher price keeps the old one until approved; new paid extras/dishes stay hidden until approved.
-- Each extra may carry orig_name/orig_price (what it was when the editor opened); they only count if that extra really exists.
create or replace function vendor_set_menu(p_token text, p_items jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare k kitchens; it jsonb; o menu_items; a jsonb; v_add jsonb; v_new jsonb; v_price numeric; v_orig jsonb; v_id uuid; v_name text; n_new int;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  for it in select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) loop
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
        v_new := jsonb_build_object('name', left(trim(a ->> 'name'), 40), 'price', greatest(0, coalesce(nullif(a ->> 'price', '')::numeric, 0)));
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
    if o.id is not null then
      if exists (select 1 from price_requests where item_id = o.id and kind = 'new_dish' and status = 'pending') then
        -- a new dish still waiting: it stays hidden; its request follows the vendor's latest name and price
        update price_requests set name = coalesce(nullif(v_name, ''), name), new_price = case when v_price > 0 then v_price else new_price end
         where item_id = o.id and kind = 'new_dish' and status = 'pending';
        update menu_items set name = coalesce(nullif(v_name, ''), name), price = case when v_price > 0 then v_price else price end,
          addons = coalesce((select jsonb_agg(e - 'pending') from jsonb_array_elements(v_add) e), addons), active = false where id = o.id;
        continue;
      end if;
      if v_price > o.price then perform price_request_add(k.id, o.id, 'dish', coalesce(nullif(v_name, ''), o.name), o.price, v_price); v_price := o.price; end if;
      update menu_items set name = coalesce(nullif(v_name, ''), name), price = case when v_price > 0 then v_price else price end,
        addons = coalesce(v_add, addons), active = coalesce((it ->> 'active')::boolean, true)
      where id = o.id;
    elsif char_length(v_name) >= 2 and v_price > 0 then
      -- a new dish waits (hidden) for the owner; its new paid extras are approved with it
      insert into menu_items (kitchen_id, name, price, addons, active) values (k.id, v_name, v_price,
        coalesce((select jsonb_agg(e - 'pending') from jsonb_array_elements(coalesce(v_add, '[]'::jsonb)) e), '[]'::jsonb), false)
      returning id into v_id;
      perform price_request_add(k.id, v_id, 'new_dish', v_name, null, v_price);
    end if;
  end loop;
end $$;

-- What the vendor sees about their requests (last 30 days)
create or replace function vendor_price_requests(p_token text) returns setof price_requests
language sql stable security definer set search_path = public as $$
  select r.* from price_requests r join kitchens k on k.id = r.kitchen_id
   where k.token = p_token and k.active and r.status <> 'replaced' and r.created_at > now() - interval '30 days'
   order by r.created_at desc limit 50;
$$;

-- The owner approves or declines; the vendor's bell gets the outcome
create or replace function admin_price_decide(p_id uuid, p_ok boolean, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare r price_requests; m menu_items;
begin
  if not is_super() then raise exception 'Only the owner can approve price changes.'; end if;
  select * into r from price_requests where id = p_id for update;
  if not found or r.status <> 'pending' then raise exception 'This request was already handled.'; end if;
  select * into m from menu_items where id = r.item_id;
  if p_ok then
    if r.kind = 'dish' and m.id is not null then update menu_items set price = r.new_price where id = m.id;
    elsif r.kind = 'new_dish' and m.id is not null then update menu_items set active = true where id = m.id;
    elsif r.kind in ('extra', 'new_extra') and m.id is not null then
      update menu_items set addons = (select coalesce(jsonb_agg(case when e ->> 'name' = r.name and (
            (r.kind = 'extra' and coalesce(nullif(e ->> 'price', '')::numeric, 0) = r.old_price and not coalesce((e ->> 'pending')::boolean, false))
         or (r.kind = 'new_extra' and coalesce((e ->> 'pending')::boolean, false)))
        then (e - 'pending') || jsonb_build_object('price', r.new_price) else e end order by i), '[]'::jsonb)
        from jsonb_array_elements(m.addons) with ordinality t(e, i)) where id = m.id;
    end if;
  else
    if r.kind = 'new_extra' and m.id is not null then
      update menu_items set addons = (select coalesce(jsonb_agg(e order by i), '[]'::jsonb) from jsonb_array_elements(m.addons) with ordinality t(e, i)
        where not (e ->> 'name' = r.name and coalesce((e ->> 'pending')::boolean, false))) where id = m.id;
    end if;
  end if;
  update price_requests set status = case when p_ok then 'approved' else 'declined' end, note = nullif(trim(p_note), ''), decided_at = now(), decided_by = lower(auth.jwt() ->> 'email') where id = p_id;
  if to_regclass('public.notifications') is not null then
    insert into notifications (kitchen_id, title, body, type) values (r.kitchen_id,
      case when p_ok then 'Price change approved' else 'Price change declined' end,
      r.name || case when r.kind in ('new_dish', 'new_extra') then ' at GHS ' || trim_scale(r.new_price) else ': GHS ' || trim_scale(r.old_price) || ' → ' || trim_scale(r.new_price) end
        || case when p_note is not null and trim(p_note) <> '' then '. ' || trim(p_note) else '' end, 'price');
  end if;
end $$;
revoke all on function vendor_price_requests(text) from public;
grant execute on function vendor_price_requests(text) to anon, authenticated;
revoke all on function admin_price_decide(uuid, boolean, text) from public, anon;
grant execute on function admin_price_decide(uuid, boolean, text) to authenticated;

-- Past orders: your account's orders from the last 3 months, newest first, a page at a time
CREATE OR REPLACE FUNCTION public.my_order_history(p_before timestamp with time zone DEFAULT NULL::timestamp with time zone, p_limit integer DEFAULT 20)
 RETURNS TABLE(id uuid, order_date date, code text, status text, qty integer, item_name text, site_id uuid, kitchen_id uuid, pool_seq integer, pool_status text, special_request text, quote_price numeric, amount_due numeric, cancel_reason text, unit_price numeric, addons jsonb, addons_total numeric, max_fee numeric, service_fee numeric, wallet_used numeric, saving numeric, has_account boolean, refund_needed boolean, parent_id uuid, fee_per_meal boolean, item_id uuid, pool_id uuid, created_at timestamp with time zone, refund_due numeric, my_rating integer, my_photo text, pay_issue text, amount_received numeric, momo_ref text, wait_until timestamp with time zone, vendor_delivers boolean, received_at timestamp with time zone, problem text, problem_resolved boolean, quote_pay_by timestamp with time zone, carried_amount numeric, collected_at timestamp with time zone, cashback_posted boolean, solo_choice text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select o.id, o.order_date, o.code, o.status, o.qty, o.item_name, o.site_id, o.kitchen_id, p.seq, p.status,
         o.special_request, o.quote_price,
         order_total(o) - o.wallet_used - coalesce(o.carried_amount, 0),
         o.cancel_reason, o.unit_price, o.addons, o.addons_total, o.max_fee, o.service_fee, o.wallet_used,
         case when o.status in ('pending', 'paid', 'collected') and p.status <> 'cancelled' then order_cashback(o.id) else 0 end,
         o.user_id is not null, o.refund_needed, o.parent_id, o.fee_per_meal, o.item_id, o.pool_id, o.created_at, o.refund_due,
         r.rating, r.photo_url, o.pay_issue, o.amount_received, o.momo_ref,
         case when p.status = 'waiting' then wait_deadline(p.created_at, p.order_date) end, pool_free(p.id),
         o.received_at, o.problem, o.problem_resolved_at is not null, o.quote_pay_by, coalesce(o.carried_amount, 0), o.collected_at, o.cashback_posted, o.solo_choice
  from orders o join pools p on p.id = o.pool_id left join reviews r on r.order_id = o.id
  where auth.uid() is not null and o.user_id = auth.uid()
    and o.order_date >= (now() at time zone 'utc')::date - 92
    and (p_before is null or o.created_at < p_before)
  order by o.created_at desc
  limit least(greatest(coalesce(p_limit, 20), 1), 100);
$function$;
revoke all on function my_order_history(timestamptz, integer) from public, anon;
grant execute on function my_order_history(timestamptz, integer) to authenticated;

-- Ordering: refuse extras that are switched off or waiting for approval
CREATE OR REPLACE FUNCTION public.place_order(p_site uuid, p_item uuid, p_qty integer, p_name text, p_phone text, p_ref text, p_addons text[] DEFAULT '{}'::text[], p_note text DEFAULT NULL::text, p_special text DEFAULT NULL::text, p_use_wallet boolean DEFAULT false, p_join uuid DEFAULT NULL::uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  s settings; m menu_items; k kitchens; si sites; pl pools; par orders;
  d date := current_order_date();
  v_load int; v_code text; v_id uuid; v_add jsonb; v_add_total numeric; v_special text; v_pay json;
  v_open boolean; v_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  v_ps int; v_need int;
begin
  perform housekeeping();
  select * into s from settings where id = 1;
  select * into m from menu_items where id = p_item and active;
  if not found then raise exception 'That dish is no longer available.'; end if;
  select * into k from kitchens where id = m.kitchen_id and active;
  if not found then raise exception 'That vendor is not taking orders.'; end if;
  v_ps := kitchen_pool_size(k.id);
  if p_qty is null or p_qty < 1 or p_qty > least(5, v_ps) then raise exception 'Choose between 1 and % meals.', least(5, v_ps); end if;
  -- A tray of several dishes needs one pool with room for all of it
  v_need := greatest(p_qty, coalesce(nullif(current_setting('cp.basket_meals', true), '')::int, 0));

  v_special := nullif(trim(coalesce(p_special, '')), '');
  -- Extras: picked by name, or by name#price when a dish lists the same name more than once (Fish at 15, 20, 30).
  -- Sending a pick twice means two of it on each plate (2 eggs), up to 5; each extra is saved with its count.
  select coalesce(jsonb_agg(a || jsonb_build_object('qty', c)), '[]'::jsonb), coalesce(sum(coalesce(nullif(a ->> 'price', '')::numeric, 0) * c), 0)
    into v_add, v_add_total
  from (select a, least(5, (select count(*) from unnest(coalesce(p_addons, '{}')) u(pick)
                  where pick = (a ->> 'name') || '#' || trim_scale(coalesce(nullif(a ->> 'price', '')::numeric, 0))::text
                     or (pick = a ->> 'name' and i = (select min(j) from jsonb_array_elements(m.addons) with ordinality y(b, j) where b ->> 'name' = a ->> 'name')))) as c
        from jsonb_array_elements(m.addons) with ordinality x(a, i)) z
  where c > 0;
  -- Extras the vendor has switched off (or that wait for ChopPool's approval) can't be ordered
  if exists (select 1 from jsonb_array_elements(v_add) e where coalesce((e ->> 'off')::boolean, false) or coalesce((e ->> 'pending')::boolean, false)) then
    raise exception 'An extra you picked is no longer available. Close the dish and open it again to see what''s on today.';
  end if;

  perform pg_advisory_xact_lock(hashtext('cp' || k.id::text || d::text));
  select coalesce(sum(qty), 0) into v_load from orders where kitchen_id = k.id and order_date = d and status <> 'cancelled'
     and not (status = 'pending' and pay_issue is not null and pay_issue <> 'short');   -- payments we couldn't find don't hold seats
  if not k.no_daily_limit and v_load + p_qty > k.capacity then raise exception 'This menu is fully booked for today. Try another one.'; end if;

  if p_join is not null then
    -- Another plate for an order already placed: same code and bag, no extra delivery
    select * into par from orders where id = p_join and parent_id is null for update;
    if not found or par.status not in ('pending', 'paid') then raise exception 'That order can''t take another plate. Start a new order instead.'; end if;
    if not ((auth.uid() is not null and par.user_id = auth.uid()) or par.phone = v_phone) then
      raise exception 'Use the phone or account that placed the order.';
    end if;
    if par.kitchen_id <> k.id then raise exception 'Add a dish from the same vendor.'; end if;
    if par.order_date <> d or (now() at time zone 'utc') >= par.order_date + s.cutoff then
      raise exception 'Orders closed at %. You can''t add to this order now.', to_char(s.cutoff, 'HH24:MI');
    end if;
    if v_special is not null then raise exception 'Custom orders can''t be added to an order. Choose from the menu.'; end if;
    select * into pl from pools where id = par.pool_id;
    if pl.status not in ('waiting', 'collecting') then raise exception 'This pool has closed. Start a new order instead.'; end if;
    if pool_meals(pl.id) + p_qty > v_ps then raise exception 'This pool is full. Start a new order for more plates.'; end if;
    insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                        addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status,
                        parent_id, fee_per_meal)
    values (d, pl.id, par.site_id, k.id, m.id, par.user_id, m.name, m.price, p_qty, v_add, v_add_total,
            nullif(trim(coalesce(p_note, '')), ''), null, par.customer_name, par.phone, par.code, 0, s.service_fee, 'pending',
            par.id, true)
    returning id, code into v_id, v_code;
  else
    if (select count(*) from orders where phone = v_phone and parent_id is null and status = 'pending' and created_at > now() - interval '1 day') >= 3 then
      raise exception 'You have 3 orders waiting for their payment to be checked. Wait for those before placing another.';
    end if;
    select * into si from sites where id = p_site and active;
    if not found then raise exception 'That drop point is not active.'; end if;
    if k.site_id is not null and k.site_id <> si.id then raise exception 'That vendor only delivers to another drop point.'; end if;
    if v_special is not null and d = (now() at time zone 'utc')::date and (now() at time zone 'utc')::time >= s.special_cutoff then
      raise exception 'Custom orders close at %. You can still order from the menu.', to_char(s.special_cutoff, 'HH24:MI');
    end if;
    -- While the vendor hasn't confirmed, everyone at the building joins the same waiting pool
    v_open := kitchen_is_open(k.id, d);
    select p.* into pl from pools p
     where p.order_date = d and p.site_id = si.id and p.kitchen_id = k.id
       and p.status = case when v_open then 'collecting' else 'waiting' end
       and pool_meals(p.id) + v_need <= v_ps
     order by p.seq limit 1;
    if not found then
      insert into pools (order_date, site_id, kitchen_id, seq, status)
      values (d, si.id, k.id, coalesce((select max(seq) from pools where order_date = d and site_id = si.id and kitchen_id = k.id and status <> 'cancelled'), 0) + 1,
              case when v_open then 'collecting' else 'waiting' end)
      returning * into pl;
    end if;
    v_code := new_code(si.id, d, pl.id);
    insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                        addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status, fee_per_meal)
    values (d, pl.id, si.id, k.id, m.id, auth.uid(), m.name, m.price, p_qty, v_add, v_add_total,
            nullif(trim(coalesce(p_note, '')), ''), v_special, trim(p_name), v_phone,
            v_code, ceil(fee_for(0, pool_trip(pl.id)) / p_qty * 2) / 2, s.service_fee, case when v_special is null then 'pending' else 'quote_requested' end, true)
    returning id into v_id;
  end if;

  if v_special is null then
    v_pay := settle_payment(v_id, p_ref, p_use_wallet);
  end if;

  return json_build_object('id', v_id, 'code', v_code, 'order_date', d, 'pool_seq', pl.seq, 'pool_status', pl.status,
    'pool_id', pl.id, 'meals', pool_meals(pl.id), 'status', (select status from orders where id = v_id), 'payment', v_pay,
    'parent_id', p_join);
end $function$;

-- ============================================================
-- ChopPool update 42: online payments with Paystack (mobile money and card). Safe to run more than once.
-- Off until switched on: Settings › Payments decides who pays online (nobody, the team only for testing, or everyone).
-- How it works: the app places the order with the marker 'PAYSTACK' instead of a MoMo transaction ID; the order waits
-- as "paying online". The paystack function starts the payment for the amount the database works out, and marks the
-- order paid only after Paystack confirms it. Orders not paid by cut-off are cancelled and any wallet part comes back.
-- ============================================================

alter table settings add column if not exists pay_mode text not null default 'manual';
alter table settings drop constraint if exists settings_pay_mode_check;
alter table settings add constraint settings_pay_mode_check check (pay_mode in ('manual', 'team', 'paystack'));

alter table orders add column if not exists pay_via text;
alter table orders drop constraint if exists orders_pay_via_check;
alter table orders add constraint orders_pay_via_check check (pay_via is null or pay_via in ('paystack'));

create table if not exists paystack_payments (
  reference text primary key,
  order_id uuid not null references orders(id) on delete cascade,
  user_id uuid,
  amount numeric not null check (amount > 0),
  status text not null default 'started' check (status in ('started', 'paid', 'credited')),
  amount_paid numeric,
  channel text,
  created_at timestamptz not null default now(),
  paid_at timestamptz
);
create index if not exists paystack_payments_order on paystack_payments(order_id);
alter table paystack_payments enable row level security;
drop policy if exists "team reads paystack payments" on paystack_payments;
create policy "team reads paystack payments" on paystack_payments for select using (is_admin());

-- The marker: an order placed with 'PAYSTACK' becomes "paying online" (no MoMo reference), if online payments are on for this person
create or replace function orders_paystack_marker() returns trigger language plpgsql security definer set search_path = public as $$
declare v_mode text;
begin
  if new.momo_ref is not null and upper(trim(new.momo_ref)) = 'PAYSTACK' then
    select pay_mode into v_mode from settings where id = 1;
    if not (v_mode = 'paystack' or (v_mode = 'team' and is_admin())) then
      raise exception 'Online payment isn''t available right now. Pay by mobile money instead.';
    end if;
    new.momo_ref := null;
    new.pay_via := 'paystack';
  end if;
  return new;
end $$;
drop trigger if exists orders_paystack_marker on orders;
create trigger orders_paystack_marker before insert or update of momo_ref on orders
  for each row execute function orders_paystack_marker();

-- What is still owed for an order: the order plus the other dishes paid with it in one go (same rule as the app's tray)
create or replace function pay_group_due(p_order uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(sum(greatest(0, order_total(x) - x.wallet_used)), 0)
  from orders m join orders x
    on x.id = m.id
    or (x.basket and x.status = 'pending'
        and (x.parent_id = m.id or (m.parent_id is not null and x.parent_id = m.parent_id and x.created_at = m.created_at and x.id <> m.id)))
  where m.id = p_order and x.status = 'pending';
$$;
revoke execute on function pay_group_due(uuid) from public, anon, authenticated;

-- Can this order be paid online now? Returns the amount, or a reason it can't. Used by the paystack function (server only).
create or replace function paystack_check_order(p_order uuid, p_user uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare o orders; s settings; v_due numeric;
begin
  select * into o from orders where id = p_order;
  if not found or o.user_id is distinct from p_user then return json_build_object('error', 'This order isn''t yours.'); end if;
  if o.status = 'paid' or o.status = 'collected' then return json_build_object('error', 'This order is already paid.'); end if;
  if o.status <> 'pending' or o.pay_via is distinct from 'paystack' then return json_build_object('error', 'This order can''t be paid online.'); end if;
  select * into s from settings where id = 1;
  if (now() at time zone 'utc') >= o.order_date + s.cutoff then return json_build_object('error', 'Orders have closed for this day.'); end if;
  v_due := pay_group_due(o.id);
  if v_due <= 0 then return json_build_object('error', 'Nothing left to pay on this order.'); end if;
  return json_build_object('amount', round(v_due, 2), 'code', o.code, 'order_date', o.order_date);
end $$;
revoke execute on function paystack_check_order(uuid, uuid) from public, anon, authenticated;

-- A confirmed Paystack payment (called by the paystack function after it has checked with Paystack). Runs once per reference.
-- Paid in full and the order still open: the order (and its tray) is paid. Anything else: the money goes to the customer's wallet.
create or replace function paystack_settle(p_ref text, p_amount numeric, p_channel text) returns json
language plpgsql security definer set search_path = public as $$
declare p paystack_payments; o orders;
begin
  select * into p from paystack_payments where reference = p_ref for update;
  if not found then return json_build_object('result', 'unknown'); end if;
  if p.status <> 'started' then return json_build_object('result', p.status, 'order_id', p.order_id); end if;
  select * into o from orders where id = p.order_id for update;
  if o.status = 'pending' and o.pay_via = 'paystack' and p_amount + 0.005 >= pay_group_due(o.id) then
    update paystack_payments set status = 'paid', amount_paid = p_amount, channel = p_channel, paid_at = now() where reference = p_ref;
    update orders set status = 'paid', momo_ref = left('PSK:' || p_ref, 40), pay_issue = null where id = o.id;
    return json_build_object('result', 'paid', 'order_id', o.id);
  end if;
  -- Order already closed, cancelled or paid another way, or the amount doesn't match: keep the money for the customer
  update paystack_payments set status = 'credited', amount_paid = p_amount, channel = p_channel, paid_at = now() where reference = p_ref;
  if p.user_id is not null and p_amount > 0 then
    insert into wallet_entries (user_id, amount, reason, order_id)
    values (p.user_id, p_amount, 'Money back: online payment for code ' || coalesce(o.code, '') || ' arrived after the order closed', p.order_id);
  end if;
  return json_build_object('result', 'credited', 'order_id', p.order_id);
end $$;
revoke execute on function paystack_settle(text, numeric, text) from public, anon, authenticated;

-- Unpaid online orders close at cut-off (with a few minutes' grace for payments already under way)
create or replace function paystack_expire() returns void language plpgsql security definer set search_path = public as $$
declare s settings;
begin
  select * into s from settings where id = 1;
  update orders set status = 'cancelled', cancel_reason = 'Payment not received', refund_due = 0, refund_needed = false
  where status = 'pending' and pay_via = 'paystack' and not basket and pay_issue is null
    and (now() at time zone 'utc') >= order_date + s.cutoff + interval '10 minutes'
    and not exists (select 1 from paystack_payments p where p.order_id = orders.id and p.status = 'paid');
end $$;
revoke execute on function paystack_expire() from public, anon, authenticated;

-- Your orders still waiting for an online payment (the app shows "Finish paying" for each)
create or replace function my_unpaid_online() returns table (id uuid, code text, order_date date, amount numeric, parent_id uuid)
language sql stable security definer set search_path = public as $$
  select o.id, o.code, o.order_date, round(pay_group_due(o.id), 2), o.parent_id
  from orders o, settings s
  where s.id = 1 and auth.uid() is not null and o.user_id = auth.uid() and o.status = 'pending' and o.pay_via = 'paystack'
    and not o.basket and (now() at time zone 'utc') < o.order_date + s.cutoff
  order by o.created_at;
$$;
revoke execute on function my_unpaid_online() from public, anon;
grant execute on function my_unpaid_online() to authenticated;

-- Housekeeping (runs every minute from the notify function) now also closes unpaid online orders first
CREATE OR REPLACE FUNCTION public.housekeeping()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s settings;
begin
  perform paystack_expire();   -- update 42: unpaid online orders close at cut-off (their wallet part comes back below)
  select * into s from settings where id = 1;

  -- Vendors who didn't confirm in time: confirmed payments come back to the wallet (account holders) or by MoMo (guests)
  with expired as (
    update pools set status = 'cancelled'
    where status = 'waiting' and now() >= wait_deadline(created_at, order_date)
    returning id)
  update orders o set status = 'cancelled', cancel_reason = 'The seller did not confirm in time',
                      refund_due = case when o.status in ('paid', 'collected') then greatest(0, order_total(o) - o.wallet_used) else 0 end,
                      refund_needed = (o.momo_ref is not null and not (o.user_id is not null and o.status in ('paid', 'collected')))
  from expired e where o.pool_id = e.id and o.status <> 'cancelled';

  -- Payment never found by the time orders close: cancelled; anything that did arrive (short payment) goes back
  update orders set status = 'cancelled', cancel_reason = 'Payment not received',
                    refund_due = coalesce(amount_received, 0),
                    refund_needed = coalesce(amount_received, 0) > 0 and user_id is null
  where status = 'pending' and pay_issue is not null and (now() at time zone 'utc') >= order_date + s.cutoff;

  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.refund_due, 'Money back: payment was short, code ' || o.code, o.id
  from orders o
  where o.status = 'cancelled' and o.cancel_reason = 'Payment not received' and o.refund_due > 0 and o.user_id is not null and not o.refund_needed
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.reason like 'Money back:%');

  -- Wallet part of any cancelled order goes back to the wallet
  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.wallet_used, 'Refund: ' || coalesce(o.cancel_reason, 'order cancelled'), o.id
  from orders o
  where o.status = 'cancelled' and o.wallet_used > 0 and o.user_id is not null
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.amount > 0 and w.reason like 'Refund:%');

  -- MoMo part of a confirmed payment, for account holders, once (never when ChopPool refunds the MoMo instead)
  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.refund_due, 'Money back: the vendor didn''t confirm, code ' || o.code, o.id
  from orders o
  where o.status = 'cancelled' and o.refund_due > 0 and o.user_id is not null and not o.refund_needed
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.reason like 'Money back:%');

  update orders set status = 'cancelled', cancel_reason = 'Custom order not paid before cut-off'
  where status in ('quote_requested', 'quoted')
    and (now() at time zone 'utc') >= order_date + s.cutoff;

  -- Custom orders: the seller must price in time, and the customer must pay inside the payment window
  update orders o set status = 'cancelled', cancel_reason = 'The seller didn''t price your request in time'
   where o.status = 'quote_requested' and (now() at time zone 'utc') >= o.order_date + s.cutoff - make_interval(mins => s.quote_pay_min);
  update orders set status = 'cancelled', cancel_reason = 'Custom order not paid in time'
   where status = 'quoted' and quote_pay_by is not null and now() > quote_pay_by + interval '30 seconds';

  -- "Got my food" confirms itself a while after handover, unless a problem was reported
  -- Counted from when the rider marks the pool Delivered (or from the code check, whichever came first)
  update orders o set received_at = now(), status = 'collected', collected_at = coalesce(o.collected_at, now()), collected_by = coalesce(o.collected_by, 'auto')
    from pools p
   where p.id = o.pool_id and o.parent_id is null and o.status in ('paid', 'collected') and o.received_at is null and o.problem is null
     and ((p.status = 'delivered' and p.delivered_at is not null and p.delivered_at + make_interval(mins => s.auto_receive_min) <= now())
          or (o.collected_at is not null and o.collected_at + make_interval(mins => s.auto_receive_min) <= now()));
  -- Extra plates in the same bag follow their main order
  update orders c set status = 'collected', collected_at = coalesce(c.collected_at, now()), collected_by = coalesce(c.collected_by, 'with main order')
    from orders m
   where c.parent_id = m.id and c.status = 'paid' and m.received_at is not null;

  -- Cashback: posted once, as a fixed wallet line, when the order is received (or its pool was delivered a while ago).
  -- Orders from before the ledger started keep the old timing (after cut-off) so no balance changes.
  with e as (
    select o.id, o.user_id, o.code, order_cashback(o.id) as cb
      from orders o join pools p on p.id = o.pool_id
     where o.parent_id is null and o.user_id is not null and not o.cashback_posted
       and o.status in ('paid', 'collected') and p.status <> 'cancelled'
       and (o.problem is null or o.problem_resolved_at is not null)
       and ((s.cashback_ledger_from is not null and o.created_at < s.cashback_ledger_from and (now() at time zone 'utc') >= o.order_date + s.cutoff)
            or o.received_at is not null
            or (p.status = 'delivered' and p.delivered_at is not null and p.delivered_at + make_interval(mins => s.auto_receive_min) <= now()))
     for update of o skip locked),
  ins as (
    insert into wallet_entries (user_id, amount, reason, order_id)
    select e.user_id, e.cb, 'Delivery cashback, code ' || e.code, e.id from e where e.cb > 0
      and not exists (select 1 from wallet_entries w where w.order_id = e.id and w.reason like 'Delivery cashback%')
    returning 1)
  update orders set cashback_posted = true where id in (select id from e);
end $function$;

-- ============================================================
-- ChopPool update 43: phone number + PIN sign-in (codes by SMS through Arkesel). Safe to run more than once.
-- Off until you switch it on in Admin › Settings › Phone sign-in (after "ChopPool" is approved as the SMS sender).
-- ============================================================
alter table settings add column if not exists phone_signin boolean not null default false;

-- Accounts made with a phone number have no email: count them too
create or replace function admin_account_stats() returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_super() then raise exception 'Only the owner can see this.'; end if;
  return json_build_object(
    'accounts', (select count(*) from auth.users u where u.email is null or lower(u.email) not in (select email from admins)),
    'active', (select count(distinct o.user_id) from orders o where o.user_id is not null and o.status <> 'cancelled'
                 and o.created_at > now() - interval '30 days'));
end $$;

-- ============================================================
-- ChopPool update 44: no refund when nothing was paid; wallet changes by the team need the password again. Safe to run more than once.
-- ============================================================

-- Cancelling an order that was never paid (an online payment that didn't go through) just cancels it: no refund to send.
-- Any wallet part still comes back to the wallet, as before.
create or replace function cancel_order(p_order uuid, p_reason text, p_refund text DEFAULT 'wallet'::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare o orders; s settings; v_total numeric; v_momo numeric; v_credit numeric := 0; v_to text; c record; r json;
        v_wallet numeric := 0; v_momo_all numeric := 0; v_sent boolean;
begin
  select * into s from settings where id = 1;
  select * into o from orders where id = p_order for update;
  if not found then raise exception 'Order not found.'; end if;
  if o.user_id is not null and o.user_id is distinct from auth.uid() then raise exception 'Sign in with the account that placed this order.'; end if;
  if o.status not in ('pending', 'paid', 'quote_requested', 'quoted') then raise exception 'This order can no longer be cancelled.'; end if;
  if exists (select 1 from pools p where p.id = o.pool_id and p.status not in ('waiting', 'collecting')) then
    raise exception 'The vendor is already cooking this order, so it can''t be cancelled now.';
  end if;
  if (now() at time zone 'utc') >= o.order_date + s.cutoff then
    raise exception 'Orders close at %. The kitchen is already cooking, so it can''t be cancelled now.', to_char(s.cutoff, 'HH24:MI');
  end if;

  -- Was any mobile money actually sent for it? A MoMo transaction ID on the order, or on the first dish it was paid with.
  -- An online (Paystack) order still waiting has no payment yet.
  v_sent := o.momo_ref is not null
    or (o.basket and exists (select 1 from orders m where not m.basket and m.momo_ref is not null
          and (m.id = o.parent_id or (o.parent_id is not null and m.parent_id = o.parent_id and m.created_at = o.created_at))));
  v_total := order_total(o);
  v_momo := greatest(0, v_total - o.wallet_used);

  if o.status in ('quote_requested', 'quoted') then
    v_to := 'nothing';
  elsif o.status = 'paid' and v_momo > 0 and o.user_id is not null and coalesce(p_refund, 'wallet') = 'wallet' then
    v_credit := v_momo; v_to := 'wallet';
  elsif v_momo > 0 and o.status = 'pending' and not v_sent then
    v_to := 'nothing';   -- update 44: nothing was paid (online payment never made), so there's nothing to refund
  elsif v_momo > 0 then
    v_to := 'momo';
  else
    v_to := 'wallet';
  end if;
  v_credit := v_credit + o.wallet_used;

  update orders set status = 'cancelled',
         cancel_reason = 'You cancelled' || coalesce(' (' || nullif(left(trim(p_reason), 200), '') || ')', ''),
         refund_needed = (v_to = 'momo')
  where id = o.id;

  if v_credit > 0 and o.user_id is not null then
    insert into wallet_entries (user_id, amount, reason, order_id)
    values (o.user_id, v_credit, 'Refund: cancelled order ' || o.code, o.id);
  end if;
  v_wallet := case when o.user_id is not null then v_credit else 0 end;
  v_momo_all := case when v_to = 'momo' then v_momo else 0 end;

  -- Cancelling the main order cancels the plates added under its code
  for c in select id from orders where parent_id = o.id and status in ('pending', 'paid') loop
    r := cancel_order(c.id, p_reason, p_refund);
    v_wallet := v_wallet + coalesce((r ->> 'wallet_credit')::numeric, 0);
    v_momo_all := v_momo_all + coalesce((r ->> 'momo')::numeric, 0);
    if (r ->> 'refund') = 'momo' then v_to := 'momo'; end if;
  end loop;

  update pools set status = 'cancelled' where id = o.pool_id and status = 'waiting' and pool_meals(id) = 0;

  return json_build_object('refund', v_to, 'wallet_credit', v_wallet, 'momo', v_momo_all);
end $function$;

-- Paid-for-nothing orders already flagged for a refund by mistake: clear them
update orders set refund_needed = false, refund_due = 0
where status = 'cancelled' and refund_needed and pay_via = 'paystack' and momo_ref is null
  and not exists (select 1 from paystack_payments p where p.order_id = orders.id and p.status = 'paid');

-- Adjusting a customer's wallet from the app needs the team member's password, entered in the last 10 minutes.
-- (Checked from the sign-in itself, so it can't be skipped by calling the database directly. Wallet changes the
-- database makes on its own, like refunds and cashback, are not affected.)
create or replace function wallet_entries_need_password() returns trigger language plpgsql set search_path = public as $$
declare v_amr jsonb;
begin
  if current_user = 'authenticated' then
    v_amr := coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb -> 'amr', 'null'::jsonb);
    if jsonb_typeof(v_amr) = 'array' and not exists (
      select 1 from jsonb_array_elements(v_amr) e
      where e ->> 'method' = 'password' and (e ->> 'timestamp')::numeric > extract(epoch from now()) - 600) then
      raise exception 'For safety, enter your password again to adjust a wallet.';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists wallet_entries_need_password on wallet_entries;
create trigger wallet_entries_need_password before insert on wallet_entries for each row execute function wallet_entries_need_password();

-- ============================================================
-- ChopPool update 45: vendors fill in their own details from a link. Safe to run more than once.
-- The team creates a draft vendor (name + WhatsApp) and shares its private link. The vendor completes the form
-- (details, location, days, menu, payout number) and submits it. The team approves it (it goes live) or sends it
-- back with a note. A draft stays hidden from customers until it's approved.
-- ============================================================
alter table kitchens add column if not exists setup_status text;
alter table kitchens drop constraint if exists kitchens_setup_status_check;
alter table kitchens add constraint kitchens_setup_status_check check (setup_status is null or setup_status in ('draft', 'submitted', 'returned'));
alter table kitchens add column if not exists setup_note text;
alter table kitchens add column if not exists setup_submitted_at timestamptz;
alter table kitchens add column if not exists owner_name text;
alter table kitchens add column if not exists payout_momo text;
alter table kitchens add column if not exists payout_network text;

-- The team starts a vendor form
create or replace function admin_vendor_invite(p_name text, p_whatsapp text) returns json
language plpgsql security definer set search_path = public as $$
declare k kitchens; v_wa text := regexp_replace(coalesce(p_whatsapp, ''), '\D', '', 'g');
begin
  if not is_admin() then raise exception 'Only the ChopPool team can do this.'; end if;
  if char_length(trim(coalesce(p_name, ''))) < 2 then raise exception 'Add the vendor''s name.'; end if;
  if v_wa <> '' and v_wa !~ '^0\d{9}$' then raise exception 'Enter a 10-digit WhatsApp number starting with 0.'; end if;
  insert into kitchens (name, public_name, whatsapp, active, added_by_customer, setup_status)
  values (left(trim(p_name), 60), left(trim(p_name), 60), nullif(v_wa, ''), false, false, 'draft')
  returning * into k;
  return json_build_object('id', k.id, 'token', k.token);
end $$;
revoke execute on function admin_vendor_invite(text, text) from public, anon;
grant execute on function admin_vendor_invite(text, text) to authenticated;

-- The vendor opens their link: what they've filled in so far (or that they're already live)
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
    'items', coalesce((select json_agg(json_build_object('id', i.id, 'name', i.name, 'price', i.price, 'addons', i.addons, 'icon', i.icon) order by i.name)
                       from menu_items i where i.kitchen_id = k.id), '[]'::json));
end $$;
revoke execute on function vendor_setup_get(text) from public;
grant execute on function vendor_setup_get(text) to anon, authenticated;

-- The vendor saves (and, when ready, submits) their form. Only while it isn't live yet.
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
            || case when coalesce((a ->> 'off')::boolean, false) then '{"off": true}'::jsonb else '{}'::jsonb end);
        end loop;
      end if;
      insert into menu_items (kitchen_id, name, price, addons, icon, active) values (k.id, v_name, round(v_price, 2), v_add, nullif(it ->> 'icon', ''), true);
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
revoke execute on function vendor_setup_save(text, jsonb, jsonb, boolean) from public;
grant execute on function vendor_setup_save(text, jsonb, jsonb, boolean) to anon, authenticated;

-- The team approves a vendor form (it goes live) or sends it back with a note
create or replace function admin_vendor_review(p_kitchen uuid, p_ok boolean, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare k kitchens;
begin
  if not is_admin() then raise exception 'Only the ChopPool team can do this.'; end if;
  select * into k from kitchens where id = p_kitchen for update;
  if not found or k.setup_status is null then raise exception 'This vendor form isn''t waiting for review.'; end if;
  if p_ok then
    if k.setup_status <> 'submitted' then raise exception 'The vendor hasn''t submitted their form yet.'; end if;
    update kitchens set setup_status = null, setup_note = null, active = true where id = k.id;
  else
    if char_length(trim(coalesce(p_note, ''))) < 3 then raise exception 'Say what they should change.'; end if;
    update kitchens set setup_status = 'returned', setup_note = left(trim(p_note), 300) where id = k.id;
  end if;
end $$;
revoke execute on function admin_vendor_review(uuid, boolean, text) from public, anon;
grant execute on function admin_vendor_review(uuid, boolean, text) to authenticated;

-- ChopPool update 46: a vendor can have their own fee terms (the Settings fee stays the default)
-- Safe to run more than once.

alter table kitchens add column if not exists fee_own boolean not null default false;   -- true = this vendor's own terms below
alter table kitchens add column if not exists fee_own_rate numeric;                     -- 0.05 = 5%
alter table kitchens add column if not exists fee_own_free int;                         -- meals in each pool with no fee
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'kitchens_fee_own_chk') then
    alter table kitchens add constraint kitchens_fee_own_chk check (
      (fee_own_rate is null or fee_own_rate between 0 and 0.5) and (fee_own_free is null or fee_own_free between 0 and 100)
      and (not fee_own or (fee_own_rate is not null and fee_own_free is not null)));
  end if;
end $$;

-- The terms that apply to one vendor: their own when set, else the Settings default
create or replace function vendor_fee_rate_of(p_kitchen uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select case when k.fee_own then k.fee_own_rate else s.vendor_fee_rate end from kitchens k, settings s where s.id = 1 and k.id = p_kitchen;
$$;
create or replace function vendor_fee_free_of(p_kitchen uuid) returns int
language sql stable security definer set search_path = public as $$
  select case when k.fee_own then k.fee_own_free else s.vendor_fee_free end from kitchens k, settings s where s.id = 1 and k.id = p_kitchen;
$$;

-- Only the owner sets a vendor's own fee (same rule as the default fee in Settings)
create or replace function kitchens_fee_owner_guard() returns trigger language plpgsql as $$
begin
  if current_user in ('authenticated', 'anon') and not is_super()
     and (case when tg_op = 'INSERT' then new.fee_own or new.fee_own_rate is not null or new.fee_own_free is not null
          else new.fee_own is distinct from old.fee_own or new.fee_own_rate is distinct from old.fee_own_rate or new.fee_own_free is distinct from old.fee_own_free end) then
    raise exception 'Only the owner can change a vendor''s fee.';
  end if;
  return new;
end $$;
drop trigger if exists kitchens_fee_owner_guard on kitchens;
create trigger kitchens_fee_owner_guard before insert or update on kitchens for each row execute function kitchens_fee_owner_guard();

create or replace function pools_fee_terms() returns trigger language plpgsql security definer set search_path = public as $$
declare k kitchens;
begin
  select * into k from kitchens where id = new.kitchen_id;
  if new.fee_rate is null then new.fee_rate := least(coalesce(k.fee_ack, 0), vendor_fee_rate_of(k.id)); end if;
  if new.fee_free is null then new.fee_free := greatest(coalesce(k.fee_free_ack, 5), vendor_fee_free_of(k.id)); end if;
  return new;
end $$;

create or replace function kitchen_accept_terms(p_token text)
returns json language plpgsql security definer set search_path = public as $$
declare k kitchens; r numeric; f int;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  r := vendor_fee_rate_of(k.id); f := vendor_fee_free_of(k.id);
  update kitchens set fee_ack = r, fee_free_ack = f where id = k.id;
  update pools set fee_rate = r, fee_free = f where kitchen_id = k.id and status = 'waiting';
  return json_build_object('rate', r, 'free', f);
end $$;

create or replace function kitchen_open_day(p_token text, p_date date)
returns void language plpgsql security definer set search_path = public as $$
declare k kitchens; r numeric; f int;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  r := vendor_fee_rate_of(k.id); f := vendor_fee_free_of(k.id);
  if r > k.fee_ack or f < k.fee_free_ack then
    raise exception 'Accept the new ChopPool fee terms first.';
  end if;
  update kitchens set paused_dates = array_remove(paused_dates, p_date) where id = k.id;
  insert into kitchen_days (kitchen_id, order_date) values (k.id, p_date) on conflict do nothing;
  update pools set status = 'collecting', fee_rate = least(k.fee_ack, r), fee_free = greatest(k.fee_free_ack, f)
  where kitchen_id = k.id and order_date = p_date and status = 'waiting';
end $$;

create or replace function kitchen_is_open(p_kitchen uuid, p_date date) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from kitchen_days where kitchen_id = p_kitchen and order_date = p_date)
      or exists (select 1 from kitchens k where k.id = p_kitchen and k.active
                   and extract(isodow from p_date)::int = any(k.auto_days) and not (p_date = any(k.paused_dates))
                   and vendor_fee_rate_of(k.id) <= coalesce(k.fee_ack, 0) and vendor_fee_free_of(k.id) >= coalesce(k.fee_free_ack, 5));
$$;

-- The vendor page shows the terms that apply to them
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
                                 'next_day_confirm_by', s.next_day_confirm_by),
    'menu', coalesce((select json_agg(json_build_object('id', id, 'name', name, 'price', price, 'addons', addons,
                                                        'photo_url', photo_url, 'icon', icon) order by name)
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
    ), '[]'::json));
end $function$;

-- ChopPool update 47: vendors arrange their menu, add required choices to a dish, and give buildings a discount
-- Safe to run more than once.

-- 1. Menu order: vendors move dishes up and down; customers see that order
alter table menu_items add column if not exists sort_order int not null default 0;

-- 2. Required choices ("Choose your protein"): options live with the extras, tagged with their group.
--    Price approval, totals and receipts treat them like extras; ordering needs exactly one from each group.
create or replace function addon_group_of(a jsonb) returns jsonb language sql immutable as $$
  select case when char_length(trim(coalesce(a ->> 'group', ''))) >= 2 then jsonb_build_object('group', left(trim(a ->> 'group'), 40)) else '{}'::jsonb end;
$$;
create or replace function menu_check_groups(p_add jsonb) returns void language plpgsql immutable as $$
begin
  if (select count(distinct e ->> 'group') from jsonb_array_elements(coalesce(p_add, '[]'::jsonb)) e where nullif(e ->> 'group', '') is not null) > 3 then
    raise exception 'A dish can have up to 3 required choices.';
  end if;
end $$;

-- 3. Building discounts: a vendor gives one building a % off the food (dish, extras and choices; not delivery or service)
create table if not exists kitchen_discounts (
  kitchen_id uuid not null references kitchens(id) on delete cascade,
  site_id uuid not null references sites(id) on delete cascade,
  pct int not null check (pct between 5 and 50),
  created_at timestamptz not null default now(),
  primary key (kitchen_id, site_id)
);
alter table kitchen_discounts enable row level security;
drop policy if exists "anyone reads discounts" on kitchen_discounts;
create policy "anyone reads discounts" on kitchen_discounts for select using (true);
drop policy if exists "team removes discounts" on kitchen_discounts;
create policy "team removes discounts" on kitchen_discounts for delete to authenticated using (is_admin());
revoke insert, update on kitchen_discounts from anon, authenticated;
grant select on kitchen_discounts to anon, authenticated;
grant delete on kitchen_discounts to authenticated;

alter table orders add column if not exists discount_pct int not null default 0;   -- the building discount this order got

-- Prices after a discount, to the pesewa; each extra keeps what it was before ("was")
create or replace function discount_addons(p_add jsonb, p_pct int, out addons jsonb, out total numeric) language sql immutable as $$
  select coalesce(jsonb_agg(case when coalesce(p_pct, 0) > 0
                                 then e || jsonb_build_object('price', round(coalesce(nullif(e ->> 'price', '')::numeric, 0) * (100 - p_pct) / 100.0, 2), 'was', e -> 'price')
                                 else e end order by i), '[]'::jsonb),
         coalesce(sum(round(coalesce(nullif(e ->> 'price', '')::numeric, 0) * (100 - coalesce(p_pct, 0)) / 100.0, 2) * coalesce(nullif(e ->> 'qty', '')::int, 1)), 0)
  from jsonb_array_elements(coalesce(p_add, '[]'::jsonb)) with ordinality t(e, i);
$$;

-- The vendor sets or removes a building's discount (0 or empty removes it)
create or replace function vendor_discount_set(p_token text, p_site uuid, p_pct int) returns void
language plpgsql security definer set search_path = public as $$
declare k kitchens;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  if coalesce(p_pct, 0) = 0 then delete from kitchen_discounts where kitchen_id = k.id and site_id = p_site; return; end if;
  if p_pct < 5 or p_pct > 50 then raise exception 'A discount must be from 5%% to 50%%.'; end if;
  if not exists (select 1 from sites where id = p_site and active and status = 'active' and not archived) then raise exception 'Choose a ChopPool building.'; end if;
  if k.site_id is not null and k.site_id <> p_site then raise exception 'You deliver to one building only.'; end if;
  insert into kitchen_discounts (kitchen_id, site_id, pct) values (k.id, p_site, p_pct)
  on conflict (kitchen_id, site_id) do update set pct = excluded.pct, created_at = now();
end $$;
revoke execute on function vendor_discount_set(text, uuid, int) from public;
grant execute on function vendor_discount_set(text, uuid, int) to anon, authenticated;

-- The buildings a vendor can pick from: nearest first
create or replace function vendor_discount_sites(p_token text) returns json
language plpgsql stable security definer set search_path = public as $$
declare k kitchens;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  return coalesce((select json_agg(json_build_object('id', si.id, 'name', si.name, 'drop_point', si.drop_point)
                     order by case when k.lat is null or si.lat is null then 1e9 else (si.lat - k.lat) ^ 2 + ((si.lng - k.lng) * cos(radians(k.lat))) ^ 2 end, si.name)
                   from sites si where si.active and si.status = 'active' and not si.archived and (k.site_id is null or si.id = k.site_id)), '[]'::json);
end $$;
revoke execute on function vendor_discount_sites(text) from public;
grant execute on function vendor_discount_sites(text) to anon, authenticated;

-- Vendors save their menu: their order and required choices are kept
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
          addons = coalesce((select jsonb_agg(e - 'pending') from jsonb_array_elements(v_add) e), addons), active = false, sort_order = v_pos where id = o.id;
        continue;
      end if;
      if v_price > o.price then perform price_request_add(k.id, o.id, 'dish', coalesce(nullif(v_name, ''), o.name), o.price, v_price); v_price := o.price; end if;
      update menu_items set name = coalesce(nullif(v_name, ''), name), price = case when v_price > 0 then v_price else price end,
        addons = coalesce(v_add, addons), active = coalesce((it ->> 'active')::boolean, true), sort_order = v_pos
      where id = o.id;
    elsif char_length(v_name) >= 2 and v_price > 0 then
      -- a new dish waits (hidden) for the owner; its new paid extras are approved with it
      insert into menu_items (kitchen_id, name, price, addons, active, sort_order) values (k.id, v_name, v_price,
        coalesce((select jsonb_agg(e - 'pending') from jsonb_array_elements(coalesce(v_add, '[]'::jsonb)) e), '[]'::jsonb), false, v_pos)
      returning id into v_id;
      perform price_request_add(k.id, v_id, 'new_dish', v_name, null, v_price);
    end if;
  end loop;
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
    'items', coalesce((select json_agg(json_build_object('id', i.id, 'name', i.name, 'price', i.price, 'addons', i.addons, 'icon', i.icon) order by i.sort_order, i.name)
                       from menu_items i where i.kitchen_id = k.id), '[]'::json));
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
      insert into menu_items (kitchen_id, name, price, addons, icon, active, sort_order) values (k.id, v_name, round(v_price, 2), v_add, nullif(it ->> 'icon', ''), true, n + 1);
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

-- The vendor page: menu in their order, and their building discounts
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
                                                        'photo_url', photo_url, 'icon', icon) order by sort_order, name)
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
    ), '[]'::json));
end $function$;

-- Placing an order: required choices are checked; the building discount is applied and kept on the order
CREATE OR REPLACE FUNCTION public.place_order(p_site uuid, p_item uuid, p_qty integer, p_name text, p_phone text, p_ref text, p_addons text[] DEFAULT '{}'::text[], p_note text DEFAULT NULL::text, p_special text DEFAULT NULL::text, p_use_wallet boolean DEFAULT false, p_join uuid DEFAULT NULL::uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  s settings; m menu_items; k kitchens; si sites; pl pools; par orders;
  d date := current_order_date();
  v_load int; v_code text; v_id uuid; v_add jsonb; v_add_total numeric; v_special text; v_pay json;
  v_open boolean; v_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  v_ps int; v_need int; v_pct int := 0; v_unit numeric; v_grp text; v_c int; v_q int;
begin
  perform housekeeping();
  select * into s from settings where id = 1;
  select * into m from menu_items where id = p_item and active;
  if not found then raise exception 'That dish is no longer available.'; end if;
  select * into k from kitchens where id = m.kitchen_id and active;
  if not found then raise exception 'That vendor is not taking orders.'; end if;
  v_ps := kitchen_pool_size(k.id);
  if p_qty is null or p_qty < 1 or p_qty > least(5, v_ps) then raise exception 'Choose between 1 and % meals.', least(5, v_ps); end if;
  -- A tray of several dishes needs one pool with room for all of it
  v_need := greatest(p_qty, coalesce(nullif(current_setting('cp.basket_meals', true), '')::int, 0));

  v_special := nullif(trim(coalesce(p_special, '')), '');
  -- Extras: picked by name, or by name#price when a dish lists the same name more than once (Fish at 15, 20, 30).
  -- Sending a pick twice means two of it on each plate (2 eggs), up to 5; each extra is saved with its count.
  select coalesce(jsonb_agg(a || jsonb_build_object('qty', c)), '[]'::jsonb), coalesce(sum(coalesce(nullif(a ->> 'price', '')::numeric, 0) * c), 0)
    into v_add, v_add_total
  from (select a, least(5, (select count(*) from unnest(coalesce(p_addons, '{}')) u(pick)
                  where pick = (a ->> 'name') || '#' || trim_scale(coalesce(nullif(a ->> 'price', '')::numeric, 0))::text
                     or (pick = a ->> 'name' and i = (select min(j) from jsonb_array_elements(m.addons) with ordinality y(b, j) where b ->> 'name' = a ->> 'name')))) as c
        from jsonb_array_elements(m.addons) with ordinality x(a, i)) z
  where c > 0;
  -- Extras the vendor has switched off (or that wait for ChopPool's approval) can't be ordered
  if exists (select 1 from jsonb_array_elements(v_add) e where coalesce((e ->> 'off')::boolean, false) or coalesce((e ->> 'pending')::boolean, false)) then
    raise exception 'An extra you picked is no longer available. Close the dish and open it again to see what''s on today.';
  end if;
  -- Required choices (update 47): exactly one option from each group the vendor set (custom orders are priced by the vendor instead)
  if v_special is null then
    for v_grp in select distinct a ->> 'group' from jsonb_array_elements(m.addons) a
                  where nullif(a ->> 'group', '') is not null and not coalesce((a ->> 'off')::boolean, false) and not coalesce((a ->> 'pending')::boolean, false) loop
      select count(*), coalesce(sum((e ->> 'qty')::int), 0) into v_c, v_q from jsonb_array_elements(v_add) e where e ->> 'group' = v_grp;
      if v_c = 0 then raise exception 'Pick one option for "%" on %.', v_grp, m.name; end if;
      if v_c > 1 or v_q > 1 then raise exception 'Pick just one option for "%" on %.', v_grp, m.name; end if;
    end loop;
  end if;

  perform pg_advisory_xact_lock(hashtext('cp' || k.id::text || d::text));
  select coalesce(sum(qty), 0) into v_load from orders where kitchen_id = k.id and order_date = d and status <> 'cancelled'
     and not (status = 'pending' and pay_issue is not null and pay_issue <> 'short');   -- payments we couldn't find don't hold seats
  if not k.no_daily_limit and v_load + p_qty > k.capacity then raise exception 'This menu is fully booked for today. Try another one.'; end if;

  if p_join is not null then
    -- Another plate for an order already placed: same code and bag, no extra delivery
    select * into par from orders where id = p_join and parent_id is null for update;
    if not found or par.status not in ('pending', 'paid') then raise exception 'That order can''t take another plate. Start a new order instead.'; end if;
    if not ((auth.uid() is not null and par.user_id = auth.uid()) or par.phone = v_phone) then
      raise exception 'Use the phone or account that placed the order.';
    end if;
    if par.kitchen_id <> k.id then raise exception 'Add a dish from the same vendor.'; end if;
    if par.order_date <> d or (now() at time zone 'utc') >= par.order_date + s.cutoff then
      raise exception 'Orders closed at %. You can''t add to this order now.', to_char(s.cutoff, 'HH24:MI');
    end if;
    if v_special is not null then raise exception 'Custom orders can''t be added to an order. Choose from the menu.'; end if;
    select * into pl from pools where id = par.pool_id;
    if pl.status not in ('waiting', 'collecting') then raise exception 'This pool has closed. Start a new order instead.'; end if;
    if pool_meals(pl.id) + p_qty > v_ps then raise exception 'This pool is full. Start a new order for more plates.'; end if;
    -- The vendor's discount for this building (update 47)
    v_pct := coalesce((select pct from kitchen_discounts where kitchen_id = k.id and site_id = par.site_id), 0);
    select x.addons, x.total into v_add, v_add_total from discount_addons(v_add, v_pct) x; v_unit := round(m.price * (100 - v_pct) / 100.0, 2);
    insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                        addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status,
                        parent_id, fee_per_meal, discount_pct)
    values (d, pl.id, par.site_id, k.id, m.id, par.user_id, m.name, v_unit, p_qty, v_add, v_add_total,
            nullif(trim(coalesce(p_note, '')), ''), null, par.customer_name, par.phone, par.code, 0, s.service_fee, 'pending',
            par.id, true, v_pct)
    returning id, code into v_id, v_code;
  else
    if (select count(*) from orders where phone = v_phone and parent_id is null and status = 'pending' and created_at > now() - interval '1 day') >= 3 then
      raise exception 'You have 3 orders waiting for their payment to be checked. Wait for those before placing another.';
    end if;
    select * into si from sites where id = p_site and active;
    if not found then raise exception 'That drop point is not active.'; end if;
    if k.site_id is not null and k.site_id <> si.id then raise exception 'That vendor only delivers to another drop point.'; end if;
    if v_special is not null and d = (now() at time zone 'utc')::date and (now() at time zone 'utc')::time >= s.special_cutoff then
      raise exception 'Custom orders close at %. You can still order from the menu.', to_char(s.special_cutoff, 'HH24:MI');
    end if;
    -- While the vendor hasn't confirmed, everyone at the building joins the same waiting pool
    v_open := kitchen_is_open(k.id, d);
    select p.* into pl from pools p
     where p.order_date = d and p.site_id = si.id and p.kitchen_id = k.id
       and p.status = case when v_open then 'collecting' else 'waiting' end
       and pool_meals(p.id) + v_need <= v_ps
     order by p.seq limit 1;
    if not found then
      insert into pools (order_date, site_id, kitchen_id, seq, status)
      values (d, si.id, k.id, coalesce((select max(seq) from pools where order_date = d and site_id = si.id and kitchen_id = k.id and status <> 'cancelled'), 0) + 1,
              case when v_open then 'collecting' else 'waiting' end)
      returning * into pl;
    end if;
    v_code := new_code(si.id, d, pl.id);
    v_pct := coalesce((select pct from kitchen_discounts where kitchen_id = k.id and site_id = si.id), 0);
    select x.addons, x.total into v_add, v_add_total from discount_addons(v_add, v_pct) x; v_unit := round(m.price * (100 - v_pct) / 100.0, 2);
    insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                        addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status, fee_per_meal, discount_pct)
    values (d, pl.id, si.id, k.id, m.id, auth.uid(), m.name, v_unit, p_qty, v_add, v_add_total,
            nullif(trim(coalesce(p_note, '')), ''), v_special, trim(p_name), v_phone,
            v_code, ceil(fee_for(0, pool_trip(pl.id)) / p_qty * 2) / 2, s.service_fee, case when v_special is null then 'pending' else 'quote_requested' end, true, v_pct)
    returning id into v_id;
  end if;

  if v_special is null then
    v_pay := settle_payment(v_id, p_ref, p_use_wallet);
  end if;

  return json_build_object('id', v_id, 'code', v_code, 'order_date', d, 'pool_seq', pl.seq, 'pool_status', pl.status,
    'pool_id', pl.id, 'meals', pool_meals(pl.id), 'status', (select status from orders where id = v_id), 'payment', v_pay,
    'parent_id', p_join);
end $function$;

-- ChopPool update 48: checkout no longer asks for name and phone (the account has them)
-- The order takes the name from the account and the phone from the account or saved profile, or the mobile money number
-- they pay from. A signed-in customer paying online with no phone on file can still order: the order's phone is then empty.
-- Safe to run more than once.

alter table orders alter column phone drop not null;

alter table orders drop column if exists cust;   -- (not used: reports work out "phone or account" themselves)

-- Fill the phone from the profile when the app sends none; an order needs a phone or an account
create or replace function orders_fill_phone() returns trigger language plpgsql security definer set search_path = public as $$
begin
  new.phone := nullif(regexp_replace(coalesce(new.phone, ''), '\D', '', 'g'), '');
  if new.phone is null and new.user_id is not null then
    select phone into new.phone from profiles where user_id = new.user_id and phone ~ '^0[0-9]{9}$';
  end if;
  if new.phone is null and new.user_id is null then raise exception 'Sign in to order.'; end if;
  return new;
end $$;
drop trigger if exists orders_fill_phone on orders;
create trigger orders_fill_phone before insert on orders for each row execute function orders_fill_phone();

-- Weekly report: a customer is their phone, or their account when the order has no phone
CREATE OR REPLACE FUNCTION public.admin_weekly_report(p_week_start date)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s settings; w0 date := p_week_start; w1 date := p_week_start + 6; v0 date := p_week_start - 7; v1 date := p_week_start - 1;
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  select * into s from settings where id = 1;
  return (
  with o as (select o.*, coalesce(o.phone, o.user_id::text) as cust, p.status as pool_status from orders o join pools p on p.id = o.pool_id where o.order_date between v0 and w1),
  live as (select * from o where status in ('paid', 'collected', 'pending')),
  cur as (select * from live where order_date between w0 and w1),
  prev as (select * from live where order_date between v0 and v1),
  pl as (select p.*, pool_meals(p.id) as meals from pools p where p.order_date between v0 and w1),
  firsts as (select coalesce(phone, user_id::text) as cust, min(order_date) as first_day from orders where status in ('paid', 'collected', 'pending') group by 1),
  head as (
    select wk, sum(qty)::int as meals, count(*) filter (where parent_id is null)::int as orders, count(distinct cust)::int as customers,
           count(distinct cust) filter (where (select first_day from firsts f where f.cust = x.cust) >= x.ws)::int as new_customers
    from (select *, 'cur' as wk, w0 as ws from cur union all select *, 'prev', v0 from prev) x group by wk),
  rep as (
    select wk, round(100.0 * count(*) filter (where n >= 2) / nullif(count(*), 0))::int as repeat_rate
    from (select 'cur' as wk, cust, count(distinct order_date) as n from live where order_date between w0 - 7 and w1 and cust in (select cust from cur) group by cust
          union all select 'prev', cust, count(distinct order_date) from live where order_date between v0 - 7 and v1 and cust in (select cust from prev) group by cust) r group by wk),
  pools_w as (
    select case when order_date >= w0 then 'cur' else 'prev' end as wk, round(avg(meals), 1) as avg_meals,
           count(*) filter (where meals >= kitchen_pool_size(kitchen_id))::int as filled, count(*)::int as pools
    from pl where status <> 'cancelled' and meals > 0 group by 1),
  canc as (select case when order_date >= w0 then 'cur' else 'prev' end as wk, count(*)::int as n from o where status = 'cancelled' group by 1)
  select json_build_object(
    'week_start', w0, 'week_end', w1,
    'headline', (select json_object_agg(h.wk, json_build_object('meals', h.meals, 'orders', h.orders, 'customers', h.customers, 'new_customers', h.new_customers,
                    'repeat_rate', (select repeat_rate from rep where rep.wk = h.wk), 'avg_meals', (select avg_meals from pools_w where pools_w.wk = h.wk),
                    'pools', (select pools from pools_w where pools_w.wk = h.wk), 'filled', (select filled from pools_w where pools_w.wk = h.wk),
                    'cancelled', coalesce((select n from canc where canc.wk = h.wk), 0))) from head h),
    'money', case when is_super() then (select json_build_object(
        'food', round(coalesce(sum((coalesce(quote_price, unit_price) + addons_total) * qty), 0), 2),
        'trip_estimate', round(coalesce((select sum(pool_trip(p2.id)) from pools p2 where p2.order_date between w0 and w1 and p2.status = 'delivered'), 0), 2),
        'trip_paid', round(coalesce((select sum(p2.trip_cost) from pools p2 where p2.order_date between w0 and w1 and p2.status = 'delivered'), 0), 2),
        'commission', round(coalesce((select sum(pool_fee(p2.id)) from pools p2 where p2.order_date between w0 and w1 and p2.status <> 'cancelled'), 0), 2),
        'service_fees', round(coalesce(sum(service_fee * case when fee_per_meal then qty else 1 end), 0), 2),
        'cashback', round(coalesce(sum(case when parent_id is null and status in ('paid', 'collected') and not (parent_id is null and status in ('paid', 'collected') and not cashback_posted and created_at >= coalesce(s.cashback_ledger_from, '-infinity'::timestamptz)) then order_cashback(id) else 0 end), 0), 2),
        'cashback_pending', round(coalesce(sum(case when parent_id is null and status in ('paid', 'collected') and not cashback_posted and created_at >= coalesce(s.cashback_ledger_from, '-infinity'::timestamptz) then order_cashback(id) else 0 end), 0), 2),
        'refunds', round(coalesce((select sum(amount) from wallet_entries where amount > 0 and reason like 'Refund%' and created_at::date between w0 and w1 + 2), 0), 2),
        'momo_refunds', (select count(*) from orders where refund_needed and order_date between w0 and w1),
        'wallets_owed', round(coalesce((select sum(wallet_balance(u)) from (select distinct user_id as u from orders where user_id is not null union select distinct user_id from wallet_entries) us), 0), 2))
      from cur) end,
    'buildings', coalesce((select json_agg(b order by b.meals desc) from (
        select si.name, sum(c.qty)::int as meals, count(distinct c.pool_id)::int as pools,
               round(sum(c.qty)::numeric / nullif(count(distinct c.pool_id), 0), 1) as avg_pool,
               coalesce((select sum(qty) from prev where prev.site_id = si.id), 0)::int as prev_meals
        from cur c join sites si on si.id = c.site_id group by si.id, si.name order by 2 desc limit 15) b), '[]'::json),
    'quiet', coalesce((select json_agg(q) from (
        select si.name, sum(p.qty)::int as prev_meals from prev p join sites si on si.id = p.site_id
        where not exists (select 1 from cur c where c.site_id = p.site_id) group by si.name order by 2 desc) q), '[]'::json),
    'customers', coalesce((select json_agg(c2) from (
        select (array_agg(customer_name order by created_at desc))[1] as name,
               (select si.name from cur c3 join sites si on si.id = c3.site_id where c3.cust = c.cust group by si.name order by count(*) desc limit 1) as building,
               case when is_super() then max(c.phone) end as phone,
               count(*) filter (where parent_id is null)::int as orders, sum(qty)::int as meals
        from cur c group by c.cust order by sum(qty) desc, count(*) desc limit 15) c2), '[]'::json),
    'vendors', coalesce((select json_agg(v order by v.meals desc) from (
        select k.public_name as name, coalesce(sum(c.qty), 0)::int as meals,
               (select count(*) from pl where pl.kitchen_id = k.id and pl.order_date >= w0 and pl.status <> 'cancelled' and pl.meals > 0)::int as pools,
               (select count(*) from pl where pl.kitchen_id = k.id and pl.order_date >= w0 and pl.status = 'cancelled'
                  and exists (select 1 from orders x where x.pool_id = pl.id and x.cancel_reason = 'The seller did not confirm in time'))::int as expired,
               (select round(100.0 * count(*) filter (where pl.delivered_at <= pl.order_date + s.delivery_time + interval '15 minutes') / nullif(count(*) filter (where pl.delivered_at is not null), 0))
                  from pl where pl.kitchen_id = k.id and pl.order_date >= w0)::int as on_time,
               (select count(*) from o where o.kitchen_id = k.id and o.order_date >= w0 and o.cancel_reason like 'The seller can''t%')::int as declined,
               (select count(*) from (select cust from live where live.kitchen_id = k.id and live.order_date between w0 - 28 and w1 group by cust having count(distinct order_date) >= 2) r)::int as repeat_customers,
               cardinality(k.auto_days) > 0 as always_cooking,
               (select round(avg(r.rating), 1) from reviews r where r.kitchen_id = k.id and not r.hidden and r.created_at::date between w0 and w1 + 2) as rating
        from kitchens k left join cur c on c.kitchen_id = k.id where k.active
        group by k.id, k.public_name, k.auto_days having coalesce(sum(c.qty), 0) > 0
           or exists (select 1 from pl where pl.kitchen_id = k.id and pl.order_date >= w0)) v), '[]'::json),
    'riders', coalesce((select json_agg(r) from (
        select rd.name, count(*)::int as deliveries,
               round(100.0 * count(*) filter (where pl.delivered_at <= pl.order_date + s.delivery_time + interval '15 minutes') / nullif(count(*), 0))::int as on_time
        from pl join riders rd on rd.id = pl.rider_id where pl.order_date >= w0 and pl.delivered_at is not null group by rd.name order by 2 desc) r), '[]'::json)
  ));
end $function$;

-- ChopPool update 49: as many of an extra as the customer wants (up to 99 per plate, was 5)
-- Safe to run more than once.

CREATE OR REPLACE FUNCTION public.place_order(p_site uuid, p_item uuid, p_qty integer, p_name text, p_phone text, p_ref text, p_addons text[] DEFAULT '{}'::text[], p_note text DEFAULT NULL::text, p_special text DEFAULT NULL::text, p_use_wallet boolean DEFAULT false, p_join uuid DEFAULT NULL::uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  s settings; m menu_items; k kitchens; si sites; pl pools; par orders;
  d date := current_order_date();
  v_load int; v_code text; v_id uuid; v_add jsonb; v_add_total numeric; v_special text; v_pay json;
  v_open boolean; v_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  v_ps int; v_need int; v_pct int := 0; v_unit numeric; v_grp text; v_c int; v_q int;
begin
  perform housekeeping();
  select * into s from settings where id = 1;
  select * into m from menu_items where id = p_item and active;
  if not found then raise exception 'That dish is no longer available.'; end if;
  select * into k from kitchens where id = m.kitchen_id and active;
  if not found then raise exception 'That vendor is not taking orders.'; end if;
  v_ps := kitchen_pool_size(k.id);
  if p_qty is null or p_qty < 1 or p_qty > least(5, v_ps) then raise exception 'Choose between 1 and % meals.', least(5, v_ps); end if;
  -- A tray of several dishes needs one pool with room for all of it
  v_need := greatest(p_qty, coalesce(nullif(current_setting('cp.basket_meals', true), '')::int, 0));

  v_special := nullif(trim(coalesce(p_special, '')), '');
  -- Extras: picked by name, or by name#price when a dish lists the same name more than once (Fish at 15, 20, 30).
  -- Sending a pick twice means two of it on each plate (2 eggs), up to 99; each extra is saved with its count.
  select coalesce(jsonb_agg(a || jsonb_build_object('qty', c)), '[]'::jsonb), coalesce(sum(coalesce(nullif(a ->> 'price', '')::numeric, 0) * c), 0)
    into v_add, v_add_total
  from (select a, least(99, (select count(*) from unnest(coalesce(p_addons, '{}')) u(pick)
                  where pick = (a ->> 'name') || '#' || trim_scale(coalesce(nullif(a ->> 'price', '')::numeric, 0))::text
                     or (pick = a ->> 'name' and i = (select min(j) from jsonb_array_elements(m.addons) with ordinality y(b, j) where b ->> 'name' = a ->> 'name')))) as c
        from jsonb_array_elements(m.addons) with ordinality x(a, i)) z
  where c > 0;
  -- Extras the vendor has switched off (or that wait for ChopPool's approval) can't be ordered
  if exists (select 1 from jsonb_array_elements(v_add) e where coalesce((e ->> 'off')::boolean, false) or coalesce((e ->> 'pending')::boolean, false)) then
    raise exception 'An extra you picked is no longer available. Close the dish and open it again to see what''s on today.';
  end if;
  -- Required choices (update 47): exactly one option from each group the vendor set (custom orders are priced by the vendor instead)
  if v_special is null then
    for v_grp in select distinct a ->> 'group' from jsonb_array_elements(m.addons) a
                  where nullif(a ->> 'group', '') is not null and not coalesce((a ->> 'off')::boolean, false) and not coalesce((a ->> 'pending')::boolean, false) loop
      select count(*), coalesce(sum((e ->> 'qty')::int), 0) into v_c, v_q from jsonb_array_elements(v_add) e where e ->> 'group' = v_grp;
      if v_c = 0 then raise exception 'Pick one option for "%" on %.', v_grp, m.name; end if;
      if v_c > 1 or v_q > 1 then raise exception 'Pick just one option for "%" on %.', v_grp, m.name; end if;
    end loop;
  end if;

  perform pg_advisory_xact_lock(hashtext('cp' || k.id::text || d::text));
  select coalesce(sum(qty), 0) into v_load from orders where kitchen_id = k.id and order_date = d and status <> 'cancelled'
     and not (status = 'pending' and pay_issue is not null and pay_issue <> 'short');   -- payments we couldn't find don't hold seats
  if not k.no_daily_limit and v_load + p_qty > k.capacity then raise exception 'This menu is fully booked for today. Try another one.'; end if;

  if p_join is not null then
    -- Another plate for an order already placed: same code and bag, no extra delivery
    select * into par from orders where id = p_join and parent_id is null for update;
    if not found or par.status not in ('pending', 'paid') then raise exception 'That order can''t take another plate. Start a new order instead.'; end if;
    if not ((auth.uid() is not null and par.user_id = auth.uid()) or par.phone = v_phone) then
      raise exception 'Use the phone or account that placed the order.';
    end if;
    if par.kitchen_id <> k.id then raise exception 'Add a dish from the same vendor.'; end if;
    if par.order_date <> d or (now() at time zone 'utc') >= par.order_date + s.cutoff then
      raise exception 'Orders closed at %. You can''t add to this order now.', to_char(s.cutoff, 'HH24:MI');
    end if;
    if v_special is not null then raise exception 'Custom orders can''t be added to an order. Choose from the menu.'; end if;
    select * into pl from pools where id = par.pool_id;
    if pl.status not in ('waiting', 'collecting') then raise exception 'This pool has closed. Start a new order instead.'; end if;
    if pool_meals(pl.id) + p_qty > v_ps then raise exception 'This pool is full. Start a new order for more plates.'; end if;
    -- The vendor's discount for this building (update 47)
    v_pct := coalesce((select pct from kitchen_discounts where kitchen_id = k.id and site_id = par.site_id), 0);
    select x.addons, x.total into v_add, v_add_total from discount_addons(v_add, v_pct) x; v_unit := round(m.price * (100 - v_pct) / 100.0, 2);
    insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                        addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status,
                        parent_id, fee_per_meal, discount_pct)
    values (d, pl.id, par.site_id, k.id, m.id, par.user_id, m.name, v_unit, p_qty, v_add, v_add_total,
            nullif(trim(coalesce(p_note, '')), ''), null, par.customer_name, par.phone, par.code, 0, s.service_fee, 'pending',
            par.id, true, v_pct)
    returning id, code into v_id, v_code;
  else
    if (select count(*) from orders where phone = v_phone and parent_id is null and status = 'pending' and created_at > now() - interval '1 day') >= 3 then
      raise exception 'You have 3 orders waiting for their payment to be checked. Wait for those before placing another.';
    end if;
    select * into si from sites where id = p_site and active;
    if not found then raise exception 'That drop point is not active.'; end if;
    if k.site_id is not null and k.site_id <> si.id then raise exception 'That vendor only delivers to another drop point.'; end if;
    if v_special is not null and d = (now() at time zone 'utc')::date and (now() at time zone 'utc')::time >= s.special_cutoff then
      raise exception 'Custom orders close at %. You can still order from the menu.', to_char(s.special_cutoff, 'HH24:MI');
    end if;
    -- While the vendor hasn't confirmed, everyone at the building joins the same waiting pool
    v_open := kitchen_is_open(k.id, d);
    select p.* into pl from pools p
     where p.order_date = d and p.site_id = si.id and p.kitchen_id = k.id
       and p.status = case when v_open then 'collecting' else 'waiting' end
       and pool_meals(p.id) + v_need <= v_ps
     order by p.seq limit 1;
    if not found then
      insert into pools (order_date, site_id, kitchen_id, seq, status)
      values (d, si.id, k.id, coalesce((select max(seq) from pools where order_date = d and site_id = si.id and kitchen_id = k.id and status <> 'cancelled'), 0) + 1,
              case when v_open then 'collecting' else 'waiting' end)
      returning * into pl;
    end if;
    v_code := new_code(si.id, d, pl.id);
    v_pct := coalesce((select pct from kitchen_discounts where kitchen_id = k.id and site_id = si.id), 0);
    select x.addons, x.total into v_add, v_add_total from discount_addons(v_add, v_pct) x; v_unit := round(m.price * (100 - v_pct) / 100.0, 2);
    insert into orders (order_date, pool_id, site_id, kitchen_id, item_id, user_id, item_name, unit_price, qty,
                        addons, addons_total, note, special_request, customer_name, phone, code, max_fee, service_fee, status, fee_per_meal, discount_pct)
    values (d, pl.id, si.id, k.id, m.id, auth.uid(), m.name, v_unit, p_qty, v_add, v_add_total,
            nullif(trim(coalesce(p_note, '')), ''), v_special, trim(p_name), v_phone,
            v_code, ceil(fee_for(0, pool_trip(pl.id)) / p_qty * 2) / 2, s.service_fee, case when v_special is null then 'pending' else 'quote_requested' end, true, v_pct)
    returning id into v_id;
  end if;

  if v_special is null then
    v_pay := settle_payment(v_id, p_ref, p_use_wallet);
  end if;

  return json_build_object('id', v_id, 'code', v_code, 'order_date', d, 'pool_seq', pl.seq, 'pool_status', pl.status,
    'pool_id', pl.id, 'meals', pool_meals(pl.id), 'status', (select status from orders where id = v_id), 'payment', v_pay,
    'parent_id', p_join);
end $function$;

-- ChopPool update 50: the daily money report counts every cost
-- Profit now also takes off: cashback still due on orders not received yet, wallet credit given to sort problems
-- and added by hand, and Paystack's 1.95% fee on online payments. Safe to run more than once.

create or replace function admin_money_days(p_from date, p_to date) returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_super() then raise exception 'Only the owner can see the money report.'; end if;
  if p_to < p_from then raise exception 'The end date is before the start date.'; end if;
  if p_to - p_from > 370 then raise exception 'Pick a period of a year or less.'; end if;
  return json_build_object(
    'days', coalesce((select json_agg(d order by d.day) from (
      with paid as (select o.* from orders o where o.order_date between p_from and p_to and o.status in ('paid', 'collected')),
      pl as (select p.*, (select sum(qty) from paid where paid.pool_id = p.id) as meals,
                    (exists (select 1 from kitchens k where k.id = p.kitchen_id and k.delivery_mode = 'runner') or pool_free(p.id)) as no_trip
               from pools p where p.order_date between p_from and p_to and p.status <> 'cancelled' and exists (select 1 from paid where paid.pool_id = p.id)),
      days as (select generate_series(p_from, p_to, interval '1 day')::date as day)
      select dd.day,
        (select count(distinct code) from paid where order_date = dd.day) as orders,
        coalesce((select sum(qty) from paid where order_date = dd.day), 0) as meals,
        round(coalesce((select sum(order_total(paid)) from paid where order_date = dd.day), 0), 2) as received,
        round(coalesce((select sum(wallet_used) from paid where order_date = dd.day), 0), 2) as wallet_used,
        round(coalesce((select sum((coalesce(quote_price, unit_price) + addons_total) * qty) from paid where order_date = dd.day), 0), 2) as food,
        round(coalesce((select sum(pool_fee(pl.id)) from pl where order_date = dd.day), 0), 2) as vendor_fee,
        round(coalesce((select sum(service_fee * case when fee_per_meal then qty else 1 end) from paid where order_date = dd.day), 0), 2) as service,
        round(coalesce((select sum(max_fee * qty) from paid where order_date = dd.day), 0), 2) as delivery_in,
        round(coalesce((select sum(coalesce(trip_cost, trip_price, pool_trip(pl.id))) from pl where order_date = dd.day and not no_trip and rider_id is not null), 0), 2) as trips_riders,
        round(coalesce((select sum(coalesce(trip_cost, trip_price, pool_trip(pl.id))) from pl where order_date = dd.day and not no_trip and rider_id is null), 0), 2) as trips_apps,
        (select count(*) from pl where order_date = dd.day and not no_trip and trip_cost is null and trip_price is null) as trips_estimated,
        -- Cashback: what was paid into wallets, plus what's still due on orders not received yet (worked out the same way)
        round(coalesce((select sum(w.amount) from wallet_entries w join orders o on o.id = w.order_id where o.order_date = dd.day and w.reason like 'Delivery cashback%'), 0)
            + coalesce((select sum(order_cashback(p2.id)) from paid p2 join pools px on px.id = p2.pool_id
                         where p2.order_date = dd.day and p2.parent_id is null and p2.user_id is not null and not p2.cashback_posted and px.status <> 'cancelled'
                           and not exists (select 1 from wallet_entries w2 where w2.order_id = p2.id and w2.reason like 'Delivery cashback%')), 0), 2) as cashback,
        (select count(*) from paid p2 join pools px on px.id = p2.pool_id
          where p2.order_date = dd.day and p2.parent_id is null and p2.user_id is not null and not p2.cashback_posted and px.status <> 'cancelled'
                           and not exists (select 1 from wallet_entries w2 where w2.order_id = p2.id and w2.reason like 'Delivery cashback%') and order_cashback(p2.id) > 0) as cashback_estimated,
        -- Wallet credit given to sort out problems with that day's orders, and credit the team added by hand that day
        round(coalesce((select sum(w.amount) from wallet_entries w join orders o on o.id = w.order_id where o.order_date = dd.day and w.reason like 'Sorted:%'), 0)
            + coalesce((select sum(w.amount) from wallet_entries w where w.order_id is null and w.created_by <> 'system' and (w.created_at at time zone 'utc')::date = dd.day), 0), 2) as credits,
        -- Paystack keeps 1.95% of each online payment (Ghana, cards and mobile money)
        round(coalesce((select sum(coalesce(pp.amount_paid, pp.amount)) * 0.0195 from paystack_payments pp join orders o on o.id = pp.order_id
                         where o.order_date = dd.day and pp.status in ('paid', 'credited')), 0), 2) as paystack_fees,
        round(coalesce((select sum(w.amount) from wallet_entries w join orders o on o.id = w.order_id where o.order_date = dd.day and w.amount > 0 and (w.reason like 'Refund%' or w.reason like 'Money back%')), 0)
            + coalesce((select sum(refund_amount) from orders where order_date = dd.day and refunded_at is not null), 0), 2) as refunds,
        round(coalesce((select sum(amount) from payouts where payee_type = 'seller' and (created_at at time zone 'utc')::date = dd.day), 0), 2) as paid_vendors,
        round(coalesce((select sum(amount) from payouts where payee_type = 'rider' and (created_at at time zone 'utc')::date = dd.day), 0), 2) as paid_riders
      from days dd) d where d.orders > 0 or d.paid_vendors > 0 or d.paid_riders > 0 or d.refunds > 0 or d.credits <> 0), '[]'::json),
    'vendors', coalesce((select json_agg(x order by x.food desc) from (
      select k.id, k.name, round(sum(f.food), 2) as food, round(sum(f.fee), 2) as fee, round(sum(f.food - f.fee), 2) as earned,
             round(coalesce((select sum(amount) from payouts py where py.kitchen_id = k.id and py.payee_type = 'seller' and (py.created_at at time zone 'utc')::date between p_from and p_to), 0), 2) as paid
        from kitchens k join (select p.kitchen_id, pool_fee(p.id) as fee,
               (select coalesce(sum((coalesce(quote_price, unit_price) + addons_total) * qty), 0) from orders o where o.pool_id = p.id and o.status in ('paid', 'collected')) as food
             from pools p where p.order_date between p_from and p_to and p.status <> 'cancelled') f on f.kitchen_id = k.id
       group by k.id having sum(f.food) > 0) x), '[]'::json),
    'riders', coalesce((select json_agg(x order by x.trips desc) from (
      select r.id, r.name, count(p.id) as deliveries, round(sum(coalesce(p.trip_cost, p.trip_price, pool_trip(p.id))), 2) as trips,
             round(coalesce((select sum(amount) from payouts py where py.rider_id = r.id and py.payee_type = 'rider' and (py.created_at at time zone 'utc')::date between p_from and p_to), 0), 2) as paid
        from riders r join pools p on p.rider_id = r.id and p.order_date between p_from and p_to and p.status = 'delivered'
       group by r.id) x), '[]'::json));
end $$;

-- ChopPool update 51: reports start from a chosen day (test days before it are left out)
-- Settings › Reports start from. Nothing is deleted. Safe to run more than once.

alter table settings add column if not exists reports_from date;
update settings set reports_from = '2026-11-12' where id = 1 and reports_from is null;   -- real customer testing began Thu 12 Nov 2026

create or replace function admin_money_days(p_from date, p_to date) returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_super() then raise exception 'Only the owner can see the money report.'; end if;
  if p_to < p_from then raise exception 'The end date is before the start date.'; end if;
  if p_to - p_from > 370 then raise exception 'Pick a period of a year or less.'; end if;
  -- Nothing before the day real use started (Settings › Reports start from)
  p_from := greatest(p_from, coalesce((select reports_from from settings where id = 1), p_from));
  return json_build_object(
    'days', coalesce((select json_agg(d order by d.day) from (
      with paid as (select o.* from orders o where o.order_date between p_from and p_to and o.status in ('paid', 'collected')),
      pl as (select p.*, (select sum(qty) from paid where paid.pool_id = p.id) as meals,
                    (exists (select 1 from kitchens k where k.id = p.kitchen_id and k.delivery_mode = 'runner') or pool_free(p.id)) as no_trip
               from pools p where p.order_date between p_from and p_to and p.status <> 'cancelled' and exists (select 1 from paid where paid.pool_id = p.id)),
      days as (select generate_series(p_from, p_to, interval '1 day')::date as day)
      select dd.day,
        (select count(distinct code) from paid where order_date = dd.day) as orders,
        coalesce((select sum(qty) from paid where order_date = dd.day), 0) as meals,
        round(coalesce((select sum(order_total(paid)) from paid where order_date = dd.day), 0), 2) as received,
        round(coalesce((select sum(wallet_used) from paid where order_date = dd.day), 0), 2) as wallet_used,
        round(coalesce((select sum((coalesce(quote_price, unit_price) + addons_total) * qty) from paid where order_date = dd.day), 0), 2) as food,
        round(coalesce((select sum(pool_fee(pl.id)) from pl where order_date = dd.day), 0), 2) as vendor_fee,
        round(coalesce((select sum(service_fee * case when fee_per_meal then qty else 1 end) from paid where order_date = dd.day), 0), 2) as service,
        round(coalesce((select sum(max_fee * qty) from paid where order_date = dd.day), 0), 2) as delivery_in,
        round(coalesce((select sum(coalesce(trip_cost, trip_price, pool_trip(pl.id))) from pl where order_date = dd.day and not no_trip and rider_id is not null), 0), 2) as trips_riders,
        round(coalesce((select sum(coalesce(trip_cost, trip_price, pool_trip(pl.id))) from pl where order_date = dd.day and not no_trip and rider_id is null), 0), 2) as trips_apps,
        (select count(*) from pl where order_date = dd.day and not no_trip and trip_cost is null and trip_price is null) as trips_estimated,
        -- Cashback: what was paid into wallets, plus what's still due on orders not received yet (worked out the same way)
        round(coalesce((select sum(w.amount) from wallet_entries w join orders o on o.id = w.order_id where o.order_date = dd.day and w.reason like 'Delivery cashback%'), 0)
            + coalesce((select sum(order_cashback(p2.id)) from paid p2 join pools px on px.id = p2.pool_id
                         where p2.order_date = dd.day and p2.parent_id is null and p2.user_id is not null and not p2.cashback_posted and px.status <> 'cancelled'
                           and not exists (select 1 from wallet_entries w2 where w2.order_id = p2.id and w2.reason like 'Delivery cashback%')), 0), 2) as cashback,
        (select count(*) from paid p2 join pools px on px.id = p2.pool_id
          where p2.order_date = dd.day and p2.parent_id is null and p2.user_id is not null and not p2.cashback_posted and px.status <> 'cancelled'
                           and not exists (select 1 from wallet_entries w2 where w2.order_id = p2.id and w2.reason like 'Delivery cashback%') and order_cashback(p2.id) > 0) as cashback_estimated,
        -- Wallet credit given to sort out problems with that day's orders, and credit the team added by hand that day
        round(coalesce((select sum(w.amount) from wallet_entries w join orders o on o.id = w.order_id where o.order_date = dd.day and w.reason like 'Sorted:%'), 0)
            + coalesce((select sum(w.amount) from wallet_entries w where w.order_id is null and w.created_by <> 'system' and (w.created_at at time zone 'utc')::date = dd.day), 0), 2) as credits,
        -- Paystack keeps 1.95% of each online payment (Ghana, cards and mobile money)
        round(coalesce((select sum(coalesce(pp.amount_paid, pp.amount)) * 0.0195 from paystack_payments pp join orders o on o.id = pp.order_id
                         where o.order_date = dd.day and pp.status in ('paid', 'credited')), 0), 2) as paystack_fees,
        round(coalesce((select sum(w.amount) from wallet_entries w join orders o on o.id = w.order_id where o.order_date = dd.day and w.amount > 0 and (w.reason like 'Refund%' or w.reason like 'Money back%')), 0)
            + coalesce((select sum(refund_amount) from orders where order_date = dd.day and refunded_at is not null), 0), 2) as refunds,
        round(coalesce((select sum(amount) from payouts where payee_type = 'seller' and (created_at at time zone 'utc')::date = dd.day), 0), 2) as paid_vendors,
        round(coalesce((select sum(amount) from payouts where payee_type = 'rider' and (created_at at time zone 'utc')::date = dd.day), 0), 2) as paid_riders
      from days dd) d where d.orders > 0 or d.paid_vendors > 0 or d.paid_riders > 0 or d.refunds > 0 or d.credits <> 0), '[]'::json),
    'vendors', coalesce((select json_agg(x order by x.food desc) from (
      select k.id, k.name, round(sum(f.food), 2) as food, round(sum(f.fee), 2) as fee, round(sum(f.food - f.fee), 2) as earned,
             round(coalesce((select sum(amount) from payouts py where py.kitchen_id = k.id and py.payee_type = 'seller' and (py.created_at at time zone 'utc')::date between p_from and p_to), 0), 2) as paid
        from kitchens k join (select p.kitchen_id, pool_fee(p.id) as fee,
               (select coalesce(sum((coalesce(quote_price, unit_price) + addons_total) * qty), 0) from orders o where o.pool_id = p.id and o.status in ('paid', 'collected')) as food
             from pools p where p.order_date between p_from and p_to and p.status <> 'cancelled') f on f.kitchen_id = k.id
       group by k.id having sum(f.food) > 0) x), '[]'::json),
    'riders', coalesce((select json_agg(x order by x.trips desc) from (
      select r.id, r.name, count(p.id) as deliveries, round(sum(coalesce(p.trip_cost, p.trip_price, pool_trip(p.id))), 2) as trips,
             round(coalesce((select sum(amount) from payouts py where py.rider_id = r.id and py.payee_type = 'rider' and (py.created_at at time zone 'utc')::date between p_from and p_to), 0), 2) as paid
        from riders r join pools p on p.rider_id = r.id and p.order_date between p_from and p_to and p.status = 'delivered'
       group by r.id) x), '[]'::json));
end $$;

CREATE OR REPLACE FUNCTION public.admin_weekly_report(p_week_start date)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s settings; w0 date := p_week_start; w1 date := p_week_start + 6; v0 date := p_week_start - 7; v1 date := p_week_start - 1;
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  select * into s from settings where id = 1;
  -- Leave out days before real use started (Settings › Reports start from)
  w0 := greatest(w0, coalesce(s.reports_from, w0)); v0 := greatest(v0, coalesce(s.reports_from, v0));
  return (
  with o as (select o.*, coalesce(o.phone, o.user_id::text) as cust, p.status as pool_status from orders o join pools p on p.id = o.pool_id where o.order_date between v0 and w1),
  live as (select * from o where status in ('paid', 'collected', 'pending')),
  cur as (select * from live where order_date between w0 and w1),
  prev as (select * from live where order_date between v0 and v1),
  pl as (select p.*, pool_meals(p.id) as meals from pools p where p.order_date between v0 and w1),
  firsts as (select coalesce(phone, user_id::text) as cust, min(order_date) as first_day from orders where status in ('paid', 'collected', 'pending') and order_date >= coalesce((select reports_from from settings where id = 1), '-infinity'::date) group by 1),
  head as (
    select wk, sum(qty)::int as meals, count(*) filter (where parent_id is null)::int as orders, count(distinct cust)::int as customers,
           count(distinct cust) filter (where (select first_day from firsts f where f.cust = x.cust) >= x.ws)::int as new_customers
    from (select *, 'cur' as wk, w0 as ws from cur union all select *, 'prev', v0 from prev) x group by wk),
  rep as (
    select wk, round(100.0 * count(*) filter (where n >= 2) / nullif(count(*), 0))::int as repeat_rate
    from (select 'cur' as wk, cust, count(distinct order_date) as n from live where order_date between w0 - 7 and w1 and cust in (select cust from cur) group by cust
          union all select 'prev', cust, count(distinct order_date) from live where order_date between v0 - 7 and v1 and cust in (select cust from prev) group by cust) r group by wk),
  pools_w as (
    select case when order_date >= w0 then 'cur' else 'prev' end as wk, round(avg(meals), 1) as avg_meals,
           count(*) filter (where meals >= kitchen_pool_size(kitchen_id))::int as filled, count(*)::int as pools
    from pl where status <> 'cancelled' and meals > 0 group by 1),
  canc as (select case when order_date >= w0 then 'cur' else 'prev' end as wk, count(*)::int as n from o where status = 'cancelled' group by 1)
  select json_build_object(
    'week_start', p_week_start, 'week_end', w1,
    'headline', (select json_object_agg(h.wk, json_build_object('meals', h.meals, 'orders', h.orders, 'customers', h.customers, 'new_customers', h.new_customers,
                    'repeat_rate', (select repeat_rate from rep where rep.wk = h.wk), 'avg_meals', (select avg_meals from pools_w where pools_w.wk = h.wk),
                    'pools', (select pools from pools_w where pools_w.wk = h.wk), 'filled', (select filled from pools_w where pools_w.wk = h.wk),
                    'cancelled', coalesce((select n from canc where canc.wk = h.wk), 0))) from head h),
    'money', case when is_super() then (select json_build_object(
        'food', round(coalesce(sum((coalesce(quote_price, unit_price) + addons_total) * qty), 0), 2),
        'trip_estimate', round(coalesce((select sum(pool_trip(p2.id)) from pools p2 where p2.order_date between w0 and w1 and p2.status = 'delivered'), 0), 2),
        'trip_paid', round(coalesce((select sum(p2.trip_cost) from pools p2 where p2.order_date between w0 and w1 and p2.status = 'delivered'), 0), 2),
        'commission', round(coalesce((select sum(pool_fee(p2.id)) from pools p2 where p2.order_date between w0 and w1 and p2.status <> 'cancelled'), 0), 2),
        'service_fees', round(coalesce(sum(service_fee * case when fee_per_meal then qty else 1 end), 0), 2),
        'cashback', round(coalesce(sum(case when parent_id is null and status in ('paid', 'collected') and not (parent_id is null and status in ('paid', 'collected') and not cashback_posted and created_at >= coalesce(s.cashback_ledger_from, '-infinity'::timestamptz)) then order_cashback(id) else 0 end), 0), 2),
        'cashback_pending', round(coalesce(sum(case when parent_id is null and status in ('paid', 'collected') and not cashback_posted and created_at >= coalesce(s.cashback_ledger_from, '-infinity'::timestamptz) then order_cashback(id) else 0 end), 0), 2),
        'refunds', round(coalesce((select sum(amount) from wallet_entries where amount > 0 and reason like 'Refund%' and created_at::date between w0 and w1 + 2), 0), 2),
        'momo_refunds', (select count(*) from orders where refund_needed and order_date between w0 and w1),
        'wallets_owed', round(coalesce((select sum(wallet_balance(u)) from (select distinct user_id as u from orders where user_id is not null union select distinct user_id from wallet_entries) us), 0), 2))
      from cur) end,
    'buildings', coalesce((select json_agg(b order by b.meals desc) from (
        select si.name, sum(c.qty)::int as meals, count(distinct c.pool_id)::int as pools,
               round(sum(c.qty)::numeric / nullif(count(distinct c.pool_id), 0), 1) as avg_pool,
               coalesce((select sum(qty) from prev where prev.site_id = si.id), 0)::int as prev_meals
        from cur c join sites si on si.id = c.site_id group by si.id, si.name order by 2 desc limit 15) b), '[]'::json),
    'quiet', coalesce((select json_agg(q) from (
        select si.name, sum(p.qty)::int as prev_meals from prev p join sites si on si.id = p.site_id
        where not exists (select 1 from cur c where c.site_id = p.site_id) group by si.name order by 2 desc) q), '[]'::json),
    'customers', coalesce((select json_agg(c2) from (
        select (array_agg(customer_name order by created_at desc))[1] as name,
               (select si.name from cur c3 join sites si on si.id = c3.site_id where c3.cust = c.cust group by si.name order by count(*) desc limit 1) as building,
               case when is_super() then max(c.phone) end as phone,
               count(*) filter (where parent_id is null)::int as orders, sum(qty)::int as meals
        from cur c group by c.cust order by sum(qty) desc, count(*) desc limit 15) c2), '[]'::json),
    'vendors', coalesce((select json_agg(v order by v.meals desc) from (
        select k.public_name as name, coalesce(sum(c.qty), 0)::int as meals,
               (select count(*) from pl where pl.kitchen_id = k.id and pl.order_date >= w0 and pl.status <> 'cancelled' and pl.meals > 0)::int as pools,
               (select count(*) from pl where pl.kitchen_id = k.id and pl.order_date >= w0 and pl.status = 'cancelled'
                  and exists (select 1 from orders x where x.pool_id = pl.id and x.cancel_reason = 'The seller did not confirm in time'))::int as expired,
               (select round(100.0 * count(*) filter (where pl.delivered_at <= pl.order_date + s.delivery_time + interval '15 minutes') / nullif(count(*) filter (where pl.delivered_at is not null), 0))
                  from pl where pl.kitchen_id = k.id and pl.order_date >= w0)::int as on_time,
               (select count(*) from o where o.kitchen_id = k.id and o.order_date >= w0 and o.cancel_reason like 'The seller can''t%')::int as declined,
               (select count(*) from (select cust from live where live.kitchen_id = k.id and live.order_date between w0 - 28 and w1 group by cust having count(distinct order_date) >= 2) r)::int as repeat_customers,
               cardinality(k.auto_days) > 0 as always_cooking,
               (select round(avg(r.rating), 1) from reviews r where r.kitchen_id = k.id and not r.hidden and r.created_at::date between w0 and w1 + 2) as rating
        from kitchens k left join cur c on c.kitchen_id = k.id where k.active
        group by k.id, k.public_name, k.auto_days having coalesce(sum(c.qty), 0) > 0
           or exists (select 1 from pl where pl.kitchen_id = k.id and pl.order_date >= w0)) v), '[]'::json),
    'riders', coalesce((select json_agg(r) from (
        select rd.name, count(*)::int as deliveries,
               round(100.0 * count(*) filter (where pl.delivered_at <= pl.order_date + s.delivery_time + interval '15 minutes') / nullif(count(*), 0))::int as on_time
        from pl join riders rd on rd.id = pl.rider_id where pl.order_date >= w0 and pl.delivered_at is not null group by rd.name order by 2 desc) r), '[]'::json)
  ));
end $function$;

-- ChopPool update 52: business costs for the income statement (owner only)
-- Each cost is expensed now, spread over some months (prepaid), or an asset depreciated straight-line monthly.
-- Safe to run more than once.

create table if not exists business_costs (
  id uuid primary key default gen_random_uuid(),
  cost_date date not null,
  category text not null check (char_length(category) between 2 and 60),
  description text not null default '' check (char_length(description) <= 200),
  amount numeric not null check (amount > 0 and amount < 100000000),
  paid_from text not null default 'momo' check (paid_from in ('momo', 'bank', 'cash', 'owner')),
  treatment text not null default 'expense' check (treatment in ('expense', 'spread', 'asset')),
  months int check (months is null or months between 1 and 480),          -- spread: months to spread over; asset: useful life in months
  residual numeric not null default 0 check (residual >= 0),               -- asset: value left at the end of its life
  created_by text not null default coalesce(auth.jwt() ->> 'email', 'system'),
  created_at timestamptz not null default now(),
  constraint business_costs_months_chk check (treatment = 'expense' or months is not null),
  constraint business_costs_residual_chk check (residual < amount)
);
create index if not exists business_costs_date_idx on business_costs (cost_date);
alter table business_costs enable row level security;
drop policy if exists "owner manages costs" on business_costs;
create policy "owner manages costs" on business_costs for all to authenticated using (is_super()) with check (is_super());
revoke all on business_costs from anon;
grant select, insert, update, delete on business_costs to authenticated;


-- ChopPool update 53: customers pay the Paystack fee; alerts only after payment, never about your own actions.
-- Safe to run more than once.

-- ---------- 1. Paystack fee paid by the customer ----------
-- Settings › Payments: from this day the customer pays Paystack's 1.95% (switched on in Paystack). Blank: ChopPool pays it.
alter table settings add column if not exists paystack_fee_from date;
update settings set paystack_fee_from = '2026-11-24' where id = 1 and paystack_fee_from is null
  and not exists (select 1 from settings where id = 1 and paystack_fee_from is not null);
-- The fee the customer paid on top of the order (kept by Paystack); amount_paid stays the order amount
alter table paystack_payments add column if not exists customer_fee numeric not null default 0;

-- A confirmed Paystack payment. Paid in full and the order still open: the order is paid. Anything else: the order
-- amount goes to the customer's wallet. The Paystack fee the customer paid is never refunded (decided 24 Nov 2026).
create or replace function paystack_settle(p_ref text, p_amount numeric, p_channel text) returns json
language plpgsql security definer set search_path = public as $$
declare p paystack_payments; o orders; v_fee numeric := 0; v_net numeric := p_amount;
begin
  select * into p from paystack_payments where reference = p_ref for update;
  if not found then return json_build_object('result', 'unknown'); end if;
  if p.status <> 'started' then return json_build_object('result', p.status, 'order_id', p.order_id); end if;
  -- More than we asked for = Paystack added its fee for the customer
  if p_amount > p.amount + 0.005 then v_fee := round(p_amount - p.amount, 2); v_net := p.amount; end if;
  select * into o from orders where id = p.order_id for update;
  if o.status = 'pending' and o.pay_via = 'paystack' and v_net + 0.005 >= pay_group_due(o.id) then
    update paystack_payments set status = 'paid', amount_paid = v_net, customer_fee = v_fee, channel = p_channel, paid_at = now() where reference = p_ref;
    update orders set status = 'paid', momo_ref = left('PSK:' || p_ref, 40), pay_issue = null where id = o.id;
    return json_build_object('result', 'paid', 'order_id', o.id);
  end if;
  -- Order already closed, cancelled or paid another way, or the amount doesn't match: keep the money for the customer
  update paystack_payments set status = 'credited', amount_paid = v_net, customer_fee = v_fee, channel = p_channel, paid_at = now() where reference = p_ref;
  if p.user_id is not null and v_net > 0 then
    insert into wallet_entries (user_id, amount, reason, order_id)
    values (p.user_id, v_net, 'Money back: online payment for code ' || coalesce(o.code, '') || ' arrived after the order closed', p.order_id);
  end if;
  return json_build_object('result', 'credited', 'order_id', p.order_id);
end $$;
revoke execute on function paystack_settle(text, numeric, text) from public, anon, authenticated;

-- Money report: ChopPool only bears the Paystack fee on payments before the customer started paying it
CREATE OR REPLACE FUNCTION public.admin_money_days(p_from date, p_to date)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_super() then raise exception 'Only the owner can see the money report.'; end if;
  if p_to < p_from then raise exception 'The end date is before the start date.'; end if;
  if p_to - p_from > 370 then raise exception 'Pick a period of a year or less.'; end if;
  -- Nothing before the day real use started (Settings › Reports start from)
  p_from := greatest(p_from, coalesce((select reports_from from settings where id = 1), p_from));
  return json_build_object(
    'days', coalesce((select json_agg(d order by d.day) from (
      with paid as (select o.* from orders o where o.order_date between p_from and p_to and o.status in ('paid', 'collected')),
      pl as (select p.*, (select sum(qty) from paid where paid.pool_id = p.id) as meals,
                    (exists (select 1 from kitchens k where k.id = p.kitchen_id and k.delivery_mode = 'runner') or pool_free(p.id)) as no_trip
               from pools p where p.order_date between p_from and p_to and p.status <> 'cancelled' and exists (select 1 from paid where paid.pool_id = p.id)),
      days as (select generate_series(p_from, p_to, interval '1 day')::date as day)
      select dd.day,
        (select count(distinct code) from paid where order_date = dd.day) as orders,
        coalesce((select sum(qty) from paid where order_date = dd.day), 0) as meals,
        round(coalesce((select sum(order_total(paid)) from paid where order_date = dd.day), 0), 2) as received,
        round(coalesce((select sum(wallet_used) from paid where order_date = dd.day), 0), 2) as wallet_used,
        round(coalesce((select sum((coalesce(quote_price, unit_price) + addons_total) * qty) from paid where order_date = dd.day), 0), 2) as food,
        round(coalesce((select sum(pool_fee(pl.id)) from pl where order_date = dd.day), 0), 2) as vendor_fee,
        round(coalesce((select sum(service_fee * case when fee_per_meal then qty else 1 end) from paid where order_date = dd.day), 0), 2) as service,
        round(coalesce((select sum(max_fee * qty) from paid where order_date = dd.day), 0), 2) as delivery_in,
        round(coalesce((select sum(coalesce(trip_cost, trip_price, pool_trip(pl.id))) from pl where order_date = dd.day and not no_trip and rider_id is not null), 0), 2) as trips_riders,
        round(coalesce((select sum(coalesce(trip_cost, trip_price, pool_trip(pl.id))) from pl where order_date = dd.day and not no_trip and rider_id is null), 0), 2) as trips_apps,
        (select count(*) from pl where order_date = dd.day and not no_trip and trip_cost is null and trip_price is null) as trips_estimated,
        -- Cashback: what was paid into wallets, plus what's still due on orders not received yet (worked out the same way)
        round(coalesce((select sum(w.amount) from wallet_entries w join orders o on o.id = w.order_id where o.order_date = dd.day and w.reason like 'Delivery cashback%'), 0)
            + coalesce((select sum(order_cashback(p2.id)) from paid p2 join pools px on px.id = p2.pool_id
                         where p2.order_date = dd.day and p2.parent_id is null and p2.user_id is not null and not p2.cashback_posted and px.status <> 'cancelled'
                           and not exists (select 1 from wallet_entries w2 where w2.order_id = p2.id and w2.reason like 'Delivery cashback%')), 0), 2) as cashback,
        (select count(*) from paid p2 join pools px on px.id = p2.pool_id
          where p2.order_date = dd.day and p2.parent_id is null and p2.user_id is not null and not p2.cashback_posted and px.status <> 'cancelled'
                           and not exists (select 1 from wallet_entries w2 where w2.order_id = p2.id and w2.reason like 'Delivery cashback%') and order_cashback(p2.id) > 0) as cashback_estimated,
        -- Wallet credit given to sort out problems with that day's orders, and credit the team added by hand that day
        round(coalesce((select sum(w.amount) from wallet_entries w join orders o on o.id = w.order_id where o.order_date = dd.day and w.reason like 'Sorted:%'), 0)
            + coalesce((select sum(w.amount) from wallet_entries w where w.order_id is null and w.created_by <> 'system' and (w.created_at at time zone 'utc')::date = dd.day), 0), 2) as credits,
        -- Paystack keeps 1.95% of each online payment (Ghana, cards and mobile money)
        round(coalesce((select sum(coalesce(pp.amount_paid, pp.amount)) * 0.0195 from paystack_payments pp join orders o on o.id = pp.order_id
                         where o.order_date = dd.day and pp.status in ('paid', 'credited')
                           -- update 53: from Settings › Payments "Customers pay the Paystack fee from", the customer pays it, not ChopPool
                           and coalesce(pp.customer_fee, 0) = 0
                           and (o.order_date < (select paystack_fee_from from settings where id = 1)) is not false), 0), 2) as paystack_fees,
        round(coalesce((select sum(w.amount) from wallet_entries w join orders o on o.id = w.order_id where o.order_date = dd.day and w.amount > 0 and (w.reason like 'Refund%' or w.reason like 'Money back%')), 0)
            + coalesce((select sum(refund_amount) from orders where order_date = dd.day and refunded_at is not null), 0), 2) as refunds,
        round(coalesce((select sum(amount) from payouts where payee_type = 'seller' and (created_at at time zone 'utc')::date = dd.day), 0), 2) as paid_vendors,
        round(coalesce((select sum(amount) from payouts where payee_type = 'rider' and (created_at at time zone 'utc')::date = dd.day), 0), 2) as paid_riders
      from days dd) d where d.orders > 0 or d.paid_vendors > 0 or d.paid_riders > 0 or d.refunds > 0 or d.credits <> 0), '[]'::json),
    'vendors', coalesce((select json_agg(x order by x.food desc) from (
      select k.id, k.name, round(sum(f.food), 2) as food, round(sum(f.fee), 2) as fee, round(sum(f.food - f.fee), 2) as earned,
             round(coalesce((select sum(amount) from payouts py where py.kitchen_id = k.id and py.payee_type = 'seller' and (py.created_at at time zone 'utc')::date between p_from and p_to), 0), 2) as paid
        from kitchens k join (select p.kitchen_id, pool_fee(p.id) as fee,
               (select coalesce(sum((coalesce(quote_price, unit_price) + addons_total) * qty), 0) from orders o where o.pool_id = p.id and o.status in ('paid', 'collected')) as food
             from pools p where p.order_date between p_from and p_to and p.status <> 'cancelled') f on f.kitchen_id = k.id
       group by k.id having sum(f.food) > 0) x), '[]'::json),
    'riders', coalesce((select json_agg(x order by x.trips desc) from (
      select r.id, r.name, count(p.id) as deliveries, round(sum(coalesce(p.trip_cost, p.trip_price, pool_trip(p.id))), 2) as trips,
             round(coalesce((select sum(amount) from payouts py where py.rider_id = r.id and py.payee_type = 'rider' and (py.created_at at time zone 'utc')::date between p_from and p_to), 0), 2) as paid
        from riders r join pools p on p.rider_id = r.id and p.order_date between p_from and p_to and p.status = 'delivered'
       group by r.id) x), '[]'::json));
end $function$;

-- ---------- 2. A pool only counts once someone has paid into it ----------
-- committed_at: when the customer finished paying (wallet or Paystack confirmed, or a mobile money transaction ID
-- sent for the team to check). live_at: the first time anyone paid into the pool. Until then the pool is hidden from
-- the building, the vendor and alerts.
alter table orders add column if not exists committed_at timestamptz;
alter table pools add column if not exists live_at timestamptz;

create or replace function order_is_committed(o orders) returns boolean language sql immutable as $$
  select o.status in ('paid', 'collected')
      or (o.status = 'pending' and o.pay_via is distinct from 'paystack' and o.momo_ref is not null and upper(o.momo_ref) <> 'BASKET' and o.pay_issue is null)   -- tray dishes follow the first one
$$;

create or replace function orders_mark_committed() returns trigger language plpgsql as $$
begin
  if new.committed_at is null and order_is_committed(new) then new.committed_at := now(); end if;
  return new;
end $$;
drop trigger if exists zz_orders_committed on orders;
create trigger zz_orders_committed before insert or update on orders for each row execute function orders_mark_committed();

-- The pool goes live with its first payment; the vendor's time to confirm starts then
create or replace function pools_go_live() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.committed_at is not null and (tg_op = 'INSERT' or old.committed_at is null) then
    update pools set live_at = now(), created_at = case when status = 'waiting' then now() else created_at end
     where id = new.pool_id and live_at is null;
  end if;
  return null;
end $$;
drop trigger if exists zz_pools_go_live on orders;
create trigger zz_pools_go_live after insert or update on orders for each row execute function pools_go_live();

-- Existing orders and pools: anything already paid counts from when it was made
update orders o set committed_at = o.created_at where o.committed_at is null and order_is_committed(o);
update pools p set live_at = p.created_at
 where p.live_at is null and exists (select 1 from orders o where o.pool_id = p.id and o.committed_at is not null);

-- Building activity ("someone just ordered"): paid orders only, timed by the payment; uid is a one-way fingerprint
-- of the customer's account so the app never alerts you about your own order
drop view if exists recent_activity;
create view recent_activity as
select left(encode(sha256(convert_to(o.id::text, 'UTF8')), 'hex'), 16) as id,
       o.order_date, o.site_id, o.kitchen_id, o.pool_id, o.item_name, o.qty, o.committed_at as created_at,
       case when o.user_id is not null then left(encode(sha256(convert_to(o.user_id::text, 'UTF8')), 'hex'), 16) end as uid
  from orders o
 where o.status not in ('cancelled', 'quote_requested', 'quoted') and o.committed_at is not null
   and o.committed_at > now() - interval '6 hours';
revoke all on recent_activity from anon, authenticated, public;
grant select on recent_activity to anon, authenticated;

CREATE OR REPLACE FUNCTION public.board_data(p_date date)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  perform housekeeping();
  return json_build_object(
    'pools', coalesce((select json_agg(x) from (select p.id, p.order_date, p.site_id, p.kitchen_id, p.seq, p.status, p.created_at, pool_meals(p.id) as meals,
                                                       case when p.status = 'waiting' then wait_deadline(p.created_at, p.order_date) end as wait_until,
                                                       pool_free(p.id) as free,
                                                       -- update 53: who started it (fingerprint of the first order, like the activity feed)
                                                       (select left(encode(sha256(convert_to(f.id::text, 'UTF8')), 'hex'), 16) from orders f where f.pool_id = p.id and f.parent_id is null order by f.created_at limit 1) as first_fp
                                                  from pools p where p.order_date = p_date and p.status <> 'cancelled' and p.live_at is not null) x), '[]'::json),
    'load', coalesce((select json_object_agg(kitchen_id, meals) from (select kitchen_id, sum(qty)::int as meals from orders
                                                  where order_date = p_date and status <> 'cancelled' group by 1) l), '{}'::json),
    'activity', coalesce((select json_agg(a order by a.created_at desc) from (select * from recent_activity order by created_at desc limit 50) a), '[]'::json),
    'open', coalesce((select json_agg(k.id) from kitchens k where k.active and kitchen_is_open(k.id, p_date)), '[]'::json),
    'off', coalesce((select json_agg(k.id) from kitchens k where k.active and p_date = any(k.paused_dates)
                       and not exists (select 1 from kitchen_days d where d.kitchen_id = k.id and d.order_date = p_date)), '[]'::json));
end $function$;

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
                                                        'photo_url', photo_url, 'icon', icon) order by sort_order, name)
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

CREATE OR REPLACE FUNCTION public.housekeeping()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s settings;
begin
  perform paystack_expire();   -- update 42: unpaid online orders close at cut-off (their wallet part comes back below)
  select * into s from settings where id = 1;

  -- Vendors who didn't confirm in time: confirmed payments come back to the wallet (account holders) or by MoMo (guests)
  with expired as (
    update pools set status = 'cancelled'
    where status = 'waiting' and live_at is not null and now() >= wait_deadline(created_at, order_date)   -- update 53: only pools someone has paid into
    returning id)
  update orders o set status = 'cancelled', cancel_reason = 'The seller did not confirm in time',
                      refund_due = case when o.status in ('paid', 'collected') then greatest(0, order_total(o) - o.wallet_used) else 0 end,
                      refund_needed = (o.momo_ref is not null and not (o.user_id is not null and o.status in ('paid', 'collected')))
  from expired e where o.pool_id = e.id and o.status <> 'cancelled';

  -- Payment never found by the time orders close: cancelled; anything that did arrive (short payment) goes back
  update orders set status = 'cancelled', cancel_reason = 'Payment not received',
                    refund_due = coalesce(amount_received, 0),
                    refund_needed = coalesce(amount_received, 0) > 0 and user_id is null
  where status = 'pending' and pay_issue is not null and (now() at time zone 'utc') >= order_date + s.cutoff;

  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.refund_due, 'Money back: payment was short, code ' || o.code, o.id
  from orders o
  where o.status = 'cancelled' and o.cancel_reason = 'Payment not received' and o.refund_due > 0 and o.user_id is not null and not o.refund_needed
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.reason like 'Money back:%');

  -- Wallet part of any cancelled order goes back to the wallet
  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.wallet_used, 'Refund: ' || coalesce(o.cancel_reason, 'order cancelled'), o.id
  from orders o
  where o.status = 'cancelled' and o.wallet_used > 0 and o.user_id is not null
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.amount > 0 and w.reason like 'Refund:%');

  -- MoMo part of a confirmed payment, for account holders, once (never when ChopPool refunds the MoMo instead)
  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.refund_due, 'Money back: the vendor didn''t confirm, code ' || o.code, o.id
  from orders o
  where o.status = 'cancelled' and o.refund_due > 0 and o.user_id is not null and not o.refund_needed
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.reason like 'Money back:%');

  update orders set status = 'cancelled', cancel_reason = 'Custom order not paid before cut-off'
  where status in ('quote_requested', 'quoted')
    and (now() at time zone 'utc') >= order_date + s.cutoff;

  -- Custom orders: the seller must price in time, and the customer must pay inside the payment window
  update orders o set status = 'cancelled', cancel_reason = 'The seller didn''t price your request in time'
   where o.status = 'quote_requested' and (now() at time zone 'utc') >= o.order_date + s.cutoff - make_interval(mins => s.quote_pay_min);
  update orders set status = 'cancelled', cancel_reason = 'Custom order not paid in time'
   where status = 'quoted' and quote_pay_by is not null and now() > quote_pay_by + interval '30 seconds';

  -- "Got my food" confirms itself a while after handover, unless a problem was reported
  -- Counted from when the rider marks the pool Delivered (or from the code check, whichever came first)
  update orders o set received_at = now(), status = 'collected', collected_at = coalesce(o.collected_at, now()), collected_by = coalesce(o.collected_by, 'auto')
    from pools p
   where p.id = o.pool_id and o.parent_id is null and o.status in ('paid', 'collected') and o.received_at is null and o.problem is null
     and ((p.status = 'delivered' and p.delivered_at is not null and p.delivered_at + make_interval(mins => s.auto_receive_min) <= now())
          or (o.collected_at is not null and o.collected_at + make_interval(mins => s.auto_receive_min) <= now()));
  -- Extra plates in the same bag follow their main order
  update orders c set status = 'collected', collected_at = coalesce(c.collected_at, now()), collected_by = coalesce(c.collected_by, 'with main order')
    from orders m
   where c.parent_id = m.id and c.status = 'paid' and m.received_at is not null;

  -- Cashback: posted once, as a fixed wallet line, when the order is received (or its pool was delivered a while ago).
  -- Orders from before the ledger started keep the old timing (after cut-off) so no balance changes.
  with e as (
    select o.id, o.user_id, o.code, order_cashback(o.id) as cb
      from orders o join pools p on p.id = o.pool_id
     where o.parent_id is null and o.user_id is not null and not o.cashback_posted
       and o.status in ('paid', 'collected') and p.status <> 'cancelled'
       and (o.problem is null or o.problem_resolved_at is not null)
       and ((s.cashback_ledger_from is not null and o.created_at < s.cashback_ledger_from and (now() at time zone 'utc') >= o.order_date + s.cutoff)
            or o.received_at is not null
            or (p.status = 'delivered' and p.delivered_at is not null and p.delivered_at + make_interval(mins => s.auto_receive_min) <= now()))
     for update of o skip locked),
  ins as (
    insert into wallet_entries (user_id, amount, reason, order_id)
    select e.user_id, e.cb, 'Delivery cashback, code ' || e.code, e.id from e where e.cb > 0
      and not exists (select 1 from wallet_entries w where w.order_id = e.id and w.reason like 'Delivery cashback%')
    returning 1)
  update orders set cashback_posted = true where id in (select id from e);
  -- update 53: a pool nobody paid into goes away quietly once orders close and nothing is left in it
  update pools p set status = 'cancelled'
   where p.live_at is null and p.status in ('waiting', 'collecting')
     and (now() at time zone 'utc') >= p.order_date + s.cutoff + interval '15 minutes'
     and not exists (select 1 from orders o where o.pool_id = p.id and o.status <> 'cancelled');
end $function$;


-- ChopPool update 54: customers invite vendors safely (ChopPool sends the link, never the customer); vendors sign in
-- with their phone number and a 4-digit PIN; login codes and invites go by WhatsApp or SMS. Safe to run more than once.

-- ---------- 1. Settings ----------
alter table settings add column if not exists msg_first text not null default 'whatsapp';   -- which channel is tried first
alter table settings drop constraint if exists settings_msg_first_chk;
alter table settings add constraint settings_msg_first_chk check (msg_first in ('whatsapp', 'sms'));
alter table settings add column if not exists wa_ready boolean not null default true;        -- WhatsApp on (also needs WHATSAPP_TOKEN)
alter table settings add column if not exists sms_ready boolean not null default false;      -- switch on once Arkesel approves "ChopPool"
alter table settings add column if not exists msg_reply text;                                -- auto-reply when someone messages the alerts number
alter table settings add column if not exists invites_per_day int not null default 3;        -- new vendors one customer can invite a day

-- ---------- 2. Vendor fields ----------
alter table kitchens add column if not exists phone text;                -- 233XXXXXXXXX, one vendor per number
alter table kitchens add column if not exists invite_status text;        -- pending, sent, team, claimed, declined, merged
alter table kitchens add column if not exists invite_channel text;       -- whatsapp, sms, team
alter table kitchens add column if not exists invite_sent_at timestamptz;
alter table kitchens add column if not exists invite_error text;
alter table kitchens add column if not exists dup_of uuid;               -- possible duplicate of this vendor (team checks)
alter table kitchens add column if not exists wants_wider boolean not null default false;   -- vendor asked to serve other buildings
alter table kitchens add column if not exists setup_help boolean not null default false;    -- vendor asked the team to set up the menu
alter table kitchens add column if not exists suggested_dishes text[];   -- dish names the customer gave (no prices)
alter table kitchens add column if not exists declined_at timestamptz;

create or replace function phone_norm(p text) returns text
language sql immutable as $$
  select case when d ~ '^0[0-9]{9}$' then '233' || substr(d, 2)
              when d ~ '^233[0-9]{9}$' then d
              when d ~ '^[1-9][0-9]{8}$' then '233' || d end
    from (select regexp_replace(coalesce(p, ''), '\D', '', 'g') as d) x;
$$;

-- Existing vendors get their number in the standard form. Two vendors on one number: the oldest keeps it, the others are flagged.
with c as (
  select id, phone_norm(whatsapp) as ph, row_number() over (partition by phone_norm(whatsapp) order by created_at, id) as n,
         first_value(id) over (partition by phone_norm(whatsapp) order by created_at, id) as first_id
    from kitchens where not archived and phone_norm(whatsapp) is not null)
update kitchens k set phone = case when c.n = 1 then c.ph end, dup_of = case when c.n > 1 then c.first_id else k.dup_of end
  from c where k.id = c.id and k.phone is null and not exists (select 1 from kitchens x where x.phone = c.ph);
create unique index if not exists kitchens_phone_uniq on kitchens (phone) where not archived and phone is not null;

-- Vendors the team adds, or whose WhatsApp number changes, keep their sign-in number in step (unless another vendor has it)
create or replace function kitchens_phone_sync() returns trigger
language plpgsql security definer set search_path = public as $$
declare v text;
begin
  if tg_op = 'INSERT' and new.phone is not null then return new; end if;
  if tg_op = 'UPDATE' and new.whatsapp is not distinct from old.whatsapp then return new; end if;
  v := phone_norm(new.whatsapp);
  if v is not null and not exists (select 1 from kitchens x where x.phone = v and not x.archived and x.id <> new.id) then new.phone := v; end if;
  return new;
end $$;
drop trigger if exists kitchens_phone_sync on kitchens;
create trigger kitchens_phone_sync before insert or update of whatsapp on kitchens for each row execute function kitchens_phone_sync();

-- Sign-in secrets: nobody reads this table directly, not even the team
create table if not exists vendor_auth (
  kitchen_id uuid primary key references kitchens(id) on delete cascade,
  invite_code text unique,              -- the setup link ChopPool sends her
  invite_created_at timestamptz,
  invite_used_at timestamptz,
  pin_hash text,
  pin_fails int not null default 0,
  locked_until timestamptz,
  reset_hash text,                      -- "Forgot PIN" code (sha256), 10 minutes
  reset_expires timestamptz,
  reset_tries int not null default 0,
  reset_last_at timestamptz,
  reset_day date,
  reset_count int not null default 0
);
alter table vendor_auth enable row level security;
revoke all on vendor_auth from anon, authenticated;

-- Customers waiting for a vendor (the invite, "Remind", and asking for a vendor from another building)
create table if not exists vendor_waiters (
  kitchen_id uuid not null references kitchens(id) on delete cascade,
  user_id uuid not null,
  site_id uuid references sites(id),
  created_at timestamptz not null default now(),
  reminded_at timestamptz,
  primary key (kitchen_id, user_id)
);
alter table vendor_waiters enable row level security;
drop policy if exists "team reads waiters" on vendor_waiters;
create policy "team reads waiters" on vendor_waiters for select to authenticated using (is_admin());
revoke all on vendor_waiters from anon;
grant select on vendor_waiters to authenticated;

-- Every WhatsApp/SMS ChopPool sends or receives (team only)
create table if not exists msg_log (
  id bigserial primary key,
  created_at timestamptz not null default now(),
  kind text not null,                   -- login_code, vendor_invite, vendor_code, test, inbound, auto_reply
  phone text,
  channel text,                         -- whatsapp, sms, team
  status text not null,                 -- sent, failed, received, delivered, read
  detail text,
  ref text,                             -- WhatsApp message id
  kitchen_id uuid references kitchens(id) on delete set null
);
create index if not exists msg_log_created_idx on msg_log (created_at desc);
create index if not exists msg_log_ref_idx on msg_log (ref) where ref is not null;
alter table msg_log enable row level security;
drop policy if exists "team reads messages" on msg_log;
create policy "team reads messages" on msg_log for select to authenticated using (is_admin());
revoke all on msg_log from anon;
grant select on msg_log to authenticated;

-- ---------- 3. Matching names ----------
-- "Auntie Ama's Kitchen" and "Aunty Ama" are the same name for duplicate checks; "Ama" matches "Ama Waakye"
create or replace function name_words(p text) returns text
language sql immutable as $$
  select trim(regexp_replace(regexp_replace(lower(coalesce(p, '')),
           '\m(auntie|aunty|aunt|mama|maame|ma|sister|sis|madam|mummy|mum|kitchen|kitchens|chop|bar|chopbar|joint|spot|food|foods|restaurant|eatery|canteen|the|and|s)\M', ' ', 'g'),
         '[^a-z0-9]+', ' ', 'g'));
$$;
create or replace function name_key(p text) returns text
language sql immutable as $$ select replace(name_words(p), ' ', ''); $$;
create or replace function name_sim(a text, b text) returns numeric
language plpgsql immutable as $$
declare ka text := name_key(a); kb text := name_key(b); wa text[]; wb text[]; ta text[]; tb text[]; inter int;
begin
  if ka = '' or kb = '' then return 0; end if;
  if ka = kb then return 1; end if;
  if least(length(ka), length(kb)) >= 4 and (strpos(ka, kb) > 0 or strpos(kb, ka) > 0) then return 0.8; end if;
  -- every word of the shorter name is in the longer one ("Ama" / "Ama Waakye")
  wa := array_remove(string_to_array(name_words(a), ' '), ''); wb := array_remove(string_to_array(name_words(b), ' '), '');
  if cardinality(wa) > cardinality(wb) then ta := wa; wa := wb; wb := ta; end if;
  if cardinality(wa) > 0 and wa <@ wb and (select min(length(x)) from unnest(wa) x) >= 3 then return 0.7; end if;
  ka := '  ' || ka || ' '; kb := '  ' || kb || ' ';
  select array_agg(distinct substr(ka, g, 3)) into ta from generate_series(1, length(ka) - 2) g;
  select array_agg(distinct substr(kb, g, 3)) into tb from generate_series(1, length(kb) - 2) g;
  select count(*) into inter from unnest(ta) x where x = any(tb);
  return round(inter::numeric / (cardinality(ta) + cardinality(tb) - inter), 3);
end $$;

-- Vendors near a spot with a similar name
create or replace function vendor_similar(p_name text, p_lat float8, p_lng float8, p_skip uuid default null) returns json
language sql stable security definer set search_path = public as $$
  select json_agg(json_build_object('id', id, 'name', public_name, 'area', address, 'dist', round(d), 'live', live) order by s desc, d)
    from (select k.id, k.public_name, k.address, dist_m(p_lat, p_lng, k.lat, k.lng) as d, name_sim(k.public_name, p_name) as s,
                 (k.active and k.setup_status is null) as live
            from kitchens k
           where not k.archived and k.lat is not null and k.id is distinct from p_skip
             and coalesce(k.invite_status, '') not in ('declined', 'merged')
             and abs(k.lat - p_lat) < 0.01 and abs(k.lng - p_lng) < 0.01
             and dist_m(p_lat, p_lng, k.lat, k.lng) <= 300 and name_sim(k.public_name, p_name) >= 0.5
           order by s desc, d limit 3) x;
$$;
revoke execute on function vendor_similar(text, float8, float8, uuid) from public, anon, authenticated;

-- ---------- 4. Customer invites a vendor ----------
-- Joining a vendor that already exists: count the customer as waiting for her (or asking for her at their building)
create or replace function vendor_join(p_kitchen uuid, p_user uuid, p_site uuid) returns json
language plpgsql security definer set search_path = public as $$
declare k kitchens;
begin
  select * into k from kitchens where id = p_kitchen;
  insert into vendor_waiters (kitchen_id, user_id, site_id) values (k.id, p_user, p_site) on conflict (kitchen_id, user_id) do update set site_id = excluded.site_id;
  if k.setup_status is null and k.active then
    if k.site_id is null or k.site_id = p_site then return json_build_object('result', 'here', 'id', k.id, 'name', k.public_name); end if;
    return json_build_object('result', 'elsewhere', 'id', k.id, 'name', k.public_name);
  end if;
  if k.setup_status is null then return json_build_object('result', 'paused', 'id', k.id, 'name', k.public_name); end if;
  return json_build_object('result', 'invited_already', 'id', k.id, 'name', k.public_name);
end $$;
revoke execute on function vendor_join(uuid, uuid, uuid) from public, anon, authenticated;

create or replace function vendor_invite(p_site uuid, p_name text, p_phone text, p_lat float8, p_lng float8, p_dishes text[],
                                         p_same uuid default null, p_new boolean default false)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare v_uid uuid := auth.uid(); si sites; s settings; k kitchens; v_ph text := phone_norm(p_phone); m json;
  v_dishes text[]; v_dup uuid;
begin
  if v_uid is null then raise exception 'Sign in to invite a vendor.'; end if;
  select * into s from settings where id = 1;
  select * into si from sites where id = p_site and active and status = 'active';
  if not found then raise exception 'Pick your building first.'; end if;
  if p_same is not null then   -- "Yes, that's her"
    select * into k from kitchens where id = p_same and not archived and coalesce(invite_status, '') not in ('declined', 'merged');
    if not found then raise exception 'That vendor is no longer on ChopPool.'; end if;
    return vendor_join(k.id, v_uid, p_site);
  end if;
  if char_length(trim(coalesce(p_name, ''))) < 2 then raise exception 'Add the vendor''s name.'; end if;
  if v_ph is null then raise exception 'Enter the vendor''s 10-digit phone number, like 024 123 4567.'; end if;
  if p_lat is null or p_lng is null or p_lat not between 4 and 12 or p_lng not between -4 and 2 then
    raise exception 'Search for where she cooks, or drop a pin on the map.';
  end if;
  -- Same phone number: it's the same vendor
  select * into k from kitchens where phone = v_ph and not archived;
  if found then
    if k.invite_status = 'declined' then
      if k.declined_at > now() - interval '30 days' then
        raise exception 'This vendor asked not to be invited for now. You can invite her again from %.', to_char(k.declined_at + interval '30 days', 'FMDD Mon');
      end if;
      update kitchens set invite_status = 'pending', invite_channel = null, invite_sent_at = null, invite_error = null, declined_at = null,
                          added_by = v_uid, site_id = p_site where id = k.id;
      update vendor_auth set invite_code = encode(gen_random_bytes(9), 'hex'), invite_created_at = now(), invite_used_at = null where kitchen_id = k.id;
      insert into vendor_waiters (kitchen_id, user_id, site_id) values (k.id, v_uid, p_site) on conflict (kitchen_id, user_id) do update set site_id = excluded.site_id, created_at = now();
      return json_build_object('result', 'invited', 'id', k.id, 'name', k.public_name);
    end if;
    return vendor_join(k.id, v_uid, p_site);
  end if;
  -- A similar name close by: ask the customer first
  m := vendor_similar(p_name, p_lat, p_lng);
  if m is not null and not coalesce(p_new, false) then return json_build_object('result', 'similar', 'matches', m); end if;
  if m is not null then v_dup := (m -> 0 ->> 'id')::uuid; end if;
  -- Limits
  if (select count(*) from kitchens where added_by = v_uid and added_by_customer and created_at > now() - interval '1 day') >= coalesce(s.invites_per_day, 3) then
    raise exception 'You can invite % new vendors a day. Try again tomorrow.', coalesce(s.invites_per_day, 3);
  end if;
  if (select count(*) from kitchens where site_id = p_site and added_by_customer and created_at > now() - interval '1 day') >= 10 then
    raise exception 'Too many vendors were invited here today. Ask the ChopPool team to help.';
  end if;
  select array_agg(d) into v_dishes from (
    select distinct on (lower(trim(x))) left(trim(x), 40) as d from unnest(coalesce(p_dishes, '{}')) x where char_length(trim(x)) >= 2 limit 8) t;
  begin
    insert into kitchens (name, public_name, whatsapp, phone, capacity, site_id, added_by_customer, added_by, lat, lng, active,
                          setup_status, invite_status, suggested_dishes, dup_of)
    values (left(trim(p_name), 60), left(trim(p_name), 60), '0' || substr(v_ph, 4), v_ph, 30, p_site, true, v_uid, p_lat, p_lng, false,
            'draft', 'pending', v_dishes, v_dup)
    returning * into k;
  exception when unique_violation then   -- someone invited the same number a moment ago
    select * into k from kitchens where phone = v_ph and not archived;
    return vendor_join(k.id, v_uid, p_site);
  end;
  insert into vendor_auth (kitchen_id, invite_code, invite_created_at) values (k.id, encode(gen_random_bytes(9), 'hex'), now());
  insert into vendor_waiters (kitchen_id, user_id, site_id) values (k.id, v_uid, p_site) on conflict do nothing;
  return json_build_object('result', 'invited', 'id', k.id, 'name', k.public_name);
end $$;
revoke execute on function vendor_invite(uuid, text, text, float8, float8, text[], uuid, boolean) from public, anon;
grant execute on function vendor_invite(uuid, text, text, float8, float8, text[], uuid, boolean) to authenticated;

-- The old "Add a vendor" gave the customer the vendor's link. Closed: an old copy of the app asks to be refreshed.
create or replace function add_vendor(p_site uuid, p_name text, p_whatsapp text, p_items jsonb, p_lat float8 default null, p_lng float8 default null)
returns json language plpgsql security definer set search_path = public as $$
begin
  raise exception 'ChopPool has been updated. Close the app, open it again, then invite the vendor.';
end $$;

-- The customer's vendors that aren't live yet (the "Waiting for…" cards)
create or replace function my_vendor_invites() returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object(
           'id', k.id, 'name', k.public_name, 'invited_at', w.created_at, 'reminded_at', w.reminded_at,
           'status', case when k.invite_status = 'declined' then 'declined' when k.setup_status = 'submitted' then 'checking'
                          when k.invite_status = 'claimed' or k.setup_status = 'returned' then 'setting_up' else 'invited' end,
           'waiting', (select count(*) from vendor_waiters x where x.kitchen_id = k.id)) order by w.created_at desc), '[]'::json)
    from vendor_waiters w join kitchens k on k.id = w.kitchen_id
   where w.user_id = auth.uid() and not k.archived and k.setup_status is not null;
$$;
revoke execute on function my_vendor_invites() from public, anon;
grant execute on function my_vendor_invites() to authenticated;

-- "Remind": goes to the ChopPool team only (once a day per customer). Nothing is sent to the vendor.
create or replace function vendor_remind(p_kitchen uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  update vendor_waiters set reminded_at = now()
   where kitchen_id = p_kitchen and user_id = auth.uid() and (reminded_at is null or reminded_at < now() - interval '20 hours');
  if not found then
    if exists (select 1 from vendor_waiters where kitchen_id = p_kitchen and user_id = auth.uid()) then
      raise exception 'You''ve already reminded us today. We''re on it.';
    end if;
    raise exception 'You''re not waiting for this vendor.';
  end if;
end $$;
revoke execute on function vendor_remind(uuid) from public, anon;
grant execute on function vendor_remind(uuid) to authenticated;

create or replace function vendor_wait_stop(p_kitchen uuid) returns void
language sql security definer set search_path = public as $$
  delete from vendor_waiters where kitchen_id = p_kitchen and user_id = auth.uid();
$$;
revoke execute on function vendor_wait_stop(uuid) from public, anon;
grant execute on function vendor_wait_stop(uuid) to authenticated;

-- ---------- 5. Vendor: open the link, set a PIN, sign in ----------
-- The link from ChopPool works until she has set her PIN (so she can come back to finish), then only phone + PIN.
create or replace function vendor_claim(p_code text) returns json
language plpgsql security definer set search_path = public as $$
declare a vendor_auth; k kitchens;
begin
  select * into a from vendor_auth where invite_code = p_code and coalesce(p_code, '') <> '';
  if not found then raise exception 'This link isn''t valid. If you''ve set up before, sign in with your phone number and PIN.'; end if;
  select * into k from kitchens where id = a.kitchen_id;
  if k.archived or coalesce(k.invite_status, '') in ('declined', 'merged') then raise exception 'This link isn''t valid any more. Ask ChopPool for a new one.'; end if;
  if a.invite_used_at is not null and a.pin_hash is not null then
    raise exception 'This link has already been used. Sign in with your phone number and PIN.';
  end if;
  if a.invite_created_at < now() - interval '30 days' then raise exception 'This link has expired. Ask ChopPool for a new one.'; end if;
  update vendor_auth set invite_used_at = coalesce(invite_used_at, now()) where kitchen_id = k.id;
  if k.invite_status in ('pending', 'sent', 'team') then update kitchens set invite_status = 'claimed' where id = k.id; end if;
  return json_build_object('token', k.token, 'name', k.public_name, 'status', coalesce(k.setup_status, 'live'), 'has_pin', a.pin_hash is not null);
end $$;
revoke execute on function vendor_claim(text) from public;
grant execute on function vendor_claim(text) to anon, authenticated;

-- "Not interested": no more invites to her number for 30 days
create or replace function vendor_decline(p_code text) returns void
language plpgsql security definer set search_path = public as $$
declare a vendor_auth;
begin
  select * into a from vendor_auth where invite_code = p_code and coalesce(p_code, '') <> '';
  if not found then raise exception 'This link isn''t valid.'; end if;
  update kitchens set invite_status = 'declined', declined_at = now() where id = a.kitchen_id and setup_status is not null;
  update vendor_auth set invite_used_at = now() where kitchen_id = a.kitchen_id;
end $$;
revoke execute on function vendor_decline(text) from public;
grant execute on function vendor_decline(text) to anon, authenticated;

create or replace function pin_ok(p text) returns boolean
language sql immutable as $$
  select p ~ '^\d{4}$' and p !~ '^(\d)\1{3}$' and p not in ('1234', '2345', '3456', '4567', '5678', '6789', '4321', '9876', '0123', '1212', '2580');
$$;

create or replace function vendor_set_pin(p_token text, p_pin text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare k kitchens;
begin
  select * into k from kitchens where token = p_token and not archived;
  if not found then raise exception 'This link is not valid. Ask ChopPool for a new one.'; end if;
  if coalesce(p_pin, '') !~ '^\d{4}$' then raise exception 'Choose a 4-digit PIN.'; end if;
  if not pin_ok(p_pin) then raise exception 'Pick a PIN that''s harder to guess than %.', p_pin; end if;
  insert into vendor_auth (kitchen_id) values (k.id) on conflict do nothing;
  update vendor_auth set pin_hash = crypt(p_pin, gen_salt('bf', 8)), pin_fails = 0, locked_until = null, invite_used_at = coalesce(invite_used_at, now())
   where kitchen_id = k.id;
end $$;
revoke execute on function vendor_set_pin(text, text) from public;
grant execute on function vendor_set_pin(text, text) to anon, authenticated;

-- Phone + PIN. Returns {token} or {error}: wrong tries must be counted, so this never raises on a wrong PIN.
create or replace function vendor_login(p_phone text, p_pin text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare k kitchens; a vendor_auth; v_ph text := phone_norm(p_phone);
begin
  select * into k from kitchens where phone = v_ph and not archived and coalesce(invite_status, '') not in ('declined', 'merged');
  if not found then return json_build_object('error', 'Wrong phone number or PIN.'); end if;
  select * into a from vendor_auth where kitchen_id = k.id for update;
  if not found or a.pin_hash is null then return json_build_object('error', 'You haven''t set a PIN yet. Tap Forgot PIN to get a code.'); end if;
  if a.locked_until > now() then return json_build_object('error', 'Too many wrong tries. Wait 15 minutes, or tap Forgot PIN.'); end if;
  if crypt(coalesce(p_pin, ''), a.pin_hash) <> a.pin_hash then
    update vendor_auth set pin_fails = case when pin_fails + 1 >= 5 then 0 else pin_fails + 1 end,
                           locked_until = case when pin_fails + 1 >= 5 then now() + interval '15 minutes' else locked_until end
     where kitchen_id = k.id;
    return json_build_object('error', 'Wrong phone number or PIN.');
  end if;
  update vendor_auth set pin_fails = 0, locked_until = null where kitchen_id = k.id;
  return json_build_object('token', k.token, 'name', k.public_name, 'status', coalesce(k.setup_status, 'live'));
end $$;
revoke execute on function vendor_login(text, text) from public;
grant execute on function vendor_login(text, text) to anon, authenticated;

-- Forgot PIN: the sms function sends the code; this checks it and sets the new PIN. Returns {token} or {error}.
create or replace function vendor_reset_pin(p_phone text, p_code text, p_pin text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare k kitchens; a vendor_auth; v_ph text := phone_norm(p_phone);
begin
  select * into k from kitchens where phone = v_ph and not archived and coalesce(invite_status, '') not in ('declined', 'merged');
  if not found then return json_build_object('error', 'That code isn''t right. Ask for a new one.'); end if;
  select * into a from vendor_auth where kitchen_id = k.id for update;
  if not found or a.reset_hash is null or a.reset_expires < now() then return json_build_object('error', 'That code has expired. Ask for a new one.'); end if;
  if a.reset_tries >= 5 then return json_build_object('error', 'Too many wrong tries. Ask for a new code.'); end if;
  if encode(digest(coalesce(p_code, ''), 'sha256'), 'hex') <> a.reset_hash then
    update vendor_auth set reset_tries = reset_tries + 1 where kitchen_id = k.id;
    return json_build_object('error', 'That code isn''t right. Check the message and try again.');
  end if;
  if coalesce(p_pin, '') !~ '^\d{4}$' then return json_build_object('error', 'Choose a 4-digit PIN.'); end if;
  if not pin_ok(p_pin) then return json_build_object('error', 'Pick a PIN that''s harder to guess.'); end if;
  update vendor_auth set pin_hash = crypt(p_pin, gen_salt('bf', 8)), pin_fails = 0, locked_until = null, reset_hash = null, reset_expires = null,
                         reset_tries = 0, invite_used_at = coalesce(invite_used_at, now())
   where kitchen_id = k.id;
  return json_build_object('token', k.token, 'name', k.public_name, 'status', coalesce(k.setup_status, 'live'));
end $$;
revoke execute on function vendor_reset_pin(text, text, text) from public;
grant execute on function vendor_reset_pin(text, text, text) to anon, authenticated;

-- What the vendor's phone needs to open the right screen
create or replace function vendor_me(p_token text) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('name', k.public_name, 'status', case when k.setup_status is not null then k.setup_status when k.active then 'live' else 'paused' end,
                           'note', k.setup_note, 'has_pin', a.pin_hash is not null)
    from kitchens k left join vendor_auth a on a.kitchen_id = k.id
   where k.token = p_token and not k.archived and coalesce(k.invite_status, '') not in ('declined', 'merged');
$$;
revoke execute on function vendor_me(text) from public;
grant execute on function vendor_me(text) to anon, authenticated;

-- The setup form also shows the customer's dish names, the vendor's phone and her choices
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
    'has_pin', exists (select 1 from vendor_auth a where a.kitchen_id = k.id and a.pin_hash is not null),
    'items', coalesce((select json_agg(json_build_object('id', i.id, 'name', i.name, 'price', i.price, 'addons', i.addons, 'icon', i.icon) order by i.sort_order, i.name)
                       from menu_items i where i.kitchen_id = k.id), '[]'::json));
end $$;

-- "Also serve other buildings nearby" and "Set it up for me"
create or replace function vendor_setup_extra(p_token text, p_wider boolean, p_help boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  update kitchens set wants_wider = coalesce(p_wider, wants_wider), setup_help = coalesce(p_help, setup_help)
   where token = p_token and not archived and setup_status is not null;
  if not found then raise exception 'Your page is already live. Open your vendor page to make changes.'; end if;
end $$;
revoke execute on function vendor_setup_extra(text, boolean, boolean) from public;
grant execute on function vendor_setup_extra(text, boolean, boolean) to anon, authenticated;

-- ---------- 6. Team ----------
-- A new setup link to send by hand (WhatsApp/SMS failed, or she lost it). The old link stops working.
create or replace function admin_vendor_link(p_kitchen uuid) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare v_code text := encode(gen_random_bytes(9), 'hex');
begin
  if not is_admin() then raise exception 'Only the ChopPool team can do this.'; end if;
  if not exists (select 1 from kitchens where id = p_kitchen and not archived) then raise exception 'Vendor not found.'; end if;
  insert into vendor_auth (kitchen_id, invite_code, invite_created_at) values (p_kitchen, v_code, now())
  on conflict (kitchen_id) do update set invite_code = v_code, invite_created_at = now(), invite_used_at = null;
  update kitchens set invite_status = case when invite_status in ('pending', 'declined') or invite_status is null then 'team' else invite_status end,
                      invite_channel = 'team', invite_sent_at = now(), declined_at = null
   where id = p_kitchen and setup_status is not null;
  return v_code;
end $$;
revoke execute on function admin_vendor_link(uuid) from public, anon;
grant execute on function admin_vendor_link(uuid) to authenticated;

-- A duplicate that isn't live yet: its waiting customers move to the real vendor, then it's archived
create or replace function admin_vendor_merge(p_from uuid, p_into uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Only the ChopPool team can do this.'; end if;
  if p_from = p_into then raise exception 'Pick a different vendor.'; end if;
  if not exists (select 1 from kitchens where id = p_from and setup_status is not null and not archived) then raise exception 'Only a vendor that isn''t live yet can be merged.'; end if;
  if not exists (select 1 from kitchens where id = p_into and not archived) then raise exception 'Vendor not found.'; end if;
  if exists (select 1 from orders where kitchen_id = p_from) then raise exception 'This vendor has orders, so it can''t be merged.'; end if;
  insert into vendor_waiters (kitchen_id, user_id, site_id, created_at, reminded_at)
    select p_into, user_id, site_id, created_at, reminded_at from vendor_waiters where kitchen_id = p_from
    on conflict (kitchen_id, user_id) do nothing;
  delete from vendor_waiters where kitchen_id = p_from;
  update kitchens set archived = true, active = false, invite_status = 'merged', phone = null where id = p_from;
  update kitchens set dup_of = null where dup_of = p_from or id = p_into;
end $$;
revoke execute on function admin_vendor_merge(uuid, uuid) from public, anon;
grant execute on function admin_vendor_merge(uuid, uuid) to authenticated;

create or replace function admin_vendor_not_dup(p_kitchen uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Only the ChopPool team can do this.'; end if;
  update kitchens set dup_of = null where id = p_kitchen;
end $$;
revoke execute on function admin_vendor_not_dup(uuid) from public, anon;
grant execute on function admin_vendor_not_dup(uuid) to authenticated;

-- Customers waiting for a vendor hear when she's live (bell, and push when the app sends it)
create or replace function vendor_tell_waiters(p_kitchen uuid) returns int
language plpgsql security definer set search_path = public as $$
declare k kitchens; n int;
begin
  select * into k from kitchens where id = p_kitchen;
  insert into notifications (user_id, title, body, url, tag, type)
    select w.user_id, k.public_name || ' is on ChopPool', 'You can now order from her. Find her under Vendors.', '/#kitchens', 'vendor-live-' || k.id, 'vendor_live'
      from vendor_waiters w
     where w.kitchen_id = k.id and (k.site_id is null or w.site_id = k.site_id or w.site_id is null)
       and not exists (select 1 from notifications x where x.user_id = w.user_id and x.tag = 'vendor-live-' || k.id);
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function vendor_tell_waiters(uuid) from public, anon, authenticated;

-- Approve (optionally for every building) or send back
drop function if exists admin_vendor_review(uuid, boolean, text);
create or replace function admin_vendor_review(p_kitchen uuid, p_ok boolean, p_note text, p_all_sites boolean default false) returns void
language plpgsql security definer set search_path = public as $$
declare k kitchens;
begin
  if not is_admin() then raise exception 'Only the ChopPool team can do this.'; end if;
  select * into k from kitchens where id = p_kitchen for update;
  if not found or k.setup_status is null then raise exception 'This vendor form isn''t waiting for review.'; end if;
  if p_ok then
    if k.setup_status <> 'submitted' then raise exception 'The vendor hasn''t submitted their form yet.'; end if;
    update kitchens set setup_status = null, setup_note = null, active = true, setup_help = false,
                        invite_status = case when invite_status is null then null else 'claimed' end,
                        site_id = case when coalesce(p_all_sites, false) then null else site_id end,
                        wants_wider = case when coalesce(p_all_sites, false) then false else wants_wider end
     where id = k.id;
    perform vendor_tell_waiters(k.id);
  else
    if char_length(trim(coalesce(p_note, ''))) < 3 then raise exception 'Say what they should change.'; end if;
    update kitchens set setup_status = 'returned', setup_note = left(trim(p_note), 300) where id = k.id;
  end if;
end $$;
revoke execute on function admin_vendor_review(uuid, boolean, text, boolean) from public, anon;
grant execute on function admin_vendor_review(uuid, boolean, text, boolean) to authenticated;

-- Customers at another building want a live vendor: let her serve every building, or clear the requests
create or replace function admin_vendor_open_all(p_kitchen uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Only the ChopPool team can do this.'; end if;
  update kitchens set site_id = null, wants_wider = false where id = p_kitchen and not archived;
  if not found then raise exception 'Vendor not found.'; end if;
  perform vendor_tell_waiters(p_kitchen);
end $$;
revoke execute on function admin_vendor_open_all(uuid) from public, anon;
grant execute on function admin_vendor_open_all(uuid) to authenticated;

create or replace function admin_vendor_requests_clear(p_kitchen uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Only the ChopPool team can do this.'; end if;
  delete from vendor_waiters w using kitchens k
   where w.kitchen_id = p_kitchen and k.id = w.kitchen_id and k.setup_status is null and k.site_id is not null and w.site_id is distinct from k.site_id;
  update kitchens set wants_wider = false where id = p_kitchen;
end $$;
revoke execute on function admin_vendor_requests_clear(uuid) from public, anon;
grant execute on function admin_vendor_requests_clear(uuid) to authenticated;


-- ChopPool update 55: one vendor, several branches. The owner's phone number and PIN sign in to all her branches;
-- each branch has its own location, menu, days and (optionally) its own phone for riders. Safe to run more than once.

alter table kitchens add column if not exists parent_id uuid references kitchens(id) on delete set null;   -- set = a branch of that vendor
create index if not exists kitchens_parent_idx on kitchens (parent_id) where parent_id is not null;

-- Branches don't take the sign-in number (the owner has it), even when the branch phone is a different number
create or replace function kitchens_phone_sync() returns trigger
language plpgsql security definer set search_path = public as $$
declare v text;
begin
  if new.parent_id is not null then new.phone := null; return new; end if;
  if tg_op = 'INSERT' and new.phone is not null then return new; end if;
  if tg_op = 'UPDATE' and new.whatsapp is not distinct from old.whatsapp and new.parent_id is not distinct from old.parent_id then return new; end if;
  v := phone_norm(new.whatsapp);
  if v is not null and not exists (select 1 from kitchens x where x.phone = v and not x.archived and x.id <> new.id) then new.phone := v; end if;
  return new;
end $$;
drop trigger if exists kitchens_phone_sync on kitchens;
create trigger kitchens_phone_sync before insert or update of whatsapp, parent_id on kitchens for each row execute function kitchens_phone_sync();

-- A new branch copies the owner's menu, days, payout and details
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
  insert into menu_items (kitchen_id, name, price, addons, active, icon, sort_order)
    select k.id, name, price, addons, active, icon, sort_order from menu_items where kitchen_id = m.id and active;
  insert into vendor_auth (kitchen_id, invite_code, invite_created_at) values (k.id, encode(gen_random_bytes(9), 'hex'), now());
  return k;
end $$;
revoke execute on function vendor_branch_new(uuid, float8, float8, uuid, uuid, text) from public, anon, authenticated;


create or replace function vendor_similar(p_name text, p_lat float8, p_lng float8, p_skip uuid default null) returns json
language sql stable security definer set search_path = public as $$
  select json_agg(json_build_object('id', id, 'name', public_name, 'area', address, 'dist', round(d), 'live', live) order by s desc, d)
    from (select k.id, k.public_name, k.address, dist_m(p_lat, p_lng, k.lat, k.lng) as d, name_sim(k.public_name, p_name) as s,
                 (k.active and k.setup_status is null) as live
            from kitchens k
           where not k.archived and k.lat is not null and k.id is distinct from p_skip
             and coalesce(k.invite_status, '') not in ('declined', 'merged', 'not_mine')
             and abs(k.lat - p_lat) < 0.01 and abs(k.lng - p_lng) < 0.01
             and dist_m(p_lat, p_lng, k.lat, k.lng) <= 300 and name_sim(k.public_name, p_name) >= 0.5
           order by s desc, d limit 3) x;
$$;
revoke execute on function vendor_similar(text, float8, float8, uuid) from public, anon, authenticated;

-- ---------- Customer: the same number far away may be another branch ----------
drop function if exists vendor_invite(uuid, text, text, float8, float8, text[], uuid, boolean);
create or replace function vendor_invite(p_site uuid, p_name text, p_phone text, p_lat float8, p_lng float8, p_dishes text[],
                                         p_same uuid default null, p_new boolean default false, p_branch boolean default null)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare v_uid uuid := auth.uid(); si sites; s settings; k kitchens; n kitchens; v_ph text := phone_norm(p_phone); m json;
  v_dishes text[]; v_dup uuid; v_dist float8;
begin
  if v_uid is null then raise exception 'Sign in to invite a vendor.'; end if;
  select * into s from settings where id = 1;
  select * into si from sites where id = p_site and active and status = 'active';
  if not found then raise exception 'Pick your building first.'; end if;
  if p_same is not null then   -- "Yes, that's her"
    select * into k from kitchens where id = p_same and not archived and coalesce(invite_status, '') not in ('declined', 'merged', 'not_mine');
    if not found then raise exception 'That vendor is no longer on ChopPool.'; end if;
    return vendor_join(k.id, v_uid, p_site);
  end if;
  if char_length(trim(coalesce(p_name, ''))) < 2 then raise exception 'Add the vendor''s name.'; end if;
  if v_ph is null then raise exception 'Enter the vendor''s 10-digit phone number, like 024 123 4567.'; end if;
  if p_lat is null or p_lng is null or p_lat not between 4 and 12 or p_lng not between -4 and 2 then
    raise exception 'Search for where she cooks, or drop a pin on the map.';
  end if;
  -- Same phone number: the same vendor (one of her branches, or a new branch of hers)
  select * into k from kitchens where phone = v_ph and not archived;
  if found then
    if k.invite_status = 'declined' then
      if k.declined_at > now() - interval '30 days' then
        raise exception 'This vendor asked not to be invited for now. You can invite her again from %.', to_char(k.declined_at + interval '30 days', 'FMDD Mon');
      end if;
      update kitchens set invite_status = 'pending', invite_channel = null, invite_sent_at = null, invite_error = null, declined_at = null,
                          added_by = v_uid, site_id = p_site where id = k.id;
      update vendor_auth set invite_code = encode(gen_random_bytes(9), 'hex'), invite_created_at = now(), invite_used_at = null where kitchen_id = k.id;
      insert into vendor_waiters (kitchen_id, user_id, site_id) values (k.id, v_uid, p_site) on conflict (kitchen_id, user_id) do update set site_id = excluded.site_id, created_at = now();
      return json_build_object('result', 'invited', 'id', k.id, 'name', k.public_name);
    end if;
    if k.setup_status is not null or k.lat is null then return vendor_join(k.id, v_uid, p_site); end if;   -- not live yet: nothing to branch from
    -- her branch nearest the pin
    select x.* into n from kitchens x where (x.id = k.id or x.parent_id = k.id) and not x.archived and x.lat is not null
       and coalesce(x.invite_status, '') not in ('declined', 'merged', 'not_mine')
     order by dist_m(p_lat, p_lng, x.lat, x.lng) limit 1;
    v_dist := dist_m(p_lat, p_lng, n.lat, n.lng);
    if v_dist <= 300 then return vendor_join(n.id, v_uid, p_site); end if;
    if p_branch is null then   -- ask the customer first
      return json_build_object('result', 'branch_q', 'id', n.id, 'name', k.public_name,
        'area', coalesce(nullif(n.address, ''), (select name from sites where id = n.site_id), 'another area'), 'dist', round(v_dist));
    end if;
    if not p_branch then   -- "No": probably a wrong number; the team checks
      raise exception 'That number belongs to another vendor on ChopPool. Check the number, or ask the ChopPool team to help.';
    end if;
    if (select count(*) from kitchens where added_by = v_uid and added_by_customer and created_at > now() - interval '1 day') >= coalesce(s.invites_per_day, 3) then
      raise exception 'You can invite % new vendors a day. Try again tomorrow.', coalesce(s.invites_per_day, 3);
    end if;
    n := vendor_branch_new(k.id, p_lat, p_lng, p_site, v_uid, 'pending');
    update kitchens set suggested_dishes = (select array_agg(left(trim(x), 40)) from unnest(coalesce(p_dishes, '{}')) x where char_length(trim(x)) >= 2) where id = n.id;
    insert into vendor_waiters (kitchen_id, user_id, site_id) values (n.id, v_uid, p_site) on conflict do nothing;
    return json_build_object('result', 'branch_asked', 'id', n.id, 'name', k.public_name);
  end if;
  -- A similar name close by: ask the customer first
  m := vendor_similar(p_name, p_lat, p_lng);
  if m is not null and not coalesce(p_new, false) then return json_build_object('result', 'similar', 'matches', m); end if;
  if m is not null then v_dup := (m -> 0 ->> 'id')::uuid; end if;
  if (select count(*) from kitchens where added_by = v_uid and added_by_customer and created_at > now() - interval '1 day') >= coalesce(s.invites_per_day, 3) then
    raise exception 'You can invite % new vendors a day. Try again tomorrow.', coalesce(s.invites_per_day, 3);
  end if;
  if (select count(*) from kitchens where site_id = p_site and added_by_customer and created_at > now() - interval '1 day') >= 10 then
    raise exception 'Too many vendors were invited here today. Ask the ChopPool team to help.';
  end if;
  select array_agg(d) into v_dishes from (
    select distinct on (lower(trim(x))) left(trim(x), 40) as d from unnest(coalesce(p_dishes, '{}')) x where char_length(trim(x)) >= 2 limit 8) t;
  begin
    insert into kitchens (name, public_name, whatsapp, phone, capacity, site_id, added_by_customer, added_by, lat, lng, active,
                          setup_status, invite_status, suggested_dishes, dup_of)
    values (left(trim(p_name), 60), left(trim(p_name), 60), '0' || substr(v_ph, 4), v_ph, 30, p_site, true, v_uid, p_lat, p_lng, false,
            'draft', 'pending', v_dishes, v_dup)
    returning * into k;
  exception when unique_violation then
    select * into k from kitchens where phone = v_ph and not archived;
    return vendor_join(k.id, v_uid, p_site);
  end;
  insert into vendor_auth (kitchen_id, invite_code, invite_created_at) values (k.id, encode(gen_random_bytes(9), 'hex'), now());
  insert into vendor_waiters (kitchen_id, user_id, site_id) values (k.id, v_uid, p_site) on conflict do nothing;
  return json_build_object('result', 'invited', 'id', k.id, 'name', k.public_name);
end $$;
revoke execute on function vendor_invite(uuid, text, text, float8, float8, text[], uuid, boolean, boolean) from public, anon;
grant execute on function vendor_invite(uuid, text, text, float8, float8, text[], uuid, boolean, boolean) to authenticated;

-- Waiting cards: a branch request says so
create or replace function my_vendor_invites() returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object(
           'id', k.id, 'name', k.public_name, 'invited_at', w.created_at, 'reminded_at', w.reminded_at, 'branch', k.parent_id is not null,
           'status', case when k.invite_status in ('declined', 'not_mine') then 'declined' when k.setup_status = 'submitted' then 'checking'
                          when k.invite_status = 'claimed' or k.setup_status = 'returned' then 'setting_up' else 'invited' end,
           'waiting', (select count(*) from vendor_waiters x where x.kitchen_id = k.id)) order by w.created_at desc), '[]'::json)
    from vendor_waiters w join kitchens k on k.id = w.kitchen_id
   where w.user_id = auth.uid() and not k.archived and k.setup_status is not null;
$$;

-- ---------- The owner confirms a branch from the link ----------
create or replace function vendor_claim(p_code text) returns json
language plpgsql security definer set search_path = public as $$
declare a vendor_auth; k kitchens; m kitchens;
begin
  select * into a from vendor_auth where invite_code = p_code and coalesce(p_code, '') <> '';
  if not found then raise exception 'This link isn''t valid. If you''ve set up before, sign in with your phone number and PIN.'; end if;
  select * into k from kitchens where id = a.kitchen_id;
  if k.archived or coalesce(k.invite_status, '') in ('declined', 'merged', 'not_mine') then raise exception 'This link isn''t valid any more. Ask ChopPool for a new one.'; end if;
  if a.invite_created_at < now() - interval '30 days' then raise exception 'This link has expired. Ask ChopPool for a new one.'; end if;
  if k.parent_id is not null then   -- a branch: works until the branch is live
    if k.setup_status is null then raise exception 'This branch is already on ChopPool. Sign in with your phone number and PIN.'; end if;
    select * into m from kitchens where id = k.parent_id;
    update vendor_auth set invite_used_at = coalesce(invite_used_at, now()) where kitchen_id = k.id;
    return json_build_object('token', k.token, 'name', m.public_name, 'status', k.setup_status, 'branch', true, 'claimed', k.invite_status = 'claimed',
      'lat', k.lat, 'lng', k.lng, 'near', (select name from sites where id = k.site_id));
  end if;
  if a.invite_used_at is not null and a.pin_hash is not null then
    raise exception 'This link has already been used. Sign in with your phone number and PIN.';
  end if;
  update vendor_auth set invite_used_at = coalesce(invite_used_at, now()) where kitchen_id = k.id;
  if k.invite_status in ('pending', 'sent', 'team') then update kitchens set invite_status = 'claimed' where id = k.id; end if;
  return json_build_object('token', k.token, 'name', k.public_name, 'status', coalesce(k.setup_status, 'live'), 'has_pin', a.pin_hash is not null);
end $$;

-- "Yes, add this branch" / "That's not mine"
create or replace function vendor_branch_answer(p_code text, p_mine boolean) returns void
language plpgsql security definer set search_path = public as $$
declare a vendor_auth; k kitchens;
begin
  select * into a from vendor_auth where invite_code = p_code and coalesce(p_code, '') <> '';
  select * into k from kitchens where id = a.kitchen_id and parent_id is not null and setup_status is not null and not archived;
  if not found then raise exception 'This link isn''t valid any more.'; end if;
  update kitchens set invite_status = case when p_mine then 'claimed' else 'not_mine' end where id = k.id;
end $$;
revoke execute on function vendor_branch_answer(text, boolean) from public;
grant execute on function vendor_branch_answer(text, boolean) to anon, authenticated;

-- The owner's branches (only with the owner's own token: that's what she signs in with)
create or replace function vendor_branches(p_token text) returns json
language sql stable security definer set search_path = public as $$
  select json_agg(json_build_object('id', x.id, 'name', x.public_name, 'token', x.token, 'main', x.parent_id is null,
           'area', coalesce(nullif(x.address, ''), (select name from sites where id = x.site_id)),
           'status', case when x.setup_status is not null then x.setup_status when x.active then 'live' else 'paused' end)
         order by x.parent_id nulls first, x.created_at)
    from kitchens m join kitchens x on (x.id = m.id or x.parent_id = m.id)
   where m.token = p_token and m.parent_id is null and not m.archived and not x.archived
     and coalesce(x.invite_status, '') not in ('declined', 'merged', 'not_mine');
$$;
revoke execute on function vendor_branches(text) from public;
grant execute on function vendor_branches(text) to anon, authenticated;

-- She adds a branch herself: menu, days and payout copied; she sets the spot
create or replace function vendor_branch_add(p_token text, p_lat float8, p_lng float8) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare m kitchens; k kitchens;
begin
  select * into m from kitchens where token = p_token and parent_id is null and not archived and setup_status is null;
  if not found then raise exception 'Open your main page to add a branch.'; end if;
  if p_lat is null or p_lng is null or p_lat not between 4 and 12 or p_lng not between -4 and 2 then raise exception 'Show where this branch is on the map.'; end if;
  if exists (select 1 from kitchens x where (x.id = m.id or x.parent_id = m.id) and not x.archived and x.lat is not null and dist_m(p_lat, p_lng, x.lat, x.lng) <= 100) then
    raise exception 'You already have a branch at that spot.';
  end if;
  k := vendor_branch_new(m.id, p_lat, p_lng, m.site_id, null, 'claimed');
  return k.token;
end $$;
revoke execute on function vendor_branch_add(text, float8, float8) from public;
grant execute on function vendor_branch_add(text, float8, float8) to anon, authenticated;

-- The setup form knows it's a branch (no PIN step; the owner's PIN signs in)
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
    'items', coalesce((select json_agg(json_build_object('id', i.id, 'name', i.name, 'price', i.price, 'addons', i.addons, 'icon', i.icon) order by i.sort_order, i.name)
                       from menu_items i where i.kitchen_id = k.id), '[]'::json));
end $$;

create or replace function vendor_set_pin(p_token text, p_pin text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare k kitchens;
begin
  select * into k from kitchens where token = p_token and not archived;
  if not found then raise exception 'This link is not valid. Ask ChopPool for a new one.'; end if;
  if k.parent_id is not null then raise exception 'Your PIN is the same for all your branches. Change it on your main page.'; end if;
  if coalesce(p_pin, '') !~ '^\d{4}$' then raise exception 'Choose a 4-digit PIN.'; end if;
  if not pin_ok(p_pin) then raise exception 'Pick a PIN that''s harder to guess than %.', p_pin; end if;
  insert into vendor_auth (kitchen_id) values (k.id) on conflict do nothing;
  update vendor_auth set pin_hash = crypt(p_pin, gen_salt('bf', 8)), pin_fails = 0, locked_until = null, invite_used_at = coalesce(invite_used_at, now())
   where kitchen_id = k.id;
end $$;

-- ---------- Team: link existing vendors as branches ----------
create or replace function admin_vendor_set_parent(p_kitchen uuid, p_parent uuid) returns void
language plpgsql security definer set search_path = public as $$
declare k kitchens; m kitchens;
begin
  if not is_admin() then raise exception 'Only the ChopPool team can do this.'; end if;
  select * into k from kitchens where id = p_kitchen and not archived;
  if not found then raise exception 'Vendor not found.'; end if;
  if p_parent is null then   -- unlink: she becomes her own vendor again
    update kitchens set parent_id = null where id = k.id;
    return;
  end if;
  select * into m from kitchens where id = p_parent and not archived;
  if not found or m.id = k.id then raise exception 'Pick the main vendor.'; end if;
  if m.parent_id is not null then raise exception '% is itself a branch. Pick the main vendor.', m.public_name; end if;
  if exists (select 1 from kitchens where parent_id = k.id and not archived) then raise exception 'This vendor has branches of her own. Move them first.'; end if;
  update kitchens set parent_id = m.id, dup_of = null where id = k.id;
  update kitchens set dup_of = null where id = m.id and dup_of = k.id;
end $$;
revoke execute on function admin_vendor_set_parent(uuid, uuid) from public, anon;
grant execute on function admin_vendor_set_parent(uuid, uuid) to authenticated;


-- ChopPool update 56: vendors get WhatsApp (or SMS) alerts for a new pool, a reminder to confirm, and when orders close.
-- The team can switch them off per vendor. Safe to run more than once.
alter table kitchens add column if not exists wa_alerts boolean not null default true;

-- ---------- update 57: sold out today, items a vendor didn't have ----------
-- ChopPool update 57: when a vendor doesn't have a dish or an extra.
--   Before orders: she marks it "Sold out today", and customers can't order it.
--   After orders closed: she taps "Out of this" on her pack list; each customer picks a swap or their money back
--   (money back automatically if they don't answer in 15 minutes).
--   The team can record it on any order ("Vendor didn't have it"), including when the customer was already credited.
--   The vendor pays for what she didn't have: it comes off her earnings, not ChopPool's profit. Safe to run more than once.

-- ---------- Sold out today ----------
create table if not exists sold_out (
  kitchen_id uuid not null references kitchens(id) on delete cascade,
  order_date date not null,
  item_id uuid not null references menu_items(id) on delete cascade,
  addon text not null default '',            -- '' = the whole dish
  created_at timestamptz not null default now(),
  primary key (item_id, order_date, addon)
);
alter table sold_out enable row level security;
drop policy if exists "everyone reads sold out" on sold_out;
create policy "everyone reads sold out" on sold_out for select using (true);
grant select on sold_out to anon, authenticated;

create or replace function kitchen_sold_out(p_token text, p_item uuid, p_addon text, p_on boolean, p_date date default null)
returns void language plpgsql security definer set search_path = public as $$
declare k kitchens; d date := coalesce(p_date, current_order_date());
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  if not exists (select 1 from menu_items where id = p_item and kitchen_id = k.id) then raise exception 'That dish isn''t on your menu.'; end if;
  if p_on then
    insert into sold_out (kitchen_id, order_date, item_id, addon) values (k.id, d, p_item, coalesce(trim(p_addon), '')) on conflict do nothing;
  else
    delete from sold_out where item_id = p_item and order_date = d and addon = coalesce(trim(p_addon), '');
  end if;
end $$;
revoke execute on function kitchen_sold_out(text, uuid, text, boolean, date) from public;
grant execute on function kitchen_sold_out(text, uuid, text, boolean, date) to anon, authenticated;

-- New orders (and added plates, moves) can't include something sold out
create or replace function orders_sold_out_check() returns trigger
language plpgsql security definer set search_path = public as $$
declare v text;
begin
  if new.status not in ('pending', 'paid') or new.item_id is null then return new; end if;
  if exists (select 1 from sold_out where item_id = new.item_id and order_date = new.order_date and addon = '') then
    raise exception 'Sorry, % has sold out today.', new.item_name;
  end if;
  select a ->> 'name' into v from jsonb_array_elements(coalesce(new.addons, '[]'::jsonb)) a
   where exists (select 1 from sold_out s where s.item_id = new.item_id and s.order_date = new.order_date and s.addon = a ->> 'name') limit 1;
  if v is not null then raise exception 'Sorry, % has sold out today. Pick something else.', v; end if;
  return new;
end $$;
drop trigger if exists orders_sold_out_check on orders;
create trigger orders_sold_out_check before insert on orders for each row execute function orders_sold_out_check();

-- ---------- Something the vendor didn't have, on an order ----------
create table if not exists order_shortages (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references orders(id) on delete cascade,
  kitchen_id uuid not null references kitchens(id),
  order_date date not null,
  kind text not null check (kind in ('dish', 'addon', 'other')),
  name text not null,
  value numeric not null default 0,           -- what the missing part cost the customer (food only)
  status text not null default 'waiting' check (status in ('waiting', 'swapped', 'refunded')),
  swap_to text,                               -- what she packs instead
  refund numeric not null default 0,          -- given back to the customer
  deduction numeric not null default 0,       -- taken off the vendor's earnings
  credited text,                              -- wallet, momo, already (the team had already credited the customer), cancelled (whole meal)
  by_team boolean not null default false,
  decide_by timestamptz,
  created_at timestamptz not null default now(),
  resolved_at timestamptz
);
create index if not exists order_shortages_order_idx on order_shortages (order_id);
create index if not exists order_shortages_day_idx on order_shortages (order_date, kitchen_id);
alter table order_shortages enable row level security;
drop policy if exists "team reads shortages" on order_shortages;
create policy "team reads shortages" on order_shortages for select to authenticated using (is_admin());
grant select on order_shortages to authenticated;

-- Give money back for a shortage: wallet for account holders, otherwise mobile money (the team sends it)
create or replace function shortage_pay(p_short uuid, p_amount numeric, p_reason text) returns text
language plpgsql security definer set search_path = public as $$
declare o orders; x order_shortages;
begin
  select * into x from order_shortages where id = p_short;
  select * into o from orders where id = x.order_id for update;
  if coalesce(p_amount, 0) <= 0 then return null; end if;
  if o.user_id is not null then
    insert into wallet_entries (user_id, amount, reason, order_id) values (o.user_id, round(p_amount, 2), 'Refund: ' || p_reason || ', code ' || o.code, o.id);
    return 'wallet';
  end if;
  update orders set refund_due = coalesce(refund_due, 0) + round(p_amount, 2), refund_needed = true where id = o.id;
  return 'momo';
end $$;
revoke execute on function shortage_pay(uuid, numeric, text) from public, anon, authenticated;

-- Whole meal not available and no swap: cancel it and refund everything paid for it (food, delivery, service).
-- Her earnings drop on their own (a cancelled order isn't food she's owed), so no extra deduction.
create or replace function shortage_cancel_meal(p_short uuid) returns text
language plpgsql security definer set search_path = public as $$
declare o orders; x order_shortages; k kitchens; v_total numeric; v_to text;
begin
  select * into x from order_shortages where id = p_short;
  select * into o from orders where id = x.order_id for update;
  select * into k from kitchens where id = o.kitchen_id;
  if o.status not in ('paid', 'collected') then return null; end if;
  v_total := order_total(o);
  update orders set status = 'cancelled', cancel_reason = k.public_name || ' ran out of ' || x.name || '. Money back',
                    refund_needed = (o.user_id is null and v_total - o.wallet_used > 0),
                    refund_due = case when o.user_id is null then greatest(0, v_total - o.wallet_used) else refund_due end
   where id = o.id;
  if o.user_id is not null and v_total > 0 then
    insert into wallet_entries (user_id, amount, reason, order_id) values (o.user_id, round(v_total, 2), 'Refund: ' || k.public_name || ' ran out of ' || x.name || ', code ' || o.code, o.id);
    v_to := 'wallet';
  else
    if o.wallet_used > 0 and o.user_id is not null then v_to := 'wallet'; else v_to := 'momo'; end if;
  end if;
  update order_shortages set status = 'refunded', refund = round(v_total, 2), deduction = 0, credited = 'cancelled', resolved_at = now() where id = x.id;
  return v_to;
end $$;
revoke execute on function shortage_cancel_meal(uuid) from public, anon, authenticated;

-- Vendor, after orders closed: "Out of this" for a dish or an extra. Every paid order in her pools that day with it
-- gets a choice; the item is also marked sold out for the rest of the day. Returns the orders affected.
create or replace function kitchen_out_of(p_token text, p_item_name text, p_addon text, p_date date default null)
returns json language plpgsql security definer set search_path = public as $$
declare k kitchens; d date := coalesce(p_date, current_order_date()); o record; v numeric; n int := 0; ids uuid[] := '{}'; a jsonb;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  for o in select ord.* from orders ord join pools p on p.id = ord.pool_id
            where ord.kitchen_id = k.id and ord.order_date = d and ord.status = 'paid' and p.status not in ('cancelled', 'delivered', 'picked_up', 'arriving')
              and ord.item_name = p_item_name
              and (coalesce(p_addon, '') = '' or exists (select 1 from jsonb_array_elements(ord.addons) x where x ->> 'name' = p_addon))
              and not exists (select 1 from order_shortages s where s.order_id = ord.id and s.name = coalesce(nullif(p_addon, ''), p_item_name)) loop
    if coalesce(p_addon, '') = '' then
      v := (coalesce(o.quote_price, o.unit_price) + o.addons_total) * o.qty;
    else
      select x into a from jsonb_array_elements(o.addons) x where x ->> 'name' = p_addon limit 1;
      v := coalesce((a ->> 'price')::numeric, 0) * greatest(1, coalesce((a ->> 'qty')::int, 1)) * o.qty;
    end if;
    insert into order_shortages (order_id, kitchen_id, order_date, kind, name, value, decide_by)
    values (o.id, k.id, d, case when coalesce(p_addon, '') = '' then 'dish' else 'addon' end, coalesce(nullif(p_addon, ''), p_item_name), round(v, 2), now() + interval '15 minutes');
    if o.user_id is not null then
      insert into notifications (user_id, title, body, url, tag, type)
      values (o.user_id, k.public_name || ' ran out of ' || coalesce(nullif(p_addon, ''), p_item_name), 'Choose a swap or get your money back (code ' || o.code || ').', '/#orders', 'short-' || o.id, 'shortage');
    end if;
    n := n + 1; ids := ids || o.id;
  end loop;
  insert into sold_out (kitchen_id, order_date, item_id, addon)
    select k.id, d, m.id, coalesce(trim(p_addon), '') from menu_items m where m.kitchen_id = k.id and m.name = p_item_name on conflict do nothing;
  return json_build_object('orders', n, 'ids', ids);
end $$;
revoke execute on function kitchen_out_of(text, text, text, date) from public;
grant execute on function kitchen_out_of(text, text, text, date) to anon, authenticated;

-- Swaps the customer can pick: other extras of the same dish (or other dishes) that aren't sold out and cost the same or less
create or replace function shortage_options(p_short uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare x order_shortages; o orders; m menu_items; per numeric;
begin
  select * into x from order_shortages where id = p_short; select * into o from orders where id = x.order_id;
  per := x.value / greatest(o.qty, 1);
  if x.kind = 'addon' then
    select * into m from menu_items where id = o.item_id;
    return coalesce((select json_agg(json_build_object('name', a ->> 'name', 'price', coalesce((a ->> 'price')::numeric, 0)) order by (a ->> 'price')::numeric desc)
      from jsonb_array_elements(coalesce(m.addons, '[]'::jsonb)) a
     where a ->> 'name' <> x.name and not coalesce((a ->> 'off')::boolean, false) and not coalesce((a ->> 'pending')::boolean, false)
       and a ->> 'group' is null and coalesce((a ->> 'price')::numeric, 0) > 0 and coalesce((a ->> 'price')::numeric, 0) <= per
       and not exists (select 1 from jsonb_array_elements(o.addons) h where h ->> 'name' = a ->> 'name')
       and not exists (select 1 from sold_out s where s.item_id = m.id and s.order_date = o.order_date and s.addon = a ->> 'name')), '[]'::json);
  end if;
  return coalesce((select json_agg(json_build_object('name', mi.name, 'price', mi.price, 'id', mi.id) order by mi.price desc)
    from menu_items mi where mi.kitchen_id = o.kitchen_id and mi.active and mi.name <> o.item_name and mi.price <= per
     and not exists (select 1 from sold_out s where s.item_id = mi.id and s.order_date = o.order_date and s.addon = '')), '[]'::json);
end $$;
revoke execute on function shortage_options(uuid) from public, anon, authenticated;

-- The customer's open choices (account, or a guest's own order ids from this phone)
create or replace function my_shortages(p_orders uuid[] default null) returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('id', x.id, 'order_id', x.order_id, 'kind', x.kind, 'name', x.name, 'value', x.value, 'status', x.status,
           'swap_to', x.swap_to, 'refund', x.refund, 'credited', x.credited, 'decide_by', x.decide_by, 'vendor', k.public_name,
           'options', case when x.status = 'waiting' then shortage_options(x.id) end) order by x.created_at), '[]'::json)
    from order_shortages x join orders o on o.id = x.order_id join kitchens k on k.id = x.kitchen_id
   where ((auth.uid() is not null and o.user_id = auth.uid()) or (o.user_id is null and o.id = any(coalesce(p_orders, '{}'))))
     and x.order_date >= current_order_date() - 2;
$$;
revoke execute on function my_shortages(uuid[]) from public;
grant execute on function my_shortages(uuid[]) to anon, authenticated;

-- Apply a choice (the customer's, or money back when time ran out)
create or replace function shortage_apply(p_short uuid, p_swap text) returns json
language plpgsql security definer set search_path = public as $$
declare x order_shortages; o orders; k kitchens; opt json; price numeric; per numeric; diff numeric; to_ text;
begin
  select * into x from order_shortages where id = p_short for update;
  if x.status <> 'waiting' then return json_build_object('status', x.status); end if;
  select * into o from orders where id = x.order_id; select * into k from kitchens where id = x.kitchen_id;
  per := x.value / greatest(o.qty, 1);
  if p_swap is not null then
    select j into opt from json_array_elements(shortage_options(x.id)) j where j ->> 'name' = p_swap limit 1;
    if opt is null then raise exception 'That swap isn''t available any more. Pick another, or take your money back.'; end if;
    price := (opt ->> 'price')::numeric; diff := round(greatest(0, per - price) * o.qty, 2);
    to_ := shortage_pay(x.id, diff, k.public_name || ' swapped ' || x.name || ' for ' || p_swap);
    update order_shortages set status = 'swapped', swap_to = p_swap, refund = diff, deduction = diff, credited = case when diff > 0 then to_ end, resolved_at = now() where id = x.id;
    return json_build_object('status', 'swapped', 'refund', diff, 'to', to_);
  end if;
  if x.kind = 'dish' then
    to_ := shortage_cancel_meal(x.id);
    return json_build_object('status', 'refunded', 'to', to_, 'refund', (select refund from order_shortages where id = x.id));
  end if;
  to_ := shortage_pay(x.id, x.value, k.public_name || ' didn''t have ' || x.name);
  update order_shortages set status = 'refunded', refund = x.value, deduction = x.value, credited = to_, resolved_at = now() where id = x.id;
  return json_build_object('status', 'refunded', 'refund', x.value, 'to', to_);
end $$;
revoke execute on function shortage_apply(uuid, text) from public, anon, authenticated;

create or replace function shortage_answer(p_short uuid, p_swap text default null, p_orders uuid[] default null) returns json
language plpgsql security definer set search_path = public as $$
declare o orders;
begin
  select o2.* into o from order_shortages x join orders o2 on o2.id = x.order_id where x.id = p_short;
  if not found then raise exception 'Not found.'; end if;
  if not ((auth.uid() is not null and o.user_id = auth.uid()) or (o.user_id is null and o.id = any(coalesce(p_orders, '{}')))) then
    raise exception 'Sign in with the account that placed this order.';
  end if;
  return shortage_apply(p_short, nullif(trim(coalesce(p_swap, '')), ''));
end $$;
revoke execute on function shortage_answer(uuid, text, uuid[]) from public;
grant execute on function shortage_answer(uuid, text, uuid[]) to anon, authenticated;

-- No answer in 15 minutes: money back, so the vendor can pack. Called by the vendor page, the customer app and the notify tick.
create or replace function shortage_expire() returns int
language plpgsql security definer set search_path = public as $$
declare x record; n int := 0;
begin
  for x in select id from order_shortages where status = 'waiting' and decide_by < now() limit 50 loop
    perform shortage_apply(x.id, null); n := n + 1;
  end loop;
  return n;
end $$;
revoke execute on function shortage_expire() from public;
grant execute on function shortage_expire() to anon, authenticated;

-- The vendor's view: what's sold out, and each order's shortage (so she packs the swap, or leaves it out)
create or replace function kitchen_shortages(p_token text, p_date date default null) returns json
language plpgsql security definer set search_path = public as $$
declare k kitchens; d date := coalesce(p_date, current_order_date());
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  perform shortage_expire();
  return json_build_object(
    'sold_out', coalesce((select json_agg(json_build_object('item_id', item_id, 'addon', addon)) from sold_out where kitchen_id = k.id and order_date = d), '[]'::json),
    'shortages', coalesce((select json_agg(json_build_object('order_id', x.order_id, 'kind', x.kind, 'name', x.name, 'status', x.status, 'swap_to', x.swap_to,
                   'decide_by', x.decide_by, 'credited', x.credited, 'deduction', x.deduction) order by x.created_at)
                   from order_shortages x where x.kitchen_id = k.id and x.order_date = d), '[]'::json));
end $$;
revoke execute on function kitchen_shortages(text, date) from public;
grant execute on function kitchen_shortages(text, date) to anon, authenticated;

-- ---------- Team: "Vendor didn't have it" on any order ----------
-- p_mode: wallet / momo (refund now) or already (the customer was already credited, e.g. as a "Sorted" credit)
create or replace function admin_shortage(p_order uuid, p_name text, p_amount numeric, p_mode text) returns void
language plpgsql security definer set search_path = public as $$
declare o orders; k kitchens; x order_shortages; to_ text;
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  if p_mode = 'wallet' and not is_super() then raise exception 'Only the owner can add wallet credit.'; end if;
  select * into o from orders where id = p_order; if not found then raise exception 'Order not found.'; end if;
  select * into k from kitchens where id = o.kitchen_id;
  if char_length(trim(coalesce(p_name, ''))) < 2 then raise exception 'Say what the vendor didn''t have.'; end if;
  if coalesce(p_amount, 0) <= 0 then raise exception 'Enter the amount.'; end if;
  if p_amount > (coalesce(o.quote_price, o.unit_price) + o.addons_total) * o.qty + 0.001 then raise exception 'That''s more than the food on this order (%).', round((coalesce(o.quote_price, o.unit_price) + o.addons_total) * o.qty, 2); end if;
  if p_mode not in ('wallet', 'momo', 'already') then raise exception 'Choose how the customer gets the money.'; end if;
  insert into order_shortages (order_id, kitchen_id, order_date, kind, name, value, status, refund, deduction, by_team, resolved_at)
  values (o.id, o.kitchen_id, o.order_date, 'other', trim(p_name), round(p_amount, 2), 'refunded', round(p_amount, 2), round(p_amount, 2), true, now())
  returning * into x;
  if p_mode = 'already' then
    to_ := 'already';
  elsif p_mode = 'wallet' and o.user_id is not null then
    to_ := shortage_pay(x.id, p_amount, k.public_name || ' didn''t have ' || trim(p_name));
  else
    update orders set refund_due = coalesce(refund_due, 0) + round(p_amount, 2), refund_needed = true where id = o.id; to_ := 'momo';
  end if;
  update order_shortages set credited = to_ where id = x.id;
end $$;
revoke execute on function admin_shortage(uuid, text, numeric, text) from public, anon;
grant execute on function admin_shortage(uuid, text, numeric, text) to authenticated;

-- ---------- Money report: what vendors didn't have comes off their earnings ----------
-- days: 'recovered' = taken off vendors for customers the team had already credited ("Sorted" credits), so profit is right.
-- vendors: 'deducted' = everything taken off that vendor for items she didn't have; 'earned' is after it.
create or replace function admin_money_shortages(p_from date, p_to date) returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_super() then raise exception 'Only the owner can see the money report.'; end if;
  return json_build_object(
    'days', coalesce((select json_agg(json_build_object('day', order_date, 'recovered', r, 'deducted', dd)) from (
        select order_date, round(sum(deduction) filter (where credited = 'already'), 2) as r, round(sum(deduction), 2) as dd
          from order_shortages where order_date between p_from and p_to and deduction > 0 group by order_date) t), '[]'::json),
    'vendors', coalesce((select json_agg(json_build_object('id', kitchen_id, 'deducted', dd)) from (
        select kitchen_id, round(sum(deduction), 2) as dd from order_shortages where order_date between p_from and p_to and deduction > 0 group by kitchen_id) t), '[]'::json));
end $$;
revoke execute on function admin_money_shortages(date, date) from public, anon;
grant execute on function admin_money_shortages(date, date) to authenticated;


-- ---------- update 58: vendor dues take off what she didn't have ----------
-- ChopPool update 58: what's owed to each vendor now takes off items she didn't have (update 57)
-- Safe to run more than once.
create or replace function admin_dues(p_from date, p_to date) returns json language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  return json_build_object(
    'sellers', coalesce((select json_agg(x order by x.due desc) from (
      select k.id, k.name, k.whatsapp,
             round(coalesce(sum(e.food) filter (where e.order_date between p_from and p_to), 0), 2) as food,
             round(coalesce(sum(e.fee) filter (where e.order_date between p_from and p_to), 0), 2) as fee,
             round(coalesce((select sum(x.deduction) from order_shortages x join orders o on o.id = x.order_id join pools p on p.id = o.pool_id
                              where x.kitchen_id = k.id and x.deduction > 0 and x.order_date between p_from and p_to and p.status = 'delivered'), 0), 2) as short,
             round(coalesce(sum(e.food - e.fee), 0) - coalesce((select sum(amount) from payouts py where py.kitchen_id = k.id and py.payee_type = 'seller'), 0)
                   - coalesce((select sum(x.deduction) from order_shortages x join orders o on o.id = x.order_id join pools p on p.id = o.pool_id
                                where x.kitchen_id = k.id and x.deduction > 0 and p.status = 'delivered' and o.status in ('paid', 'collected') and (o.received_at is not null or o.cashback_posted)), 0), 2) as due,
             coalesce((select sum(amount) from payouts py where py.kitchen_id = k.id and py.payee_type = 'seller'), 0) as paid
        from kitchens k
        left join (select p.kitchen_id, p.order_date, p.id,
                          coalesce((select sum((coalesce(o.quote_price, o.unit_price) + o.addons_total) * o.qty) from orders o
                                     where o.pool_id = p.id and o.status in ('paid', 'collected') and (o.received_at is not null or o.cashback_posted)), 0) as food,
                          coalesce(pool_fee(p.id), 0) as fee
                     from pools p where p.status = 'delivered') e on e.kitchen_id = k.id
       group by k.id) x where x.food > 0 or x.due <> 0), '[]'::json),
    'riders', coalesce((select json_agg(x order by x.due desc) from (
      select r.id, r.name, r.phone,
             round(coalesce(sum(p.trip_cost) filter (where p.order_date between p_from and p_to), 0), 2) as trips,
             round(coalesce(sum(p.trip_cost), 0) - coalesce((select sum(amount) from payouts py where py.rider_id = r.id and py.payee_type = 'rider'), 0), 2) as due,
             coalesce((select sum(amount) from payouts py where py.rider_id = r.id and py.payee_type = 'rider'), 0) as paid
        from riders r left join pools p on p.rider_id = r.id and p.status = 'delivered'
       group by r.id) x where x.trips > 0 or x.due <> 0), '[]'::json));
end $$;


-- ---------- update 59: menu photo scans ----------
-- ChopPool update 59: menu photo scans (how many each vendor or team member did, to keep costs in check)
-- Safe to run more than once.
create table if not exists menu_scans (
  id bigserial primary key,
  who text not null,            -- 'k:<kitchen id>' for a vendor, 'a:<email>' for the team
  kitchen_id uuid references kitchens(id) on delete set null,
  dishes int not null default 0,
  ok boolean not null default true,
  created_at timestamptz not null default now()
);
create index if not exists menu_scans_who on menu_scans (who, created_at);
alter table menu_scans enable row level security;
revoke all on menu_scans from anon, authenticated;
drop policy if exists menu_scans_admin on menu_scans;
create policy menu_scans_admin on menu_scans for select to authenticated using (is_admin());
grant select on menu_scans to authenticated;


-- ---------- update 60: menu photo key reminders ----------
-- ChopPool update 60: menu photo key reminders on the dashboard
-- Safe to run more than once.
alter table menu_scans add column if not exists kind text not null default 'scan';   -- 'scan' or 'check'
alter table menu_scans add column if not exists err text;                            -- 'key' (expired or wrong), 'credit' (out of credit), 'other'
alter table settings add column if not exists menu_key_until date;                   -- when the current key expires (typed in Settings)

-- Latest menu photo status, for the team's dashboard
create or replace function admin_menu_key() returns json
language sql stable security definer set search_path = public as $$
  select case when not is_admin() then null else json_build_object(
    'until', (select menu_key_until from settings where id = 1),
    'last', (select json_build_object('ok', ok, 'err', err, 'kind', kind, 'at', created_at) from menu_scans order by created_at desc limit 1),
    'last_ok', (select max(created_at) from menu_scans where ok)) end;
$$;
revoke all on function admin_menu_key() from public, anon;
grant execute on function admin_menu_key() to authenticated;


-- ---------- update 61: ChopFam ----------
-- ChopPool update 61: ChopFam (a building's ChopPoolers) and a ChopPooler's savings
-- Safe to run more than once.
create index if not exists orders_site_date_idx on orders (site_id, order_date);

-- members: people who ordered at this building in the last 30 days (counts only, nobody's name)
-- saved:   the signed-in customer's delivery cashback so far (null for guests)
create or replace function fam_stats(p_site uuid) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object(
    'members', (select count(distinct coalesce(o.user_id::text, o.phone)) from orders o
                where o.site_id = p_site and o.order_date >= current_order_date() - 30 and o.status in ('paid', 'collected')),
    'saved', case when auth.uid() is null then null else
               (select coalesce(sum(amount), 0) from wallet_entries where user_id = auth.uid() and reason like 'Delivery cashback%') end);
$$;
revoke all on function fam_stats(uuid) from public;
grant execute on function fam_stats(uuid) to anon, authenticated;


-- ---------- update 62: savings this month / last month ----------
-- ChopPool update 62: a ChopPooler's savings this month and last month (wallet card)
-- Safe to run more than once.
create index if not exists wallet_entries_user_created_idx on wallet_entries (user_id, created_at);

create or replace function fam_stats(p_site uuid) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object(
    'members', (select count(distinct coalesce(o.user_id::text, o.phone)) from orders o
                where o.site_id = p_site and o.order_date >= current_order_date() - 30 and o.status in ('paid', 'collected')),
    'saved', case when auth.uid() is null then null else
               (select coalesce(sum(amount), 0) from wallet_entries where user_id = auth.uid() and reason like 'Delivery cashback%') end,
    'month', case when auth.uid() is null then null else
               (select coalesce(sum(amount), 0) from wallet_entries where user_id = auth.uid() and reason like 'Delivery cashback%'
                 and created_at >= date_trunc('month', now() at time zone 'Africa/Accra') at time zone 'Africa/Accra') end,
    'last_month', case when auth.uid() is null then null else
               (select coalesce(sum(amount), 0) from wallet_entries where user_id = auth.uid() and reason like 'Delivery cashback%'
                 and created_at >= (date_trunc('month', now() at time zone 'Africa/Accra') - interval '1 month') at time zone 'Africa/Accra'
                 and created_at < date_trunc('month', now() at time zone 'Africa/Accra') at time zone 'Africa/Accra') end,
    'month_key', to_char(now() at time zone 'Africa/Accra', 'YYYY-MM'));
$$;
revoke all on function fam_stats(uuid) from public;
grant execute on function fam_stats(uuid) to anon, authenticated;


-- ---------- update 63: sign-ups per week ----------
-- ChopPool update 63: new sign-ups per week (owner's Customer accounts page)
-- Safe to run more than once.
-- One row per week (Monday start, Accra time), oldest first: new customer accounts, and account holders who ordered that week.
create or replace function admin_signups_weekly(p_weeks int default 12) returns json
language plpgsql stable security definer set search_path = public as $$
declare n int := least(greatest(coalesce(p_weeks, 12), 4), 52); w0 date;
begin
  if not is_super() then raise exception 'Only the owner can see this.'; end if;
  w0 := (date_trunc('week', now() at time zone 'Africa/Accra'))::date - (n - 1) * 7;
  return (select json_agg(json_build_object('week', w, 'signups', coalesce(s.c, 0), 'active', coalesce(a.c, 0)) order by w)
    from generate_series(w0, w0 + (n - 1) * 7, interval '7 days') g(w0d), lateral (select g.w0d::date as w) x
    left join (select (date_trunc('week', u.created_at at time zone 'Africa/Accra'))::date as w, count(*) c from auth.users u
               where lower(coalesce(u.email, '')) not in (select lower(email) from admins) group by 1) s using (w)
    left join (select (date_trunc('week', o.created_at at time zone 'Africa/Accra'))::date as w, count(distinct o.user_id) c from orders o
               where o.user_id is not null and o.status <> 'cancelled' group by 1) a using (w));
end $$;
revoke all on function admin_signups_weekly(int) from public, anon;
grant execute on function admin_signups_weekly(int) to authenticated;


-- ---------- update 64: vendor terms v2 (collection agent) ----------
-- ChopPool update 64: vendor terms version 2 (ChopPool collects customer payments as the vendor's collection agent)
-- Safe to run more than once.
alter table kitchens add column if not exists terms_v int not null default 0;   -- terms version the vendor accepted

create or replace function kitchen_accept_terms(p_token text)
returns json language plpgsql security definer set search_path = public as $$
declare k kitchens; r numeric; f int;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  r := vendor_fee_rate_of(k.id); f := vendor_fee_free_of(k.id);
  update kitchens set fee_ack = r, fee_free_ack = f, terms_v = greatest(terms_v, 2) where id = k.id;
  update pools set fee_rate = r, fee_free = f where kitchen_id = k.id and status = 'waiting';
  return json_build_object('rate', r, 'free', f, 'terms_v', 2);
end $$;

-- Which terms version this vendor accepted (her page asks again when it's behind)
create or replace function kitchen_terms_v(p_token text) returns int
language sql stable security definer set search_path = public as $$
  select terms_v from kitchens where token = p_token and active;
$$;
grant execute on function kitchen_terms_v(text) to anon, authenticated;


-- ---------- update 65: wallet balances by day, my year ----------
-- ChopPool update 65: wallet balances for any day (owner download + nightly file to Google Drive), and "Your year with ChopPool"
-- Safe to run more than once.

-- Every customer's wallet at the end of p_day (Accra): opening, credits added, used, closing. Worked out from the
-- wallet history, so any past day is exact. Internal: the owner reaches it through admin_wallet_balances; the
-- nightly backup function reaches it with the service key.
create or replace function wallet_balances_on(p_day date) returns json
language sql stable security definer set search_path = public as $$
  with b as (
    select (p_day::timestamp at time zone 'Africa/Accra') as d0, ((p_day + 1)::timestamp at time zone 'Africa/Accra') as d1
  ), w as (
    select e.user_id,
           round(coalesce(sum(e.amount) filter (where e.created_at < b.d0), 0), 2) as opening,
           round(coalesce(sum(e.amount) filter (where e.created_at >= b.d0 and e.created_at < b.d1 and e.amount > 0), 0), 2) as added,
           round(coalesce(-sum(e.amount) filter (where e.created_at >= b.d0 and e.created_at < b.d1 and e.amount < 0), 0), 2) as used,
           round(coalesce(sum(e.amount) filter (where e.created_at < b.d1), 0), 2) as closing
    from wallet_entries e, b where e.created_at < b.d1 group by e.user_id
  )
  select json_build_object('day', p_day,
    'rows', coalesce((select json_agg(json_build_object('user_id', w.user_id, 'name', coalesce(p.name, ''), 'email', coalesce(p.email, ''), 'phone', coalesce(p.phone, ''),
                       'opening', w.opening, 'added', w.added, 'used', w.used, 'closing', w.closing) order by lower(coalesce(p.name, p.email, '')))
                      from w left join profiles p on p.user_id = w.user_id
                      where w.opening <> 0 or w.added <> 0 or w.used <> 0 or w.closing <> 0), '[]'::json),
    'total', (select coalesce(sum(closing), 0) from w));
$$;
revoke all on function wallet_balances_on(date) from public, anon, authenticated;
grant execute on function wallet_balances_on(date) to service_role;

create or replace function admin_wallet_balances(p_day date) returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_super() then raise exception 'Only the owner can download wallet balances.'; end if;
  if p_day is null or p_day > (now() at time zone 'Africa/Accra')::date then raise exception 'Pick today or a day before.'; end if;
  return wallet_balances_on(p_day);
end $$;
revoke all on function admin_wallet_balances(date) from public, anon;
grant execute on function admin_wallet_balances(date) to authenticated;

-- "Your 2026 with ChopPool" for the signed-in customer (null for guests)
create or replace function my_year(p_year int) returns json
language sql stable security definer set search_path = public as $$
  with o as (
    select o.* from orders o where auth.uid() is not null and o.user_id = auth.uid() and o.status in ('paid', 'collected')
      and o.order_date >= make_date(p_year, 1, 1) and o.order_date < make_date(p_year + 1, 1, 1)
  )
  select case when auth.uid() is null then null else json_build_object(
    'year', p_year,
    'meals', (select coalesce(sum(qty), 0) from o),
    'pools', (select count(distinct pool_id) from o),
    'saved', (select round(coalesce(sum(amount), 0), 2) from wallet_entries where user_id = auth.uid() and reason like 'Delivery cashback%'
               and created_at >= (make_date(p_year, 1, 1)::timestamp at time zone 'Africa/Accra') and created_at < (make_date(p_year + 1, 1, 1)::timestamp at time zone 'Africa/Accra')),
    'vendor', (select k.public_name from o join kitchens k on k.id = o.kitchen_id group by k.public_name order by sum(o.qty) desc, max(o.created_at) desc limit 1),
    'vendor_meals', (select sum(o.qty) from o group by o.kitchen_id order by sum(o.qty) desc, max(o.created_at) desc limit 1),
    'dish', (select o.item_name from o group by o.item_name order by sum(o.qty) desc limit 1)) end;
$$;
revoke all on function my_year(int) from public;
grant execute on function my_year(int) to authenticated;


-- ChopPool update 66: vendors run the day from WhatsApp (full order list, Confirm batch, Packed, Out of something)
-- and can switch WhatsApp off to do it all in the app.
-- Safe to run more than once.

-- The vendor's own switch: WhatsApp messages from ChopPool (on unless she turns it off). The team's switch (wa_alerts) still wins.
alter table kitchens add column if not exists wa_orders boolean not null default true;

-- Messages vendors send to the ChopPool number: each one handled once, and the last one says whether WhatsApp's
-- 24-hour window is open (inside it ChopPool can reply in plain text). Server only.
create table if not exists wa_inbox (
  id text primary key,                       -- WhatsApp's message id
  phone text not null,
  kitchen_id uuid references kitchens(id) on delete set null,
  body text,
  created_at timestamptz not null default now()
);
create index if not exists wa_inbox_phone_idx on wa_inbox (phone, created_at desc);
alter table wa_inbox enable row level security;
revoke all on wa_inbox from anon, authenticated;

create or replace function kitchen_wa(p_token text) returns boolean
language sql stable security definer set search_path = public as $$
  select wa_orders from kitchens where token = p_token and active
$$;
revoke execute on function kitchen_wa(text) from public;
grant execute on function kitchen_wa(text) to anon, authenticated;

create or replace function kitchen_wa_set(p_token text, p_on boolean) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  update kitchens set wa_orders = coalesce(p_on, true) where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  return coalesce(p_on, true);
end $$;
revoke execute on function kitchen_wa_set(text, boolean) from public;
grant execute on function kitchen_wa_set(text, boolean) to anon, authenticated;

-- Undo "Packed": back to packing, only within 10 minutes and before the rider has it
create or replace function kitchen_unready(p_token text, p_pool uuid) returns boolean
language plpgsql security definer set search_path = public as $$
declare k kitchens;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  update pools set status = 'accepted', ready_at = null
   where id = p_pool and kitchen_id = k.id and status = 'ready' and ready_at > now() - interval '10 minutes';
  return found;
end $$;
revoke execute on function kitchen_unready(text, uuid) from public;
grant execute on function kitchen_unready(text, uuid) to anon, authenticated;

-- The day's money for one vendor: food paid for, ChopPool's fee, items she didn't have, and what she receives.
-- Same sums as her pool cards and the team's vendor report.
create or replace function kitchen_day_money(p_token text, p_date date default null) returns json
language plpgsql stable security definer set search_path = public as $$
declare k kitchens; d date := coalesce(p_date, current_order_date()); f numeric; fe numeric; sh numeric;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  select coalesce(sum((coalesce(o.quote_price, o.unit_price) + o.addons_total) * o.qty), 0) into f
    from orders o join pools p on p.id = o.pool_id
   where p.kitchen_id = k.id and p.order_date = d and p.status not in ('cancelled', 'waiting') and o.status in ('paid', 'collected');
  select coalesce(sum(pool_fee(p.id)), 0) into fe from pools p where p.kitchen_id = k.id and p.order_date = d and p.status not in ('cancelled', 'waiting');
  select coalesce(sum(x.deduction), 0) into sh from order_shortages x where x.kitchen_id = k.id and x.order_date = d and x.deduction > 0;
  return json_build_object('food', round(f, 2), 'fee', round(fe, 2), 'short', round(sh, 2), 'receive', round(f - fe - sh, 2));
end $$;
revoke execute on function kitchen_day_money(text, date) from public;
grant execute on function kitchen_day_money(text, date) to anon, authenticated;

-- Which vendors a WhatsApp number belongs to: her own number, her branch numbers, or the main vendor's number
-- for each branch. Server only (the WhatsApp webhook).
create or replace function wa_kitchens(p_phone text) returns setof kitchens
language sql stable security definer set search_path = public as $$
  select k.* from kitchens k
   where k.active and not k.archived and phone_norm(p_phone) is not null
     and (k.phone = phone_norm(p_phone) or phone_norm(k.whatsapp) = phone_norm(p_phone)
          or exists (select 1 from kitchens m where m.id = k.parent_id and (m.phone = phone_norm(p_phone) or phone_norm(m.whatsapp) = phone_norm(p_phone))))
$$;
revoke execute on function wa_kitchens(text) from public, anon, authenticated;
grant execute on function wa_kitchens(text) to service_role;


-- ChopPool update 67: a hidden test vendor and test building for the team, the "Near you" distance and the ChopPoolers threshold as settings.
-- Test orders never touch real money or numbers: no wallet entries, left out of every report. Safe to run more than once.

-- Settings (Admin › Settings › Vendors & menus)
alter table settings add column if not exists near_m int not null default 400;     -- "Near you" buildings within this many metres
alter table settings add column if not exists fam_min int not null default 5;      -- "N ChopPoolers here" from this many people

-- Test switches. Orders and pools carry the flag from the moment they're made.
alter table kitchens add column if not exists is_test boolean not null default false;
alter table sites add column if not exists is_test boolean not null default false;
alter table pools add column if not exists is_test boolean not null default false;
alter table orders add column if not exists is_test boolean not null default false;
create index if not exists orders_is_test_idx on orders (order_date) where is_test;

create or replace function mark_test_pool() returns trigger language plpgsql security definer set search_path = public as $$
begin
  new.is_test := coalesce((select is_test from sites where id = new.site_id), false) or coalesce((select is_test from kitchens where id = new.kitchen_id), false);
  return new;
end $$;
drop trigger if exists pools_mark_test on pools;
create trigger pools_mark_test before insert on pools for each row execute function mark_test_pool();

-- A test building only takes orders from a test vendor and the other way round, and only the team can order there
create or replace function mark_test_order() returns trigger language plpgsql security definer set search_path = public as $$
declare st boolean := coalesce((select is_test from sites where id = new.site_id), false);
        kt boolean := coalesce((select is_test from kitchens where id = new.kitchen_id), false);
begin
  if st or kt then
    if st <> kt then raise exception 'Test buildings only take orders from test vendors, and test vendors only deliver to test buildings.'; end if;
    if not is_admin() then raise exception 'This building is for ChopPool team testing only.'; end if;
    new.is_test := true;
  end if;
  return new;
end $$;
drop trigger if exists orders_mark_test on orders;
create trigger orders_mark_test before insert on orders for each row execute function mark_test_order();

-- A vendor or building with real orders can't become a test one; a test one goes back to real only after Clear test data
create or replace function guard_test_switch() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.is_test is distinct from old.is_test then
    if new.is_test and exists (select 1 from orders where (case when tg_table_name = 'kitchens' then kitchen_id else site_id end) = new.id and not is_test) then
      raise exception 'This % already has real orders, so it can''t become a test one. Add a new one for testing instead.', case when tg_table_name = 'kitchens' then 'vendor' else 'building' end;
    end if;
    if not new.is_test and exists (select 1 from orders where (case when tg_table_name = 'kitchens' then kitchen_id else site_id end) = new.id and is_test) then
      raise exception 'Clear test data first (Admin › Settings › Test vendor), then switch testing off.';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists kitchens_test_switch on kitchens;
create trigger kitchens_test_switch before update of is_test on kitchens for each row execute function guard_test_switch();
drop trigger if exists sites_test_switch on sites;
create trigger sites_test_switch before update of is_test on sites for each row execute function guard_test_switch();

-- No real money on test orders: wallet payments, cashback, credits and refunds for them are never written
create or replace function skip_test_wallet() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.order_id is not null and exists (select 1 from orders where id = new.order_id and is_test) then return null; end if;
  return new;
end $$;
drop trigger if exists wallet_skip_test on wallet_entries;
create trigger wallet_skip_test before insert on wallet_entries for each row execute function skip_test_wallet();

-- A test order is marked paid by a team member instead of paying (same step as a confirmed Paystack payment)
create or replace function test_order_paid(p_order uuid) returns boolean language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  update orders set status = 'paid', momo_ref = 'TEST', pay_issue = null where id = p_order and is_test and status = 'pending';
  return found;
end $$;
revoke execute on function test_order_paid(uuid) from public, anon;
grant execute on function test_order_paid(uuid) to authenticated;

-- Clear test data: every test order and pool goes (reviews and shortages with them). Real data is never touched.
create or replace function admin_clear_test() returns json language plpgsql security definer set search_path = public as $$
declare n_o int; n_p int;
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  delete from reviews where order_id in (select id from orders where is_test);
  select count(*) into n_o from orders where is_test;
  delete from orders where is_test and parent_id is not null;
  delete from orders where is_test;
  delete from pools where is_test and not exists (select 1 from orders where pool_id = pools.id);
  get diagnostics n_p = row_count;
  return json_build_object('orders', n_o, 'pools', n_p);
end $$;
revoke execute on function admin_clear_test() from public, anon;
grant execute on function admin_clear_test() to authenticated;


create or replace view public_sites as
  select id, name, drop_point, handoff, host_label, lat, lng, is_test from sites where active and status = 'active' and (not is_test or is_admin());

create or replace view public_menus as
  select k.id, k.public_name, k.tagline, k.capacity, k.site_id, k.added_by_customer, k.lat, k.lng,
         case when k.free_m > 0 then least(k.free_m, s.free_max_m) end as free_m, k.free_min,
         greatest(5, least(coalesce(k.pool_size, s.max_meals), s.pool_ceiling)) as pool_size, k.no_daily_limit, k.pool_size as pool_size_own, k.is_test
  from kitchens k cross join settings s where k.active and s.id = 1 and (not k.is_test or is_admin());

create or replace view public_pools as
  select p.id, p.order_date, p.site_id, p.kitchen_id, p.seq, p.status, p.created_at, pool_meals(p.id) as meals
  from pools p where p.status <> 'cancelled' and (not p.is_test or is_admin());

create or replace view recent_activity as
select left(encode(sha256(convert_to(o.id::text, 'UTF8')), 'hex'), 16) as id,
       o.order_date, o.site_id, o.kitchen_id, o.pool_id, o.item_name, o.qty, o.committed_at as created_at,
       case when o.user_id is not null then left(encode(sha256(convert_to(o.user_id::text, 'UTF8')), 'hex'), 16) end as uid
  from orders o
 where o.status not in ('cancelled', 'quote_requested', 'quoted') and o.committed_at is not null
   and o.committed_at > now() - interval '6 hours' and not o.is_test;

CREATE OR REPLACE FUNCTION public.board_data(p_date date)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  perform housekeeping();
  return json_build_object(
    'pools', coalesce((select json_agg(x) from (select p.id, p.order_date, p.site_id, p.kitchen_id, p.seq, p.status, p.created_at, pool_meals(p.id) as meals,
                                                       case when p.status = 'waiting' then wait_deadline(p.created_at, p.order_date) end as wait_until,
                                                       pool_free(p.id) as free,
                                                       -- update 53: who started it (fingerprint of the first order, like the activity feed)
                                                       (select left(encode(sha256(convert_to(f.id::text, 'UTF8')), 'hex'), 16) from orders f where f.pool_id = p.id and f.parent_id is null order by f.created_at limit 1) as first_fp
                                                  from pools p where p.order_date = p_date and p.status <> 'cancelled' and p.live_at is not null and (not p.is_test or is_admin())) x), '[]'::json),
    'load', coalesce((select json_object_agg(kitchen_id, meals) from (select kitchen_id, sum(qty)::int as meals from orders
                                                  where order_date = p_date and status <> 'cancelled' group by 1) l), '{}'::json),
    'activity', coalesce((select json_agg(a order by a.created_at desc) from (select * from recent_activity order by created_at desc limit 50) a), '[]'::json),
    'open', coalesce((select json_agg(k.id) from kitchens k where k.active and kitchen_is_open(k.id, p_date)), '[]'::json),
    'off', coalesce((select json_agg(k.id) from kitchens k where k.active and p_date = any(k.paused_dates)
                       and not exists (select 1 from kitchen_days d where d.kitchen_id = k.id and d.order_date = p_date)), '[]'::json));
end $function$;

create or replace function admin_account_stats() returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_super() then raise exception 'Only the owner can see this.'; end if;
  return json_build_object(
    'accounts', (select count(*) from auth.users u where u.email is null or lower(u.email) not in (select email from admins)),
    'active', (select count(distinct o.user_id) from orders o where o.user_id is not null and o.status <> 'cancelled' and not o.is_test
                 and o.created_at > now() - interval '30 days'));
end $$;

create or replace function my_year(p_year int) returns json
language sql stable security definer set search_path = public as $$
  with o as (
    select o.* from orders o where auth.uid() is not null and o.user_id = auth.uid() and o.status in ('paid', 'collected') and not o.is_test
      and o.order_date >= make_date(p_year, 1, 1) and o.order_date < make_date(p_year + 1, 1, 1)
  )
  select case when auth.uid() is null then null else json_build_object(
    'year', p_year,
    'meals', (select coalesce(sum(qty), 0) from o),
    'pools', (select count(distinct pool_id) from o),
    'saved', (select round(coalesce(sum(amount), 0), 2) from wallet_entries where user_id = auth.uid() and reason like 'Delivery cashback%'
               and created_at >= (make_date(p_year, 1, 1)::timestamp at time zone 'Africa/Accra') and created_at < (make_date(p_year + 1, 1, 1)::timestamp at time zone 'Africa/Accra')),
    'vendor', (select k.public_name from o join kitchens k on k.id = o.kitchen_id group by k.public_name order by sum(o.qty) desc, max(o.created_at) desc limit 1),
    'vendor_meals', (select sum(o.qty) from o group by o.kitchen_id order by sum(o.qty) desc, max(o.created_at) desc limit 1),
    'dish', (select o.item_name from o group by o.item_name order by sum(o.qty) desc limit 1)) end;
$$;

create or replace function admin_dues(p_from date, p_to date) returns json language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  return json_build_object(
    'sellers', coalesce((select json_agg(x order by x.due desc) from (
      select k.id, k.name, k.whatsapp,
             round(coalesce(sum(e.food) filter (where e.order_date between p_from and p_to), 0), 2) as food,
             round(coalesce(sum(e.fee) filter (where e.order_date between p_from and p_to), 0), 2) as fee,
             round(coalesce((select sum(x.deduction) from order_shortages x join orders o on o.id = x.order_id join pools p on p.id = o.pool_id
                              where x.kitchen_id = k.id and x.deduction > 0 and x.order_date between p_from and p_to and p.status = 'delivered'), 0), 2) as short,
             round(coalesce(sum(e.food - e.fee), 0) - coalesce((select sum(amount) from payouts py where py.kitchen_id = k.id and py.payee_type = 'seller'), 0)
                   - coalesce((select sum(x.deduction) from order_shortages x join orders o on o.id = x.order_id join pools p on p.id = o.pool_id
                                where x.kitchen_id = k.id and x.deduction > 0 and p.status = 'delivered' and o.status in ('paid', 'collected') and (o.received_at is not null or o.cashback_posted)), 0), 2) as due,
             coalesce((select sum(amount) from payouts py where py.kitchen_id = k.id and py.payee_type = 'seller'), 0) as paid
        from kitchens k
        left join (select p.kitchen_id, p.order_date, p.id,
                          coalesce((select sum((coalesce(o.quote_price, o.unit_price) + o.addons_total) * o.qty) from orders o
                                     where o.pool_id = p.id and o.status in ('paid', 'collected') and (o.received_at is not null or o.cashback_posted)), 0) as food,
                          coalesce(pool_fee(p.id), 0) as fee
                     from pools p where p.status = 'delivered') e on e.kitchen_id = k.id
       where not k.is_test group by k.id) x where x.food > 0 or x.due <> 0), '[]'::json),
    'riders', coalesce((select json_agg(x order by x.due desc) from (
      select r.id, r.name, r.phone,
             round(coalesce(sum(p.trip_cost) filter (where p.order_date between p_from and p_to), 0), 2) as trips,
             round(coalesce(sum(p.trip_cost), 0) - coalesce((select sum(amount) from payouts py where py.rider_id = r.id and py.payee_type = 'rider'), 0), 2) as due,
             coalesce((select sum(amount) from payouts py where py.rider_id = r.id and py.payee_type = 'rider'), 0) as paid
        from riders r left join pools p on p.rider_id = r.id and p.status = 'delivered' and not p.is_test
       group by r.id) x where x.trips > 0 or x.due <> 0), '[]'::json));
end $$;

create or replace function admin_money_shortages(p_from date, p_to date) returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_super() then raise exception 'Only the owner can see the money report.'; end if;
  return json_build_object(
    'days', coalesce((select json_agg(json_build_object('day', order_date, 'recovered', r, 'deducted', dd)) from (
        select order_date, round(sum(deduction) filter (where credited = 'already'), 2) as r, round(sum(deduction), 2) as dd
          from order_shortages where order_date between p_from and p_to and deduction > 0 and kitchen_id not in (select id from kitchens where is_test) group by order_date) t), '[]'::json),
    'vendors', coalesce((select json_agg(json_build_object('id', kitchen_id, 'deducted', dd)) from (
        select kitchen_id, round(sum(deduction), 2) as dd from order_shortages where order_date between p_from and p_to and deduction > 0 and kitchen_id not in (select id from kitchens where is_test) group by kitchen_id) t), '[]'::json));
end $$;

CREATE OR REPLACE FUNCTION public.admin_money_days(p_from date, p_to date)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_super() then raise exception 'Only the owner can see the money report.'; end if;
  if p_to < p_from then raise exception 'The end date is before the start date.'; end if;
  if p_to - p_from > 370 then raise exception 'Pick a period of a year or less.'; end if;
  -- Nothing before the day real use started (Settings › Reports start from)
  p_from := greatest(p_from, coalesce((select reports_from from settings where id = 1), p_from));
  return json_build_object(
    'days', coalesce((select json_agg(d order by d.day) from (
      with paid as (select o.* from orders o where o.order_date between p_from and p_to and o.status in ('paid', 'collected') and not o.is_test),
      pl as (select p.*, (select sum(qty) from paid where paid.pool_id = p.id) as meals,
                    (exists (select 1 from kitchens k where k.id = p.kitchen_id and k.delivery_mode = 'runner') or pool_free(p.id)) as no_trip
               from pools p where not p.is_test and p.order_date between p_from and p_to and p.status <> 'cancelled' and exists (select 1 from paid where paid.pool_id = p.id)),
      days as (select generate_series(p_from, p_to, interval '1 day')::date as day)
      select dd.day,
        (select count(distinct code) from paid where order_date = dd.day) as orders,
        coalesce((select sum(qty) from paid where order_date = dd.day), 0) as meals,
        round(coalesce((select sum(order_total(paid)) from paid where order_date = dd.day), 0), 2) as received,
        round(coalesce((select sum(wallet_used) from paid where order_date = dd.day), 0), 2) as wallet_used,
        round(coalesce((select sum((coalesce(quote_price, unit_price) + addons_total) * qty) from paid where order_date = dd.day), 0), 2) as food,
        round(coalesce((select sum(pool_fee(pl.id)) from pl where order_date = dd.day), 0), 2) as vendor_fee,
        round(coalesce((select sum(service_fee * case when fee_per_meal then qty else 1 end) from paid where order_date = dd.day), 0), 2) as service,
        round(coalesce((select sum(max_fee * qty) from paid where order_date = dd.day), 0), 2) as delivery_in,
        round(coalesce((select sum(coalesce(trip_cost, trip_price, pool_trip(pl.id))) from pl where order_date = dd.day and not no_trip and rider_id is not null), 0), 2) as trips_riders,
        round(coalesce((select sum(coalesce(trip_cost, trip_price, pool_trip(pl.id))) from pl where order_date = dd.day and not no_trip and rider_id is null), 0), 2) as trips_apps,
        (select count(*) from pl where order_date = dd.day and not no_trip and trip_cost is null and trip_price is null) as trips_estimated,
        -- Cashback: what was paid into wallets, plus what's still due on orders not received yet (worked out the same way)
        round(coalesce((select sum(w.amount) from wallet_entries w join orders o on o.id = w.order_id where o.order_date = dd.day and w.reason like 'Delivery cashback%'), 0)
            + coalesce((select sum(order_cashback(p2.id)) from paid p2 join pools px on px.id = p2.pool_id
                         where p2.order_date = dd.day and p2.parent_id is null and p2.user_id is not null and not p2.cashback_posted and px.status <> 'cancelled'
                           and not exists (select 1 from wallet_entries w2 where w2.order_id = p2.id and w2.reason like 'Delivery cashback%')), 0), 2) as cashback,
        (select count(*) from paid p2 join pools px on px.id = p2.pool_id
          where p2.order_date = dd.day and p2.parent_id is null and p2.user_id is not null and not p2.cashback_posted and px.status <> 'cancelled'
                           and not exists (select 1 from wallet_entries w2 where w2.order_id = p2.id and w2.reason like 'Delivery cashback%') and order_cashback(p2.id) > 0) as cashback_estimated,
        -- Wallet credit given to sort out problems with that day's orders, and credit the team added by hand that day
        round(coalesce((select sum(w.amount) from wallet_entries w join orders o on o.id = w.order_id where o.order_date = dd.day and w.reason like 'Sorted:%'), 0)
            + coalesce((select sum(w.amount) from wallet_entries w where w.order_id is null and w.created_by <> 'system' and (w.created_at at time zone 'utc')::date = dd.day), 0), 2) as credits,
        -- Paystack keeps 1.95% of each online payment (Ghana, cards and mobile money)
        round(coalesce((select sum(coalesce(pp.amount_paid, pp.amount)) * 0.0195 from paystack_payments pp join orders o on o.id = pp.order_id
                         where o.order_date = dd.day and pp.status in ('paid', 'credited')
                           -- update 53: from Settings › Payments "Customers pay the Paystack fee from", the customer pays it, not ChopPool
                           and coalesce(pp.customer_fee, 0) = 0
                           and (o.order_date < (select paystack_fee_from from settings where id = 1)) is not false), 0), 2) as paystack_fees,
        round(coalesce((select sum(w.amount) from wallet_entries w join orders o on o.id = w.order_id where o.order_date = dd.day and w.amount > 0 and (w.reason like 'Refund%' or w.reason like 'Money back%')), 0)
            + coalesce((select sum(refund_amount) from orders where order_date = dd.day and refunded_at is not null and not is_test), 0), 2) as refunds,
        round(coalesce((select sum(amount) from payouts where payee_type = 'seller' and (created_at at time zone 'utc')::date = dd.day), 0), 2) as paid_vendors,
        round(coalesce((select sum(amount) from payouts where payee_type = 'rider' and (created_at at time zone 'utc')::date = dd.day), 0), 2) as paid_riders
      from days dd) d where d.orders > 0 or d.paid_vendors > 0 or d.paid_riders > 0 or d.refunds > 0 or d.credits <> 0), '[]'::json),
    'vendors', coalesce((select json_agg(x order by x.food desc) from (
      select k.id, k.name, round(sum(f.food), 2) as food, round(sum(f.fee), 2) as fee, round(sum(f.food - f.fee), 2) as earned,
             round(coalesce((select sum(amount) from payouts py where py.kitchen_id = k.id and py.payee_type = 'seller' and (py.created_at at time zone 'utc')::date between p_from and p_to), 0), 2) as paid
        from kitchens k join (select p.kitchen_id, pool_fee(p.id) as fee,
               (select coalesce(sum((coalesce(quote_price, unit_price) + addons_total) * qty), 0) from orders o where o.pool_id = p.id and o.status in ('paid', 'collected')) as food
             from pools p where not p.is_test and p.order_date between p_from and p_to and p.status <> 'cancelled') f on f.kitchen_id = k.id
       group by k.id having sum(f.food) > 0) x), '[]'::json),
    'riders', coalesce((select json_agg(x order by x.trips desc) from (
      select r.id, r.name, count(p.id) as deliveries, round(sum(coalesce(p.trip_cost, p.trip_price, pool_trip(p.id))), 2) as trips,
             round(coalesce((select sum(amount) from payouts py where py.rider_id = r.id and py.payee_type = 'rider' and (py.created_at at time zone 'utc')::date between p_from and p_to), 0), 2) as paid
        from riders r join pools p on p.rider_id = r.id and not p.is_test and p.order_date between p_from and p_to and p.status = 'delivered'
       group by r.id) x), '[]'::json));
end $function$;

CREATE OR REPLACE FUNCTION public.admin_weekly_report(p_week_start date)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s settings; w0 date := p_week_start; w1 date := p_week_start + 6; v0 date := p_week_start - 7; v1 date := p_week_start - 1;
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  select * into s from settings where id = 1;
  -- Leave out days before real use started (Settings › Reports start from)
  w0 := greatest(w0, coalesce(s.reports_from, w0)); v0 := greatest(v0, coalesce(s.reports_from, v0));
  return (
  with o as (select o.*, coalesce(o.phone, o.user_id::text) as cust, p.status as pool_status from orders o join pools p on p.id = o.pool_id where o.order_date between v0 and w1 and not o.is_test),
  live as (select * from o where status in ('paid', 'collected', 'pending')),
  cur as (select * from live where order_date between w0 and w1),
  prev as (select * from live where order_date between v0 and v1),
  pl as (select p.*, pool_meals(p.id) as meals from pools p where p.order_date between v0 and w1 and not p.is_test),
  firsts as (select coalesce(phone, user_id::text) as cust, min(order_date) as first_day from orders where not is_test and status in ('paid', 'collected', 'pending') and order_date >= coalesce((select reports_from from settings where id = 1), '-infinity'::date) group by 1),
  head as (
    select wk, sum(qty)::int as meals, count(*) filter (where parent_id is null)::int as orders, count(distinct cust)::int as customers,
           count(distinct cust) filter (where (select first_day from firsts f where f.cust = x.cust) >= x.ws)::int as new_customers
    from (select *, 'cur' as wk, w0 as ws from cur union all select *, 'prev', v0 from prev) x group by wk),
  rep as (
    select wk, round(100.0 * count(*) filter (where n >= 2) / nullif(count(*), 0))::int as repeat_rate
    from (select 'cur' as wk, cust, count(distinct order_date) as n from live where order_date between w0 - 7 and w1 and cust in (select cust from cur) group by cust
          union all select 'prev', cust, count(distinct order_date) from live where order_date between v0 - 7 and v1 and cust in (select cust from prev) group by cust) r group by wk),
  pools_w as (
    select case when order_date >= w0 then 'cur' else 'prev' end as wk, round(avg(meals), 1) as avg_meals,
           count(*) filter (where meals >= kitchen_pool_size(kitchen_id))::int as filled, count(*)::int as pools
    from pl where status <> 'cancelled' and meals > 0 group by 1),
  canc as (select case when order_date >= w0 then 'cur' else 'prev' end as wk, count(*)::int as n from o where status = 'cancelled' group by 1)
  select json_build_object(
    'week_start', p_week_start, 'week_end', w1,
    'headline', (select json_object_agg(h.wk, json_build_object('meals', h.meals, 'orders', h.orders, 'customers', h.customers, 'new_customers', h.new_customers,
                    'repeat_rate', (select repeat_rate from rep where rep.wk = h.wk), 'avg_meals', (select avg_meals from pools_w where pools_w.wk = h.wk),
                    'pools', (select pools from pools_w where pools_w.wk = h.wk), 'filled', (select filled from pools_w where pools_w.wk = h.wk),
                    'cancelled', coalesce((select n from canc where canc.wk = h.wk), 0))) from head h),
    'money', case when is_super() then (select json_build_object(
        'food', round(coalesce(sum((coalesce(quote_price, unit_price) + addons_total) * qty), 0), 2),
        'trip_estimate', round(coalesce((select sum(pool_trip(p2.id)) from pools p2 where not p2.is_test and p2.order_date between w0 and w1 and p2.status = 'delivered'), 0), 2),
        'trip_paid', round(coalesce((select sum(p2.trip_cost) from pools p2 where not p2.is_test and p2.order_date between w0 and w1 and p2.status = 'delivered'), 0), 2),
        'commission', round(coalesce((select sum(pool_fee(p2.id)) from pools p2 where not p2.is_test and p2.order_date between w0 and w1 and p2.status <> 'cancelled'), 0), 2),
        'service_fees', round(coalesce(sum(service_fee * case when fee_per_meal then qty else 1 end), 0), 2),
        'cashback', round(coalesce(sum(case when parent_id is null and status in ('paid', 'collected') and not (parent_id is null and status in ('paid', 'collected') and not cashback_posted and created_at >= coalesce(s.cashback_ledger_from, '-infinity'::timestamptz)) then order_cashback(id) else 0 end), 0), 2),
        'cashback_pending', round(coalesce(sum(case when parent_id is null and status in ('paid', 'collected') and not cashback_posted and created_at >= coalesce(s.cashback_ledger_from, '-infinity'::timestamptz) then order_cashback(id) else 0 end), 0), 2),
        'refunds', round(coalesce((select sum(amount) from wallet_entries where amount > 0 and reason like 'Refund%' and created_at::date between w0 and w1 + 2), 0), 2),
        'momo_refunds', (select count(*) from orders where not is_test and refund_needed and order_date between w0 and w1),
        'wallets_owed', round(coalesce((select sum(wallet_balance(u)) from (select distinct user_id as u from orders where not is_test and user_id is not null union select distinct user_id from wallet_entries) us), 0), 2))
      from cur) end,
    'buildings', coalesce((select json_agg(b order by b.meals desc) from (
        select si.name, sum(c.qty)::int as meals, count(distinct c.pool_id)::int as pools,
               round(sum(c.qty)::numeric / nullif(count(distinct c.pool_id), 0), 1) as avg_pool,
               coalesce((select sum(qty) from prev where prev.site_id = si.id), 0)::int as prev_meals
        from cur c join sites si on si.id = c.site_id group by si.id, si.name order by 2 desc limit 15) b), '[]'::json),
    'quiet', coalesce((select json_agg(q) from (
        select si.name, sum(p.qty)::int as prev_meals from prev p join sites si on si.id = p.site_id
        where not exists (select 1 from cur c where c.site_id = p.site_id) group by si.name order by 2 desc) q), '[]'::json),
    'customers', coalesce((select json_agg(c2) from (
        select (array_agg(customer_name order by created_at desc))[1] as name,
               (select si.name from cur c3 join sites si on si.id = c3.site_id where c3.cust = c.cust group by si.name order by count(*) desc limit 1) as building,
               case when is_super() then max(c.phone) end as phone,
               count(*) filter (where parent_id is null)::int as orders, sum(qty)::int as meals
        from cur c group by c.cust order by sum(qty) desc, count(*) desc limit 15) c2), '[]'::json),
    'vendors', coalesce((select json_agg(v order by v.meals desc) from (
        select k.public_name as name, coalesce(sum(c.qty), 0)::int as meals,
               (select count(*) from pl where pl.kitchen_id = k.id and pl.order_date >= w0 and pl.status <> 'cancelled' and pl.meals > 0)::int as pools,
               (select count(*) from pl where pl.kitchen_id = k.id and pl.order_date >= w0 and pl.status = 'cancelled'
                  and exists (select 1 from orders x where x.pool_id = pl.id and x.cancel_reason = 'The seller did not confirm in time'))::int as expired,
               (select round(100.0 * count(*) filter (where pl.delivered_at <= pl.order_date + s.delivery_time + interval '15 minutes') / nullif(count(*) filter (where pl.delivered_at is not null), 0))
                  from pl where pl.kitchen_id = k.id and pl.order_date >= w0)::int as on_time,
               (select count(*) from o where o.kitchen_id = k.id and o.order_date >= w0 and o.cancel_reason like 'The seller can''t%')::int as declined,
               (select count(*) from (select cust from live where live.kitchen_id = k.id and live.order_date between w0 - 28 and w1 group by cust having count(distinct order_date) >= 2) r)::int as repeat_customers,
               cardinality(k.auto_days) > 0 as always_cooking,
               (select round(avg(r.rating), 1) from reviews r where r.kitchen_id = k.id and not r.hidden and r.created_at::date between w0 and w1 + 2) as rating
        from kitchens k left join cur c on c.kitchen_id = k.id where k.active
        group by k.id, k.public_name, k.auto_days having coalesce(sum(c.qty), 0) > 0
           or exists (select 1 from pl where pl.kitchen_id = k.id and pl.order_date >= w0)) v), '[]'::json),
    'riders', coalesce((select json_agg(r) from (
        select rd.name, count(*)::int as deliveries,
               round(100.0 * count(*) filter (where pl.delivered_at <= pl.order_date + s.delivery_time + interval '15 minutes') / nullif(count(*), 0))::int as on_time
        from pl join riders rd on rd.id = pl.rider_id where pl.order_date >= w0 and pl.delivered_at is not null group by rd.name order by 2 desc) r), '[]'::json)
  ));
end $function$;


-- ChopPool update 68: adding a building. When another building is within 80 m the app asks "Same building?";
-- answering "No, it's different" adds the new one (a building with the very same name is still used instead). Safe to run more than once.
drop function if exists request_site(text, text, double precision, double precision, text, text);
CREATE OR REPLACE FUNCTION public.request_site(p_name text, p_drop_point text, p_lat double precision, p_lng double precision, p_note text DEFAULT NULL::text, p_endpoint text DEFAULT NULL::text, p_force_new boolean DEFAULT false)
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
     and (lower(regexp_replace(name, '\s+', ' ', 'g')) = lower(regexp_replace(trim(p_name), '\s+', ' ', 'g'))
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
    insert into sites (name, drop_point, lat, lng, status, requested_by, request_note)
    values (trim(p_name), trim(p_drop_point), p_lat, p_lng, 'active', auth.uid(), coalesce(nullif(trim(coalesce(p_note, '')), ''), 'Added by a customer'))
    returning * into si;
  end if;
  if auth.uid() is not null or p_endpoint is not null then
    insert into site_waiters (site_id, user_id, endpoint) values (si.id, auth.uid(), p_endpoint) on conflict do nothing;
  end if;
  select count(*) into v_n from site_waiters where site_id = si.id;
  return json_build_object('id', si.id, 'name', si.name, 'status', si.status, 'joined', v_joined, 'waiting', greatest(v_n, 1));
end $function$;
grant execute on function request_site(text, text, double precision, double precision, text, text, boolean) to anon, authenticated;


-- ---------- from update69 ----------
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

-- ---------- from update70 ----------
-- ChopPool update 70: "Ordered here today" (a building's closed pools for the day, no personal details) and one number per vendor
-- (her main number always follows her WhatsApp number). Safe to run more than once.

-- ---------- 1. A building's closed pools for a day: vendor, meals, top dishes, status. No names, phones or codes ----------
create or replace function site_day_pools(p_site uuid, p_date date) returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(x order by x.started_at, x.seq), '[]'::json) from (
    select p.id, p.kitchen_id, p.seq, p.status, p.trip_price, pool_free(p.id) as free, pool_meals(p.id) as meals,
           p.created_at as started_at,
           (select coalesce(json_agg(json_build_object('name', d.item_name, 'qty', d.q) order by d.q desc, d.item_name), '[]'::json)
              from (select o.item_name, sum(o.qty)::int as q from orders o
                     where o.pool_id = p.id and o.status not in ('cancelled', 'quote_requested', 'quoted')
                     group by o.item_name order by 2 desc, 1 limit 3) d) as dishes
      from pools p
     where p.site_id = p_site and p.order_date = p_date and p.live_at is not null
       and (p.status in ('accepted', 'ready', 'picked_up', 'arriving', 'delivered')
            -- closed at cut-off but the vendor hasn't confirmed the batch yet
            or (p.status = 'collecting' and (now() at time zone 'utc') >= p.order_date + (select cutoff from settings where id = 1)))
       and (not p.is_test or is_admin())
       and pool_meals(p.id) > 0) x
$$;
grant execute on function site_day_pools(uuid, date) to anon, authenticated;

-- ---------- 2. One number per vendor ----------
-- Her main number (sign-in, alerts) always follows her WhatsApp number. A number another vendor already has is refused
-- with a clear message, instead of silently keeping the old number (which sent alerts to both). Branches keep pointing to the owner.
create or replace function kitchens_phone_sync() returns trigger
language plpgsql security definer set search_path = public as $$
declare v text; other kitchens;
begin
  if new.parent_id is not null then new.phone := null; return new; end if;
  if tg_op = 'INSERT' and new.phone is not null then return new; end if;
  if tg_op = 'UPDATE' and new.whatsapp is not distinct from old.whatsapp and new.parent_id is not distinct from old.parent_id then return new; end if;
  v := phone_norm(new.whatsapp);
  if v is null then return new; end if;
  select * into other from kitchens x where x.phone = v and not x.archived and x.id <> new.id limit 1;
  if found then
    if is_admin() then raise exception 'That WhatsApp number is already % (another vendor). Use a different number, or make one a branch of the other.', other.public_name; end if;
    raise exception 'That WhatsApp number is already used by another ChopPool vendor. Use a different number, or contact ChopPool.';
  end if;
  new.phone := v;
  return new;
end $$;
drop trigger if exists kitchens_phone_sync on kitchens;
create trigger kitchens_phone_sync before insert or update of whatsapp, parent_id on kitchens for each row execute function kitchens_phone_sync();

-- One-time clean-up: vendors whose main number still differs from their WhatsApp number get it matched.
-- Where another vendor holds that number, nothing changes and the vendor is listed to check by hand (in the result line).
with c as (
  select k.id, k.public_name, phone_norm(k.whatsapp) as v from kitchens k
   where k.parent_id is null and not k.archived and phone_norm(k.whatsapp) is not null and k.phone is distinct from phone_norm(k.whatsapp)
), ok as (
  select c.* from c where not exists (select 1 from kitchens x where x.phone = c.v and not x.archived and x.id <> c.id)
), upd as (
  update kitchens k set phone = ok.v from ok where k.id = ok.id returning k.public_name
)
select 'ChopPool database is up to date (version 70)'
       || coalesce('. Vendor numbers matched: ' || (select string_agg(public_name, ', ' order by public_name) from upd), '')
       || coalesce('. Check by hand (WhatsApp number used by another vendor): ' || (select string_agg(c.public_name, ', ' order by c.public_name) from c where c.id not in (select id from ok)), '')
       as result;

-- ---------- from update71 ----------
-- ChopPool update 71: extra plates in the same pack are received with their main order (they were only marked collected),
-- so every meal counts in "meals received" and in what's owed to the vendor. Past ones are fixed too. Safe to run more than once.


create or replace function confirm_received(p_order uuid) returns void language plpgsql security definer set search_path = public as $$
declare o orders;
begin
  select * into o from orders where id = p_order and parent_id is null and (user_id is null or user_id = auth.uid());
  if not found then raise exception 'Order not found.'; end if;
  if o.status not in ('paid', 'collected') then raise exception 'This order can''t be confirmed.'; end if;
  if o.status = 'paid' and not exists (select 1 from pools p where p.id = o.pool_id and p.status = 'delivered') then
    raise exception 'Your lunch hasn''t been delivered yet.';
  end if;
  update orders set received_at = coalesce(received_at, now()), status = 'collected',
         collected_at = coalesce(collected_at, now()), collected_by = coalesce(collected_by, 'customer')
   where id = o.id;
  update orders set status = 'collected', collected_at = coalesce(collected_at, now()), collected_by = coalesce(collected_by, 'with main order'),
         received_at = coalesce(received_at, now())
   where parent_id = o.id and status in ('paid', 'collected');
  perform housekeeping();
end $$;

CREATE OR REPLACE FUNCTION public.housekeeping()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s settings;
begin
  perform paystack_expire();   -- update 42: unpaid online orders close at cut-off (their wallet part comes back below)
  select * into s from settings where id = 1;

  -- Vendors who didn't confirm in time: confirmed payments come back to the wallet (account holders) or by MoMo (guests)
  with expired as (
    update pools set status = 'cancelled'
    where status = 'waiting' and live_at is not null and now() >= wait_deadline(created_at, order_date)   -- update 53: only pools someone has paid into
    returning id)
  update orders o set status = 'cancelled', cancel_reason = 'The seller did not confirm in time',
                      refund_due = case when o.status in ('paid', 'collected') then greatest(0, order_total(o) - o.wallet_used) else 0 end,
                      refund_needed = (o.momo_ref is not null and not (o.user_id is not null and o.status in ('paid', 'collected')))
  from expired e where o.pool_id = e.id and o.status <> 'cancelled';

  -- Payment never found by the time orders close: cancelled; anything that did arrive (short payment) goes back
  update orders set status = 'cancelled', cancel_reason = 'Payment not received',
                    refund_due = coalesce(amount_received, 0),
                    refund_needed = coalesce(amount_received, 0) > 0 and user_id is null
  where status = 'pending' and pay_issue is not null and (now() at time zone 'utc') >= order_date + s.cutoff;

  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.refund_due, 'Money back: payment was short, code ' || o.code, o.id
  from orders o
  where o.status = 'cancelled' and o.cancel_reason = 'Payment not received' and o.refund_due > 0 and o.user_id is not null and not o.refund_needed
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.reason like 'Money back:%');

  -- Wallet part of any cancelled order goes back to the wallet
  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.wallet_used, 'Refund: ' || coalesce(o.cancel_reason, 'order cancelled'), o.id
  from orders o
  where o.status = 'cancelled' and o.wallet_used > 0 and o.user_id is not null
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.amount > 0 and w.reason like 'Refund:%');

  -- MoMo part of a confirmed payment, for account holders, once (never when ChopPool refunds the MoMo instead)
  insert into wallet_entries (user_id, amount, reason, order_id)
  select o.user_id, o.refund_due, 'Money back: the vendor didn''t confirm, code ' || o.code, o.id
  from orders o
  where o.status = 'cancelled' and o.refund_due > 0 and o.user_id is not null and not o.refund_needed
    and not exists (select 1 from wallet_entries w where w.order_id = o.id and w.reason like 'Money back:%');

  update orders set status = 'cancelled', cancel_reason = 'Custom order not paid before cut-off'
  where status in ('quote_requested', 'quoted')
    and (now() at time zone 'utc') >= order_date + s.cutoff;

  -- Custom orders: the seller must price in time, and the customer must pay inside the payment window
  update orders o set status = 'cancelled', cancel_reason = 'The seller didn''t price your request in time'
   where o.status = 'quote_requested' and (now() at time zone 'utc') >= o.order_date + s.cutoff - make_interval(mins => s.quote_pay_min);
  update orders set status = 'cancelled', cancel_reason = 'Custom order not paid in time'
   where status = 'quoted' and quote_pay_by is not null and now() > quote_pay_by + interval '30 seconds';

  -- "Got my food" confirms itself a while after handover, unless a problem was reported
  -- Counted from when the rider marks the pool Delivered (or from the code check, whichever came first)
  update orders o set received_at = now(), status = 'collected', collected_at = coalesce(o.collected_at, now()), collected_by = coalesce(o.collected_by, 'auto')
    from pools p
   where p.id = o.pool_id and o.parent_id is null and o.status in ('paid', 'collected') and o.received_at is null and o.problem is null
     and ((p.status = 'delivered' and p.delivered_at is not null and p.delivered_at + make_interval(mins => s.auto_receive_min) <= now())
          or (o.collected_at is not null and o.collected_at + make_interval(mins => s.auto_receive_min) <= now()));
  -- Extra plates in the same bag follow their main order
  update orders c set status = 'collected', collected_at = coalesce(c.collected_at, now()), collected_by = coalesce(c.collected_by, 'with main order'),
         received_at = coalesce(c.received_at, m.received_at)
    from orders m
   where c.parent_id = m.id and c.status in ('paid', 'collected') and c.received_at is null and m.received_at is not null;

  -- Cashback: posted once, as a fixed wallet line, when the order is received (or its pool was delivered a while ago).
  -- Orders from before the ledger started keep the old timing (after cut-off) so no balance changes.
  with e as (
    select o.id, o.user_id, o.code, order_cashback(o.id) as cb
      from orders o join pools p on p.id = o.pool_id
     where o.parent_id is null and o.user_id is not null and not o.cashback_posted
       and o.status in ('paid', 'collected') and p.status <> 'cancelled'
       and (o.problem is null or o.problem_resolved_at is not null)
       and ((s.cashback_ledger_from is not null and o.created_at < s.cashback_ledger_from and (now() at time zone 'utc') >= o.order_date + s.cutoff)
            or o.received_at is not null
            or (p.status = 'delivered' and p.delivered_at is not null and p.delivered_at + make_interval(mins => s.auto_receive_min) <= now()))
     for update of o skip locked),
  ins as (
    insert into wallet_entries (user_id, amount, reason, order_id)
    select e.user_id, e.cb, 'Delivery cashback, code ' || e.code, e.id from e where e.cb > 0
      and not exists (select 1 from wallet_entries w where w.order_id = e.id and w.reason like 'Delivery cashback%')
    returning 1)
  update orders set cashback_posted = true where id in (select id from e);
  -- update 53: a pool nobody paid into goes away quietly once orders close and nothing is left in it
  update pools p set status = 'cancelled'
   where p.live_at is null and p.status in ('waiting', 'collecting')
     and (now() at time zone 'utc') >= p.order_date + s.cutoff + interval '15 minutes'
     and not exists (select 1 from orders o where o.pool_id = p.id and o.status <> 'cancelled');
end $function$;

-- Past extra plates: received when their main order was (or, for older orders paid out by cashback, when it was collected)
with fixed as (
  update orders c set received_at = coalesce(m.received_at, m.collected_at, c.collected_at, now()), status = 'collected',
         collected_at = coalesce(c.collected_at, m.collected_at, now()), collected_by = coalesce(c.collected_by, 'with main order')
    from orders m
   where c.parent_id = m.id and c.received_at is null and c.status in ('paid', 'collected')
     and (m.received_at is not null or m.cashback_posted) and m.status in ('paid', 'collected')
  returning c.id
)
select 'ChopPool database is up to date (version 71)' || coalesce('. Extra plates now counted as received: ' || nullif((select count(*) from fixed), 0), '')
       || coalesce('. Vendors to check by hand (WhatsApp number used by another vendor): ' || (select string_agg(k.public_name, ', ' order by k.public_name) from kitchens k
            where k.parent_id is null and not k.archived and phone_norm(k.whatsapp) is not null and k.phone is distinct from phone_norm(k.whatsapp)), '') as result;

-- ---------- from update72 ----------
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

select 1;
