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

select 'ChopPool database is up to date (version 63)' as result;
