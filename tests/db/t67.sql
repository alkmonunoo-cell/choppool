-- update 67: test vendor and test building (team only, never in real money or numbers), "Near you" distance and ChopPoolers threshold settings
\pset tuples_only on
begin;
create function t_fails(q text) returns text language plpgsql as $f$ begin execute q; return 'NO ERROR'; exception when others then return sqlerrm; end $f$;
grant execute on function t_fails(text) to public;
create table if not exists auth.users (id uuid primary key, email text, phone text, created_at timestamptz default now(), raw_user_meta_data jsonb);
insert into auth.users (id, email) values ('c5c5c5c5-0000-0000-0000-000000006701', 'a@x.com'), ('c5c5c5c5-0000-0000-0000-000000006702', 'b@x.com'),
  ('c5c5c5c5-0000-0000-0000-0000000067b0', 'boss@x.com'), ('c5c5c5c5-0000-0000-0000-0000000067c0', 'help@x.com') on conflict do nothing;
insert into admins (email, role) values ('boss@x.com', 'super'), ('help@x.com', 'coordinator') on conflict (email) do update set role = excluded.role;
update settings set cutoff = '23:59', accept_timeout_min = 20 where id = 1;
select 'S1 settings defaults: 400 m, 5 people', near_m = 400 and fam_min = 5 as ok from settings where id = 1;
select id as s1 from sites where name like 'Pent%' \gset
select k.id as k1, k.token as tk from kitchens k where k.active and not k.added_by_customer and k.lat is not null and k.delivery_mode <> 'runner' order by name limit 1 \gset
select kitchen_accept_terms(:'tk');
update kitchens set auto_days = '{1,2,3,4,5,6,7}' where id = :'k1';
update menu_items set active = false where kitchen_id = :'k1';
insert into menu_items (kitchen_id, name, price, addons, active) values (:'k1', 'Waakye', 30, '[{"name":"Fish","price":10},{"name":"Egg","price":5}]', true) returning id as iw \gset
-- Real day: three paid orders, a refunded extra, delivered with cashback
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000006701","email":"a@x.com"}'; set role authenticated;
select (place_order(:'s1', :'iw', 2, 'Ama', '0240006701', 'MP67000003', '{Fish}', null, null, false, null) ->> 'id') as o1 \gset
reset role; set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000006702","email":"b@x.com"}'; set role authenticated;
select (place_order(:'s1', :'iw', 1, 'Kofi', '0240006702', 'MP67000004', '{Fish,Egg}', null, null, false, null) ->> 'id') as o2 \gset
reset role; set request.jwt.claims = '';
update orders set status = 'paid' where id in (:'o1', :'o2');
select pool_id as p1 from orders where id = :'o1' \gset
update pools set status = 'accepted', accepted_at = now() where id = :'p1';
select kitchen_out_of(:'tk', 'Waakye', 'Egg');
update order_shortages set decide_by = now() - interval '1 minute'; select shortage_expire();
update pools set status = 'delivered', delivered_at = now(), picked_up_at = now() where id = :'p1';
update orders set status = 'collected', received_at = now() where pool_id = :'p1' and status = 'paid';
select housekeeping();
select current_order_date() as d \gset
-- Fingerprints of every report, before any test data
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-0000000067b0","email":"boss@x.com"}'; set role authenticated;
select md5(concat_ws('|', admin_money_days(:'d'::date - 3, :'d'::date + 1), admin_weekly_report(date_trunc('week', :'d'::date)::date), admin_dues(:'d'::date - 30, :'d'::date + 1),
  admin_account_stats(), admin_money_shortages(:'d'::date - 3, :'d'::date + 1))) as rep0 \gset
reset role; set request.jwt.claims = ''; set role anon;
select md5(concat_ws('|', board_data(:'d') -> 'pools', board_data(:'d') -> 'activity', (select count(*) from public_sites), (select count(*) from public_menus), (select count(*) from public_pools))) as pub0 \gset
reset role;
select count(*) || '/' || coalesce(sum(amount), 0) as wal0 from wallet_entries \gset
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000006701","email":"a@x.com"}'; set role authenticated; select md5(my_year(extract(year from :'d'::date)::int)::text) as my0 \gset
reset role;
-- A test building and a test vendor
insert into sites (name, drop_point, lat, lng, active, status, is_test) values ('ChopPool Test Tower', 'Reception', 5.6, -0.18, true, 'active', true) returning id as ts \gset
insert into kitchens (name, public_name, whatsapp, active, lat, lng, is_test, auto_days, delivery_mode) values ('Test Vendor', 'Test Kitchen', '0249996701', true, 5.6, -0.18, true, '{1,2,3,4,5,6,7}', 'rider') returning id as tk2id, token as tk2 \gset
select kitchen_accept_terms(:'tk2');
insert into menu_items (kitchen_id, name, price, addons, active) values (:'tk2id', 'Test Jollof', 40, '[{"name":"Fish","price":15}]', true) returning id as ti \gset
select 'T1 new vendors and buildings are real by default', not is_test as ok from kitchens where id = :'k1';
-- Only the team sees them
set role anon;
select 'V1 customers don''t see the test building', not exists (select 1 from public_sites where id = :'ts') as ok;
select 'V2 customers don''t see the test vendor', not exists (select 1 from public_menus where id = :'tk2id') as ok;
reset role; set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000006701","email":"a@x.com"}'; set role authenticated;
select 'V3 signed-in customers don''t either', not exists (select 1 from public_sites where id = :'ts') and not exists (select 1 from public_menus where id = :'tk2id') as ok;
select 'E1 a customer can''t order there:', t_fails(format('select place_order(%L, %L, 1, %L, %L, %L, null, null, null, false, null)', :'ts', :'ti', 'Ama', '0240006701', 'PAYSTACK'));
reset role; set request.jwt.claims = '';
select 'E2 a guest can''t order there:', t_fails(format('select place_order(%L, %L, 1, %L, %L, %L, null, null, null, false, null)', :'ts', :'ti', 'G', '0240006709', 'PAYSTACK'));
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-0000000067c0","email":"help@x.com"}'; set role authenticated;
select 'V4 the team sees both', exists (select 1 from public_sites where id = :'ts' and is_test) and exists (select 1 from public_menus where id = :'tk2id' and is_test) as ok;
select 'E3 a real vendor at the test building:', t_fails(format('select place_order(%L, %L, 1, %L, %L, %L, null, null, null, false, null)', :'ts', :'iw', 'Help', '0240006710', 'PAYSTACK'));
select 'E4 the test vendor at a real building:', t_fails(format('select place_order(%L, %L, 1, %L, %L, %L, null, null, null, false, null)', :'s1', :'ti', 'Help', '0240006710', 'PAYSTACK'));
-- The team orders, marks it paid (no Paystack), with wallet ticked
select (place_order(:'ts', :'ti', 2, 'Help', '0240006710', 'TEST0001', '{Fish}', null, null, true, null) ->> 'id') as to1 \gset
select 'T2 test order flagged, waiting for payment', is_test and status = 'pending' as ok from orders where id = :'to1';
select 'T3 marked paid by the team', test_order_paid(:'to1') as ok;
reset role;
select 'T4 paid, ref TEST', status = 'paid' and momo_ref = 'TEST' as ok from orders where id = :'to1';
select pool_id as tp from orders where id = :'to1' \gset
select 'T5 its pool is a test pool', is_test as ok from pools where id = :'tp';
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000006701","email":"a@x.com"}'; set role authenticated;
select 'E5 customers can''t mark orders paid:', t_fails(format('select test_order_paid(%L)', :'to1'));
select 'V5 customers don''t see the test pool', not exists (select 1 from public_pools where id = :'tp') and not exists (select 1 from json_array_elements(board_data(:'d') -> 'pools') p where p ->> 'id' = :'tp') as ok;
reset role; set request.jwt.claims = '';
-- The vendor side works as normal: list, confirm, out of something (refund), packed, delivered with cashback
set role anon;
select 'T6 the test vendor sees the order', (select count(*) from json_array_elements(kitchen_view(:'tk2', :'d'::date) -> 'pools') p where p ->> 'id' = :'tp') = 1 as ok;
reset role;
update pools set status = 'accepted', accepted_at = now() where id = :'tp';
set role anon; select (kitchen_out_of(:'tk2', 'Test Jollof', 'Fish') ->> 'orders')::int as nout \gset
reset role;
update order_shortages set decide_by = now() - interval '1 minute'; select shortage_expire();
set role anon; select kitchen_update(:'tk2', :'tp', 'ready'); reset role;
update pools set status = 'delivered', delivered_at = now(), picked_up_at = now() where id = :'tp';
update orders set status = 'collected', received_at = now() where pool_id = :'tp' and status = 'paid';
select housekeeping();
select 'T7 shortage ran on the test order', :nout = 1 and exists (select 1 from order_shortages where order_id = :'to1') as ok;
select 'M1 no wallet money moved (no payment, refund or cashback)', count(*) || '/' || coalesce(sum(amount), 0) = :'wal0' as ok from wallet_entries;
-- Every report and public number is exactly as before
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-0000000067b0","email":"boss@x.com"}'; set role authenticated;
select 'M2 money, weekly, dues, accounts and shortage reports unchanged', md5(concat_ws('|', admin_money_days(:'d'::date - 3, :'d'::date + 1), admin_weekly_report(date_trunc('week', :'d'::date)::date), admin_dues(:'d'::date - 30, :'d'::date + 1),
  admin_account_stats(), admin_money_shortages(:'d'::date - 3, :'d'::date + 1))) = :'rep0' as ok;
reset role; set request.jwt.claims = ''; set role anon;
select 'M3 public board, activity, buildings, vendors and pools unchanged', md5(concat_ws('|', board_data(:'d') -> 'pools', board_data(:'d') -> 'activity', (select count(*) from public_sites), (select count(*) from public_menus), (select count(*) from public_pools))) = :'pub0' as ok;
reset role;
-- Switches
select 'E6 a vendor with real orders can''t become a test one:', t_fails(format('update kitchens set is_test = true where id = %L', :'k1'));
select 'E7 a building with real orders can''t either:', t_fails(format('update sites set is_test = true where id = %L', :'s1'));
select 'E8 testing can''t be switched off before clearing:', t_fails(format('update kitchens set is_test = false where id = %L', :'tk2id'));
-- Clear test data
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000006701","email":"a@x.com"}'; set role authenticated;
select 'E9 customers can''t clear test data:', t_fails('select admin_clear_test()');
reset role; set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-0000000067c0","email":"help@x.com"}'; set role authenticated;
select (admin_clear_test() ->> 'orders')::int as cleared \gset
reset role; set request.jwt.claims = '';
select 'C1 test orders and pools gone', :cleared = 1 and not exists (select 1 from orders where is_test) and not exists (select 1 from pools where is_test) as ok;
select 'C2 real orders untouched', (select count(*) from orders where id in (:'o1', :'o2')) = 2 as ok;
select 'C3 now testing can be switched off', t_fails(format('update kitchens set is_test = false where id = %L', :'tk2id')) = 'NO ERROR' as ok;
rollback;
