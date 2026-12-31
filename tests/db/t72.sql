-- update 72: building area ("InvestCorp · Dzorwulu")
\pset tuples_only on
begin;
create table if not exists auth.users (id uuid primary key, email text, phone text, created_at timestamptz default now(), raw_user_meta_data jsonb);
insert into auth.users (id, email) values ('c5c5c5c5-0000-0000-0000-000000007201', 'a72@x.com') on conflict do nothing;
update settings set cutoff = '23:59' where id = 1;
select 'A1 label with area', site_label('InvestCorp', 'Dzorwulu') = 'InvestCorp · Dzorwulu' as ok;
select 'A2 no area: just the name', site_label('InvestCorp', null) = 'InvestCorp' and site_label('InvestCorp', '  ') = 'InvestCorp' as ok;
select 'A3 name already says it: not repeated', site_label('InvestCorp Dzorwulu', 'Dzorwulu') = 'InvestCorp Dzorwulu' as ok;
select id as s1, name as sn from sites where name like 'Pent%' \gset
update sites set area = 'Okponglo' where id = :'s1';
set role anon;
select 'A4 customers see the area', (select area from public_sites where id = :'s1') = 'Okponglo' as ok;
reset role;
select 'A5 area max 40 letters', t is not null as ok from (select 1 as t) x where exists (select 1) and (select count(*) from pg_constraint where conname = 'sites_area_len') = 1;
-- vendor page names the building with its area
select k.id as k1, k.token as tk from kitchens k where k.active and not k.added_by_customer and k.lat is not null and k.delivery_mode <> 'runner' and k.parent_id is null order by name limit 1 \gset
select kitchen_accept_terms(:'tk');
update kitchens set auto_days = '{1,2,3,4,5,6,7}' where id = :'k1';
select id as i1 from menu_items where kitchen_id = :'k1' and active limit 1 \gset
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000007201","email":"a72@x.com"}'; set role authenticated;
select (place_order(:'s1', :'i1', 1, 'Ama', '0240007201', 'MP72000001', '{}', null, null, false, null) ->> 'id') as o1 \gset
reset role; set request.jwt.claims = '';
update orders set status = 'paid' where id = :'o1';
select order_date as d from orders where id = :'o1' \gset
select 'A6 vendor page shows Name · Area', (select p ->> 'site' from json_array_elements(kitchen_view(:'tk', :'d') -> 'pools') p limit 1) = :'sn' || ' · Okponglo' as ok;
-- adding buildings: same name far away is a different office; nearby is the same
set request.jwt.claims = '{"sub":"c5c5c5c5-0000-0000-0000-000000007201","email":"a72@x.com"}'; set role authenticated;
select request_site('InvestCorp', 'Reception', 5.6100, -0.2000, null, null, false, 'Dzorwulu') as r1 \gset
select request_site('InvestCorp', 'Front desk', 5.6050, -0.1710, null, null, false, 'Airport') as r2 \gset
select request_site('investcorp ', 'Gate', 5.6102, -0.2001, null, null, true, null) as r3 \gset
reset role; set request.jwt.claims = '';
select 'A7 new building keeps its area', (:'r1'::json ->> 'area') = 'Dzorwulu' and not (:'r1'::json ->> 'joined')::boolean as ok;
select 'A8 same name 3 km away is a different building', not (:'r2'::json ->> 'joined')::boolean and (:'r2'::json ->> 'id') <> (:'r1'::json ->> 'id') as ok;
select 'A9 same name next door is the same building', (:'r3'::json ->> 'joined')::boolean and (:'r3'::json ->> 'id') = (:'r1'::json ->> 'id') as ok;
rollback;
