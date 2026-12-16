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

select 'ChopPool database is up to date (version 66)' as result;
