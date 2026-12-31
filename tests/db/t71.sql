-- update 71: extra plates are received with their main order (counted in meals received and in what's owed to the vendor)
\pset tuples_only on
begin;
create table if not exists auth.users (id uuid primary key, email text, phone text, created_at timestamptz default now(), raw_user_meta_data jsonb);
insert into auth.users (id, email) values ('c5c5c5c5-0000-0000-0000-000000007101', 'ama71@x.com'), ('c5c5c5c5-0000-0000-0000-0000000071b0', 'boss@x.com') on conflict do nothing;
insert into admins (email, role) values ('boss@x.com', 'super') on conflict (email) do update set role = excluded.role;
update settings set cutoff = '23:59', special_cutoff = '23:00', max_meals = 30, auto_receive_min = 120 where id = 1;
select id as s1 from sites where name like 'Pent%' \gset
select k.id as k1, k.token as tk from kitchens k where k.active and not k.added_by_customer and k.parent_id is null order by name limit 1 \gset
update menu_items set active = false where kitchen_id = :'k1';
insert into menu_items (kitchen_id, name, price, addons, active) values (:'k1', 'Banku and Okro', 60, '[]', true) returning id as i1 \gset
insert into menu_items (kitchen_id, name, price, addons, active) values (:'k1', 'Fufu and Light Soup', 60, '[]', true) returning id as i2 \gset
select kitchen_accept_terms(:'tk');
-- One customer, one pack, two different meals (the second is an extra plate on the same code)
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000007101","email":"ama71@x.com"}'; set role authenticated;
select place_basket(:'s1', jsonb_build_array(jsonb_build_object('item', :'i1', 'qty', 1), jsonb_build_object('item', :'i2', 'qty', 1)), 'Ama', '0240007101', 'REF-71A', false) as b \gset
reset role; set request.jwt.claims = '';
select (:'b'::json ->> 'id') as bm \gset
select 'X0 the pack has a main order and an extra plate', (select count(*) from orders where parent_id = :'bm') = 1 as ok;
update orders set status = 'paid' where id = :'bm' or parent_id = :'bm';
select pool_id as p1, order_date as d from orders where id = :'bm' \gset
update pools set status = 'delivered', delivered_at = now(), picked_up_at = now() where id = :'p1';
-- Got my food once: both meals received
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000007101","email":"ama71@x.com"}'; set role authenticated;
select confirm_received(:'bm');
reset role; set request.jwt.claims = '';
select 'X1 one Got my food receives both meals', (select count(*) from orders where (id = :'bm' or parent_id = :'bm') and received_at is not null and status = 'collected') = 2 as ok;
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-0000000071b0","email":"boss@x.com"}'; set role authenticated;
select 'X2 the vendor is owed for both meals', (select (s ->> 'food')::numeric from json_array_elements(admin_dues(:'d', :'d') -> 'sellers') s where s ->> 'id' = :'k1') = 120 as ok;
reset role; set request.jwt.claims = '';
-- Confirmed by itself after the wait: the extra plate follows
update orders set received_at = null, status = 'paid', collected_at = null, collected_by = null where id = :'bm' or parent_id = :'bm';
update pools set delivered_at = now() - interval '3 hours' where id = :'p1';
select housekeeping();
select 'X3 confirmed automatically: both meals received', (select count(*) from orders where (id = :'bm' or parent_id = :'bm') and received_at is not null) = 2 as ok;
-- Cashback: still once, on the main order only
select 'X4 cashback is posted once for the pack', (select count(*) from wallet_entries where order_id in (select id from orders where id = :'bm' or parent_id = :'bm') and reason like 'Delivery cashback%') <= 1 as ok;
rollback;
