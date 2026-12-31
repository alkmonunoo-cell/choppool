-- ChopPool update 70: "Ordered here today" (a building's closed pools for the day, no personal details) and one number per vendor
-- (her main number always follows her WhatsApp number). Safe to run more than once.

-- ---------- 1. A building's closed pools for a day: vendor, meals, top dishes, status. No names, phones or codes ----------
create or replace function site_day_pools(p_site uuid, p_date date) returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(x order by x.started_at, x.seq), '[]'::json) from (
    select p.id, p.kitchen_id, p.seq, p.status, p.trip_price, pool_free(p.id) as free, pool_meals(p.id) as meals,
           p.created_at as started_at,
           (select coalesce(json_agg(json_build_object('name', d.item_name, 'qty', d.q) order by d.q desc, d.item_name), '[]'::json)
              from (select o.item_name, sum(o.qty)::int as q from orders o
                     where o.pool_id = p.id and o.status not in ('cancelled', 'quote_requested', 'quoted')
                     group by o.item_name order by 2 desc, 1 limit 3) d) as dishes
      from pools p
     where p.site_id = p_site and p.order_date = p_date and p.live_at is not null
       and (p.status in ('accepted', 'ready', 'picked_up', 'arriving', 'delivered')
            -- closed at cut-off but the vendor hasn't confirmed the batch yet
            or (p.status = 'collecting' and (now() at time zone 'utc') >= p.order_date + (select cutoff from settings where id = 1)))
       and (not p.is_test or is_admin())
       and pool_meals(p.id) > 0) x
$$;
grant execute on function site_day_pools(uuid, date) to anon, authenticated;

-- ---------- 2. One number per vendor ----------
-- Her main number (sign-in, alerts) always follows her WhatsApp number. A number another vendor already has is refused
-- with a clear message, instead of silently keeping the old number (which sent alerts to both). Branches keep pointing to the owner.
create or replace function kitchens_phone_sync() returns trigger
language plpgsql security definer set search_path = public as $$
declare v text; other kitchens;
begin
  if new.parent_id is not null then new.phone := null; return new; end if;
  if tg_op = 'INSERT' and new.phone is not null then return new; end if;
  if tg_op = 'UPDATE' and new.whatsapp is not distinct from old.whatsapp and new.parent_id is not distinct from old.parent_id then return new; end if;
  v := phone_norm(new.whatsapp);
  if v is null then return new; end if;
  select * into other from kitchens x where x.phone = v and not x.archived and x.id <> new.id limit 1;
  if found then
    if is_admin() then raise exception 'That WhatsApp number is already % (another vendor). Use a different number, or make one a branch of the other.', other.public_name; end if;
    raise exception 'That WhatsApp number is already used by another ChopPool vendor. Use a different number, or contact ChopPool.';
  end if;
  new.phone := v;
  return new;
end $$;
drop trigger if exists kitchens_phone_sync on kitchens;
create trigger kitchens_phone_sync before insert or update of whatsapp, parent_id on kitchens for each row execute function kitchens_phone_sync();

-- One-time clean-up: vendors whose main number still differs from their WhatsApp number get it matched.
-- Where another vendor holds that number, nothing changes and the vendor is listed to check by hand.
create temp table if not exists u70_fixed (name text, note text) on commit preserve rows;
truncate u70_fixed;
with c as (
  select k.id, k.public_name, phone_norm(k.whatsapp) as v from kitchens k
   where k.parent_id is null and not k.archived and phone_norm(k.whatsapp) is not null and k.phone is distinct from phone_norm(k.whatsapp)
), ok as (
  select c.* from c where not exists (select 1 from kitchens x where x.phone = c.v and not x.archived and x.id <> c.id)
), upd as (
  update kitchens k set phone = ok.v from ok where k.id = ok.id returning k.public_name
)
insert into u70_fixed select public_name, 'matched' from upd
union all select c.public_name, 'number already used by another vendor' from c where c.id not in (select id from ok);

select 'ChopPool database is up to date (version 70)'
       || coalesce('. Vendor numbers matched: ' || (select string_agg(name, ', ' order by name) from u70_fixed where note = 'matched'), '')
       || coalesce('. Check by hand (WhatsApp number used by another vendor): ' || (select string_agg(name, ', ' order by name) from u70_fixed where note <> 'matched'), '')
       as result;
