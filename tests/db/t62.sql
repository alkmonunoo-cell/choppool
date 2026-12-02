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
-- update 61: ChopFam
select 'F1 three ChopPoolers at the building', (fam_stats(:'s1') ->> 'members')::int = 3 as ok;
set role anon; select 'F2 guests: no savings', fam_stats(:'s1') ->> 'saved' is null as ok; reset role;
insert into wallet_entries (user_id, amount, reason, order_id) values ('c5c5c5c5-0000-0000-0000-000000005701', 12.5, 'Delivery cashback, code X-1', :'o1'), ('c5c5c5c5-0000-0000-0000-000000005701', 99, 'Refund: test', :'o1');
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000005701","email":"a@x.com"}'; set role authenticated;
select 'F3 savings = cashback only', (fam_stats(:'s1') ->> 'saved')::numeric = 12.5 as ok;
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000005702","email":"b@x.com"}'; set role authenticated;
select 'F5 this month = 12.5, last month 0', (fam_stats(:'s1') ->> 'month')::numeric = 12.5 and (fam_stats(:'s1') ->> 'last_month')::numeric = 0 from (select set_config('request.jwt.claims', '{"sub":"c5c5c5c5-0000-0000-0000-000000005701"}', true)) x;
reset role;
update wallet_entries set created_at = date_trunc('month', now()) - interval '3 days' where user_id = 'c5c5c5c5-0000-0000-0000-000000005701' and reason like 'Delivery cashback%';
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000005701","email":"a@x.com"}'; set role authenticated;
select 'F6 moved to last month', (fam_stats(:'s1') ->> 'month')::numeric = 0 and (fam_stats(:'s1') ->> 'last_month')::numeric = 12.5 and (fam_stats(:'s1') ->> 'saved')::numeric = 12.5 as ok;
reset role;
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000005702","email":"b@x.com"}'; set role authenticated;
select 'F4 someone else sees their own (0)', (fam_stats(:'s1') ->> 'saved')::numeric = 0 as ok; reset role;
rollback;
