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

select 'ChopPool database is up to date (version 60)' as result;
