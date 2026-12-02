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

select 'ChopPool database is up to date (version 62)' as result;
