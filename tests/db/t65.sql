\pset tuples_only on
begin;
create function t_fails(q text) returns text language plpgsql as $f$ begin execute q; return 'NO ERROR'; exception when others then return sqlerrm; end $f$;
grant execute on function t_fails(text) to public;
update settings set cutoff = '23:59', accept_timeout_min = 20 where id = 1;
select id as s1 from sites where name like 'Pent%' \gset
select k.id as k1, k.token as tk from kitchens k where k.active and not k.added_by_customer and k.lat is not null and k.delivery_mode <> 'runner' order by name limit 1 \gset
select kitchen_accept_terms(:'tk');
update kitchens set auto_days = '{1,2,3,4,5,6,7}' where id = :'k1';
update menu_items set active = false where kitchen_id = :'k1';
insert into menu_items (kitchen_id, name, price, addons, active) values (:'k1', 'Waakye', 30, '[{"name":"Fish","price":10},{"name":"Egg","price":5},{"name":"Wele","price":8}]', true) returning id as iw \gset
insert into menu_items (kitchen_id, name, price, active) values (:'k1', 'Jollof', 25, true) returning id as ij \gset
insert into menu_items (kitchen_id, name, price, active) values (:'k1', 'Banku', 45, true) returning id as ib \gset
insert into admins (email, role) values ('boss@x.com', 'super'), ('help@x.com', 'coordinator') on conflict (email) do update set role = excluded.role;
-- A: sold out today blocks new orders
set role anon; select kitchen_sold_out(:'tk', :'ij', '', true); reset role;
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000005701","email":"a@x.com"}'; set role authenticated;
select 'E1 sold-out dish refused:', t_fails(format('select place_order(%L, %L, 1, %L, %L, %L, null, null, null, false, null)', :'s1', :'ij', 'Ama', '0240005701', 'MP57000001'));
reset role;
set role anon; select kitchen_sold_out(:'tk', :'iw', 'Wele', true); reset role;
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000005701","email":"a@x.com"}'; set role authenticated;
select 'E2 sold-out extra refused:', t_fails(format('select place_order(%L, %L, 1, %L, %L, %L, %L::text[], null, null, false, null)', :'s1', :'iw', 'Ama', '0240005701', 'MP57000002', '{Wele}'));
reset role;
set role anon; select kitchen_sold_out(:'tk', :'ij', '', false); reset role;
-- B: three paid orders (two with Fish), orders closed
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000005701","email":"a@x.com"}'; set role authenticated;
select (place_order(:'s1', :'iw', 2, 'Ama', '0240005701', 'MP57000003', '{Fish}', null, null, false, null) ->> 'id') as o1 \gset
reset role;
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000005702","email":"b@x.com"}'; set role authenticated;
select (place_order(:'s1', :'iw', 1, 'Kofi', '0240005702', 'MP57000004', '{Fish,Egg}', null, null, false, null) ->> 'id') as o2 \gset
reset role;
set request.jwt.claims = '';
select (place_order(:'s1', :'iw', 1, 'Guest', '0240005703', 'MP57000005', '{}', null, null, false, null) ->> 'id') as o3 \gset
update orders set status = 'paid' where id in (:'o1', :'o2', :'o3');
update pools set status = 'accepted' where id = (select pool_id from orders where id = :'o1');
-- update 65: wallet balances by day, and my_year
insert into profiles (user_id, email, name, phone) values ('c5c5c5c5-0000-0000-0000-000000005701', 'a@x.com', 'Ama', '0240005701') on conflict (user_id) do update set name = excluded.name;
insert into wallet_entries (user_id, amount, reason, created_at) values
  ('c5c5c5c5-0000-0000-0000-000000005701', 20, 'Delivery cashback, code X-1', now() - interval '3 days'),
  ('c5c5c5c5-0000-0000-0000-000000005701', -5, 'Lunch, code X-2', now() - interval '3 days' + interval '1 hour'),
  ('c5c5c5c5-0000-0000-0000-000000005701', 7.5, 'Delivery cashback, code X-3', now()),
  ('c5c5c5c5-0000-0000-0000-000000005702', 3, 'Sorted: test', now());
select (now() at time zone 'Africa/Accra')::date as d \gset
select ((now() - interval '3 days') at time zone 'Africa/Accra')::date as d3 \gset
select 'B1 three days ago: Ama opening 0, +20, -5, closing 15', (select (r ->> 'opening')::numeric = 0 and (r ->> 'added')::numeric = 20 and (r ->> 'used')::numeric = 5 and (r ->> 'closing')::numeric = 15
  from json_array_elements(wallet_balances_on(:'d3') -> 'rows') r where r ->> 'name' = 'Ama') as ok;
select 'B2 today: opening 15, +7.5, closing 22.5; total includes Kofi', (select (r ->> 'opening')::numeric = 15 and (r ->> 'closing')::numeric = 22.5 from json_array_elements(wallet_balances_on(:'d') -> 'rows') r where r ->> 'name' = 'Ama')
  and (wallet_balances_on(:'d') ->> 'total')::numeric = 25.5 as ok;
select 'B3 before anything: empty', json_array_length(wallet_balances_on(:'d3'::date - 10) -> 'rows') = 0 as ok;
insert into admins (email, role) values ('boss@x.com', 'super') on conflict (email) do update set role = excluded.role;
set request.jwt.claims = '{"sub":"b0b0b0b0-0000-0000-0000-000000000001","email":"boss@x.com"}'; set role authenticated;
select 'B4 owner can download', (admin_wallet_balances(:'d') ->> 'total')::numeric = 25.5 as ok;
select 'E1 not a future day:', t_fails(format('select admin_wallet_balances(%L)', :'d'::date + 1));
select 'E2 raw function closed to signed-in users:', t_fails(format('select wallet_balances_on(%L)', :'d'));
reset role;
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000005701","email":"a@x.com"}'; set role authenticated;
select 'E3 customer cannot download:', t_fails(format('select admin_wallet_balances(%L)', :'d'));
select 'Y1 my year: 2 meals, 1 pool, saved 27.5, vendor named', (my_year(extract(year from current_order_date())::int) ->> 'meals')::int = 2 and (my_year(extract(year from current_order_date())::int) ->> 'pools')::int = 1
  and (my_year(extract(year from current_order_date())::int) ->> 'saved')::numeric = 27.5 and my_year(extract(year from current_order_date())::int) ->> 'vendor' is not null as ok;
reset role; set role anon;
select 'E4 guests: no year card', t_fails('select my_year(2026)');
reset role;
rollback;
