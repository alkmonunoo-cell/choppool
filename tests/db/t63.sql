\pset tuples_only on
begin;
create function t_fails(q text) returns text language plpgsql as $f$ begin execute q; return 'NO ERROR'; exception when others then return sqlerrm; end $f$;
grant execute on function t_fails(text) to public;
create table if not exists auth.users (id uuid primary key, email text, phone text, created_at timestamptz default now(), raw_user_meta_data jsonb);
insert into admins (email, role) values ('boss@x.com', 'super') on conflict (email) do update set role = excluded.role;
insert into auth.users (id, email, created_at) values
  ('00000000-0000-0000-0000-0000000063a1', 'a@x.com', now()), ('00000000-0000-0000-0000-0000000063a2', 'b@x.com', now() - interval '1 hour'),
  ('00000000-0000-0000-0000-0000000063a3', 'c@x.com', now() - interval '8 days'), ('00000000-0000-0000-0000-0000000063a4', 'boss@x.com', now()),
  ('00000000-0000-0000-0000-0000000063a5', 'old@x.com', now() - interval '400 days');
set request.jwt.claims = '{"sub":"b0b0b0b0-0000-0000-0000-000000000001","email":"boss@x.com"}'; set role authenticated;
select 'W1 12 weeks, oldest first', json_array_length(admin_signups_weekly()) = 12 and (admin_signups_weekly() -> 0 ->> 'week') < (admin_signups_weekly() -> 11 ->> 'week') as ok;
select 'W2 this week: 2 (team not counted)', (admin_signups_weekly() -> 11 ->> 'signups')::int = 2 as ok;
select 'W3 last week: 1', (admin_signups_weekly() -> 10 ->> 'signups')::int = 1 as ok;
select 'W4 weeks asked, capped 4..52', json_array_length(admin_signups_weekly(2)) = 4 and json_array_length(admin_signups_weekly(99)) = 52 as ok;
reset role;
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000006301","email":"a@x.com"}'; set role authenticated;
select 'E1 customers cannot see it:', t_fails('select admin_signups_weekly()');
reset role; set role anon;
select 'E2 anon:', t_fails('select admin_signups_weekly()');
reset role;
rollback;
