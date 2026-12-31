-- update 70: "Ordered here today" (site_day_pools) and one number per vendor
\pset tuples_only on
begin;
create function t_fails(q text) returns text language plpgsql as $f$ begin execute q; return 'NO ERROR'; exception when others then return sqlerrm; end $f$;
grant execute on function t_fails(text) to public;
create table if not exists auth.users (id uuid primary key, email text, phone text, created_at timestamptz default now(), raw_user_meta_data jsonb);
insert into auth.users (id, email) values ('c5c5c5c5-0000-0000-0000-000000007001', 'a@x.com'), ('c5c5c5c5-0000-0000-0000-000000007002', 'b@x.com'),
  ('c5c5c5c5-0000-0000-0000-0000000070b0', 'boss@x.com') on conflict do nothing;
insert into admins (email, role) values ('boss@x.com', 'super') on conflict (email) do update set role = excluded.role;
update settings set cutoff = '23:59', accept_timeout_min = 20 where id = 1;
select id as s1 from sites where name like 'Pent%' \gset
select k.id as k1, k.token as tk, k.public_name as kn from kitchens k where k.active and not k.added_by_customer and k.lat is not null and k.delivery_mode <> 'runner' and k.parent_id is null order by name limit 1 \gset
select kitchen_accept_terms(:'tk');
update kitchens set auto_days = '{1,2,3,4,5,6,7}' where id = :'k1';
update menu_items set active = false where kitchen_id = :'k1';
insert into menu_items (kitchen_id, name, price, addons, active) values (:'k1', 'Banku and Okro', 30, '[]', true) returning id as ib \gset
insert into menu_items (kitchen_id, name, price, addons, active) values (:'k1', 'Fufu and Light Soup', 35, '[]', true) returning id as if \gset
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000007001","email":"a@x.com"}'; set role authenticated;
select (place_order(:'s1', :'ib', 3, 'Ama', '0240007001', 'MP70000001', '{}', null, null, false, null) ->> 'id') as o1 \gset
reset role; set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000007002","email":"b@x.com"}'; set role authenticated;
select (place_order(:'s1', :'if', 1, 'Kofi', '0240007002', 'MP70000002', '{}', null, null, false, null) ->> 'id') as o2 \gset
reset role; set request.jwt.claims = '';
update orders set status = 'paid' where id in (:'o1', :'o2');
select pool_id as p1, order_date as d from orders where id = :'o1' \gset
set role anon;
select 'D1 an open pool is not listed', json_array_length(site_day_pools(:'s1', :'d')) = 0 as ok;
reset role;
update settings set cutoff = '00:00' where id = 1;
set role anon;
select 'D1b after cut-off, a pool the vendor hasn''t confirmed yet is listed', (site_day_pools(:'s1', :'d') -> 0 ->> 'status') = 'collecting' as ok;
reset role;
update settings set cutoff = '23:59' where id = 1;
update pools set status = 'accepted', accepted_at = now() where id = :'p1';
set role anon;
select site_day_pools(:'s1', :'d') -> 0 as r \gset
select 'D2 a closed pool is listed with its meals', (:'r'::json ->> 'meals')::int = 4 and :'r'::json ->> 'kitchen_id' = :'k1' and :'r'::json ->> 'status' = 'accepted' as ok;
select 'D3 top dishes, most first', (:'r'::json -> 'dishes' -> 0 ->> 'name') = 'Banku and Okro' and (:'r'::json -> 'dishes' -> 0 ->> 'qty')::int = 3 and (:'r'::json -> 'dishes' -> 1 ->> 'qty')::int = 1 as ok;
select 'D4 nothing personal in it', :'r'::text !~* '(Ama|Kofi|0240007|MP7000|"code"|"phone"|customer)' as ok;
select 'D5 another day or building: nothing', json_array_length(site_day_pools(:'s1', (:'d'::date + 1))) = 0 as ok;
reset role;
update pools set is_test = true where id = :'p1';
set role anon;
select 'D6 test pools are hidden from customers', json_array_length(site_day_pools(:'s1', :'d')) = 0 as ok;
reset role;
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-0000000070b0","email":"boss@x.com"}'; set role authenticated;
select 'D7 the team still sees test pools', json_array_length(site_day_pools(:'s1', :'d')) = 1 as ok;
reset role; set request.jwt.claims = '';
update pools set is_test = false where id = :'p1';

-- One number per vendor
insert into kitchens (name, public_name, whatsapp, active, lat, lng) values ('Other', 'Other Kitchen', '0249997001', true, 5.6, -0.18) returning id as k2 \gset
select 'N1 a new vendor gets her main number from WhatsApp', phone = '233249997001' as ok from kitchens where id = :'k2';
update kitchens set whatsapp = '0249997002' where id = :'k1';
select 'N2 changing WhatsApp moves the main number too', phone = '233249997002' as ok from kitchens where id = :'k1';
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-0000000070b0","email":"boss@x.com"}'; set role authenticated;
select 'N3 the team is told which vendor has the number', t_fails('update kitchens set whatsapp = ''024 999 7001'' where id = ''' || :'k1' || '''') like '%already Other Kitchen%' as ok;
reset role; set request.jwt.claims = '';
select 'N4 others get a general message', t_fails('update kitchens set whatsapp = ''0249997001'' where id = ''' || :'k1' || '''') like 'That WhatsApp number is already used by another ChopPool vendor%' as ok;
select 'N5 nothing changed after a refusal', phone = '233249997002' and whatsapp = '0249997002' as ok from kitchens where id = :'k1';
update kitchens set parent_id = :'k1', whatsapp = '0249997001' where id = :'k2';
select 'N6 a branch keeps no main number of its own', phone is null as ok from kitchens where id = :'k2';
-- clean-up: an old mismatch is matched; one that clashes is listed
insert into kitchens (name, public_name, whatsapp, active, lat, lng) values ('Old', 'Old Kitchen', '0249997003', true, 5.6, -0.18) returning id as k3 \gset
update kitchens set phone = '233249990000' where id = :'k3';
select 'N7 setup: old vendor has two numbers', phone <> phone_norm(whatsapp) as ok from kitchens where id = :'k3';
rollback;
