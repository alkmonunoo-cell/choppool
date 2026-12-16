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
-- update 66: WhatsApp for vendors
update kitchens set whatsapp = '0244 066 001' where id = :'k1';
select 'W1 her number saved as 233…', (select phone from kitchens where id = :'k1') = '233244066001' as ok;
select 'W2a found by her number', (select count(*) from wa_kitchens('0244066001') where id = :'k1') = 1 as ok;
select 'W2b found in +233 format', (select count(*) from wa_kitchens('+233 24 406 6001') where id = :'k1') = 1 as ok;
select 'W2c unknown number finds nobody', (select count(*) from wa_kitchens('0209999999')) = 0 as ok;
set role anon;
select 'E1 guests cannot look up vendors by phone:', t_fails('select * from wa_kitchens(''0244066001'')');
select 'E2 guests cannot read WhatsApp messages:', t_fails('select * from wa_inbox');
select 'W3 WhatsApp on by default', kitchen_wa(:'tk') as ok;
select kitchen_wa_set(:'tk', false);
select 'W4 switched off', kitchen_wa(:'tk') = false as ok;
select kitchen_wa_set(:'tk', true);
select 'E3 bad link:', t_fails('select kitchen_wa_set(''nope'', false)');
reset role;
-- Money: 4 meals paid (2 Waakye+Fish = 80, Waakye+Fish+Egg = 45, Waakye = 30 → 155), minus fee, minus an extra she didn't have
select pool_id as p1 from orders where id = :'o1' \gset
select coalesce(pool_fee(:'p1'), 0) as fee \gset
set role anon;
select 'M1 food 155, fee, nothing deducted yet', (kitchen_day_money(:'tk') ->> 'food')::numeric = 155 and (kitchen_day_money(:'tk') ->> 'fee')::numeric = :fee
  and (kitchen_day_money(:'tk') ->> 'receive')::numeric = 155 - :fee as ok;
select (kitchen_out_of(:'tk', 'Waakye', 'Fish') ->> 'orders')::int as n_out \gset
reset role;
select 'M2 two orders had Fish', :n_out = 2 as ok;
update order_shortages set decide_by = now() - interval '1 minute' where kitchen_id = :'k1';
select shortage_expire();
set role anon;
select 'M3 refunded Fish (2×10 + 1×10 = 30) taken off', (kitchen_day_money(:'tk') ->> 'short')::numeric = 30 and (kitchen_day_money(:'tk') ->> 'receive')::numeric = 125 - :fee as ok;
-- Packed, then undo within 10 minutes
select kitchen_update(:'tk', :'p1', 'ready');
select kitchen_unready(:'tk', :'p1') as u1 \gset
reset role;
select 'U1 undo puts it back to packing', :'u1'::boolean and (select status from pools where id = :'p1') = 'accepted' as ok;
set role anon;
select kitchen_update(:'tk', :'p1', 'ready');
reset role;
update pools set ready_at = now() - interval '11 minutes' where id = :'p1';
set role anon;
select kitchen_unready(:'tk', :'p1') as u2 \gset
reset role;
select 'U2 too late to undo', not :'u2'::boolean and (select status from pools where id = :'p1') = 'ready' as ok;
rollback;
