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
-- C: vendor: out of Fish -> the two orders with Fish get a choice
set role anon;
select 'S1 out of Fish: 2 orders affected', (kitchen_out_of(:'tk', 'Waakye', 'Fish') ->> 'orders')::int = 2 as ok;
select 'S2 second tap does nothing new', (kitchen_out_of(:'tk', 'Waakye', 'Fish') ->> 'orders')::int = 0 as ok;
reset role;
select 'S3 Fish now sold out for the day', exists (select 1 from sold_out where item_id = :'iw' and addon = 'Fish') as ok;
select 'S4 customers told (bell)', (select count(*) from notifications where tag in ('short-' || :'o1', 'short-' || :'o2')) = 2 as ok;
select id as x1 from order_shortages where order_id = :'o1' \gset
select id as x2 from order_shortages where order_id = :'o2' \gset
select 'S5 value: Fish x 2 plates = 20', (select value from order_shortages where id = :'x1') = 20 as ok;
-- D: customer 1 swaps Fish for Egg (5 cheaper per plate -> 10 back), customer 2 takes money back
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000005701","email":"a@x.com"}'; set role authenticated;
select 'S6 options: Egg (not Wele, sold out)', (select json_agg(x ->> 'name')::text from json_array_elements((select x -> 'options' from json_array_elements(my_shortages()) x where x ->> 'id' = :'x1')) x) = '["Egg"]' as ok;
select 'E3 not my shortage:', t_fails(format('select shortage_answer(%L, null)', :'x2'));
select 'S7 swap', (shortage_answer(:'x1', 'Egg') ->> 'refund')::numeric = 10 as ok;
reset role;
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000005702","email":"b@x.com"}'; set role authenticated;
select 'S8 money back', (shortage_answer(:'x2') ->> 'refund')::numeric = 10 as ok;
reset role;
select 'S9 wallet refunds + vendor deductions', (select sum(amount) from wallet_entries where order_id in (:'o1', :'o2') and reason like 'Refund:%') = 20
   and (select sum(deduction) from order_shortages where order_id in (:'o1', :'o2')) = 20 as ok;
select 'S10 vendor sees swap and refund', (select count(*) from json_array_elements(kitchen_shortages(:'tk') -> 'shortages') x where x ->> 'status' in ('swapped', 'refunded')) = 2 as ok;
-- E: whole dish out; guest doesn't answer -> after 15 minutes the meal is cancelled and refunded (mobile money)
set role anon; select kitchen_out_of(:'tk', 'Waakye', ''); reset role;
select id as x3 from order_shortages where order_id = :'o3' \gset
update order_shortages set decide_by = now() - interval '1 minute' where id = :'x3';
select shortage_expire();
select 'S11 guest meal cancelled, MoMo refund due', (select status = 'cancelled' and refund_needed and refund_due = order_total(orders) from orders where id = :'o3') as ok;
select 'S12 meal-cancel takes nothing extra off the vendor', (select deduction = 0 and credited = 'cancelled' from order_shortages where id = :'x3') as ok;
-- F: team records an item after the fact, customer already credited (a Sorted credit)
set request.jwt.claims = '{"sub":"b0b0b0b0-0000-0000-0000-000000000001","email":"boss@x.com"}'; set role authenticated;
select 'E4 more than the food:', t_fails(format('select admin_shortage(%L, %L, 999, %L)', :'o1', 'Shito', 'already'));
select admin_shortage(:'o1', 'Shito', 6, 'already');
select 'S13 report: recovered 6, deducted 26 for the vendor', (select (d ->> 'recovered')::numeric = 6 and (d ->> 'deducted')::numeric = 26 from json_array_elements(admin_money_shortages(current_order_date(), current_order_date()) -> 'days') d)
   and (select (v ->> 'deducted')::numeric = 26 from json_array_elements(admin_money_shortages(current_order_date(), current_order_date()) -> 'vendors') v where v ->> 'id' = :'k1') as ok;
reset role;
set request.jwt.claims = '{"sub":"b0b0b0b0-0000-0000-0000-000000000002","email":"help@x.com"}'; set role authenticated;
select 'E5 support cannot credit wallet:', t_fails(format('select admin_shortage(%L, %L, 5, %L)', :'o1', 'Egg', 'wallet'));
select 'E6 support cannot see money:', t_fails(format('select admin_money_shortages(%L, %L)', current_date, current_date));
reset role;
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000005701","email":"a@x.com"}'; set role authenticated;
select 'E7 customer cannot use the team tool:', t_fails(format('select admin_shortage(%L, %L, 5, %L)', :'o1', 'Egg', 'already'));
select 'S14 customer cannot read the shortage table', (select count(*) from order_shortages) = 0 as ok;
reset role;
rollback;
