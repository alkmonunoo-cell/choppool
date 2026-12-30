-- update 69: menu sections
\pset tuples_only on
begin;
select k.id as kid, k.token as tok from kitchens k where k.active and exists (select 1 from menu_items m where m.kitchen_id = k.id and m.active) order by k.public_name limit 1 \gset
select id as i1, name as n1, price as p1 from menu_items where kitchen_id = :'kid' and active order by sort_order, name limit 1 \gset
set role anon;
select vendor_set_menu(:'tok', jsonb_build_array(jsonb_build_object('id', :'i1', 'name', :'n1', 'price', :p1, 'section', '  Rice meals  ')));
reset role;
select 'S1 a dish gets its section (trimmed)', (select section from menu_items where id = :'i1') = 'Rice meals' as ok;
set role anon;
select vendor_set_menu(:'tok', jsonb_build_array(jsonb_build_object('id', :'i1', 'name', :'n1', 'price', :p1)));
reset role;
select 'S2 an older app (no section sent) keeps it', (select section from menu_items where id = :'i1') = 'Rice meals' as ok;
set role anon;
select vendor_set_menu(:'tok', jsonb_build_array(jsonb_build_object('id', :'i1', 'name', :'n1', 'price', :p1, 'section', '')));
reset role;
select 'S3 clearing it removes the section', (select section from menu_items where id = :'i1') is null as ok;
set role anon;
select vendor_set_menu(:'tok', jsonb_build_array(jsonb_build_object('id', :'i1', 'name', :'n1', 'price', :p1, 'section', 'Soups'), jsonb_build_object('name', 'Light soup and fufu', 'price', 45, 'section', repeat('x', 50))));
reset role;
select 'S4 a new dish keeps its section (max 30 letters)', (select char_length(section) from menu_items where kitchen_id = :'kid' and name = 'Light soup and fufu') = 30 as ok;
select 'S5 the vendor page lists sections', (select count(*) from json_array_elements(kitchen_view(:'tok', current_date) -> 'menu') e where e ->> 'section' = 'Soups') = 1 as ok;
set role anon;
select 'S6 customers can read sections', (select section from menu_items where id = :'i1') = 'Soups' as ok;
reset role;
-- setup form
update kitchens set setup_status = 'draft' where id = :'kid';
set role anon;
select vendor_setup_save(:'tok', '{}'::jsonb, '[{"name":"Waakye special","price":40,"section":"Local dishes"},{"name":"Plain rice","price":20}]'::jsonb, false) is not null as saved \gset
reset role;
select 'S7 setup form saves sections', (select string_agg(coalesce(section, '-'), ',' order by sort_order) from menu_items where kitchen_id = :'kid' and name in ('Waakye special', 'Plain rice')) = 'Local dishes,-' as ok;
select 'S8 setup form reads them back', (select count(*) from json_array_elements(vendor_setup_get(:'tok') -> 'items') e where e ->> 'section' = 'Local dishes') = 1 as ok;
rollback;
