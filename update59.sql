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

select 'ChopPool database is up to date (version 59)' as result;
