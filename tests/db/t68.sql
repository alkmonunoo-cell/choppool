-- update 68: "Same building?" when another is within 80 m
\pset tuples_only on
begin;
select id as s1, lat, lng, name as n1 from sites where active and status = 'active' and lat is not null order by name limit 1 \gset
set role anon;
select 'R1 within 80 m, not confirmed: uses the existing building', (request_site('Some Other Tower', 'Gate', :lat + 0.0003, :lng) ->> 'id') = :'s1' as ok;
select (request_site('Some Other Tower', 'Gate', :lat + 0.0003, :lng, null, null, true)) as r2 \gset
select 'R2 "No, it''s different": a new building, live straight away', (:'r2'::json ->> 'id') <> :'s1' and (:'r2'::json ->> 'status') = 'active' and not (:'r2'::json ->> 'joined')::boolean as ok;
select 'R3 the very same name nearby is still the same building (update 72: far away is another office)', (request_site(:'n1', 'Gate', :lat + 0.005, :lng, null, null, true) ->> 'id') = :'s1' as ok;
select 'R4 old calls (6 values) still work', (request_site('Yet Another Place', 'Gate', :lat + 0.0002, :lng, null, null) ->> 'id') is not null as ok;
reset role;
rollback;
