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

select 'ChopPool database is up to date (version 65)' as result;
