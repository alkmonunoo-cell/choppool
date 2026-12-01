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

select 'ChopPool database is up to date (version 57)' as result;
