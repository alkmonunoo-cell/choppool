-- ChopPool update 64: vendor terms version 2 (ChopPool collects customer payments as the vendor's collection agent)
-- Safe to run more than once.
alter table kitchens add column if not exists terms_v int not null default 0;   -- terms version the vendor accepted

create or replace function kitchen_accept_terms(p_token text)
returns json language plpgsql security definer set search_path = public as $$
declare k kitchens; r numeric; f int;
begin
  select * into k from kitchens where token = p_token and active;
  if not found then raise exception 'This vendor link is not valid.'; end if;
  r := vendor_fee_rate_of(k.id); f := vendor_fee_free_of(k.id);
  update kitchens set fee_ack = r, fee_free_ack = f, terms_v = greatest(terms_v, 2) where id = k.id;
  update pools set fee_rate = r, fee_free = f where kitchen_id = k.id and status = 'waiting';
  return json_build_object('rate', r, 'free', f, 'terms_v', 2);
end $$;

-- Which terms version this vendor accepted (her page asks again when it's behind)
create or replace function kitchen_terms_v(p_token text) returns int
language sql stable security definer set search_path = public as $$
  select terms_v from kitchens where token = p_token and active;
$$;
grant execute on function kitchen_terms_v(text) to anon, authenticated;

select 'ChopPool database is up to date (version 64)' as result;
