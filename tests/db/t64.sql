\pset tuples_only on
begin;
select k.token as tk from kitchens k where k.active order by name limit 1 \gset
set role anon;
select 'T1 not accepted yet: 0', kitchen_terms_v(:'tk') = 0 as ok;
select 'T2 accept returns version 2', (kitchen_accept_terms(:'tk') ->> 'terms_v')::int = 2 as ok;
select 'T3 now 2', kitchen_terms_v(:'tk') = 2 as ok;
select 'T4 bad link: null', kitchen_terms_v('nope') is null as ok;
reset role;
rollback;
