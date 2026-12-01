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

select 'ChopPool database is up to date (version 61)' as result;
