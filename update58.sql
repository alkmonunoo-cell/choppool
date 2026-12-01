-- ChopPool update 58: what's owed to each vendor now takes off items she didn't have (update 57)
-- Safe to run more than once.
create or replace function admin_dues(p_from date, p_to date) returns json language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Team members only.'; end if;
  return json_build_object(
    'sellers', coalesce((select json_agg(x order by x.due desc) from (
      select k.id, k.name, k.whatsapp,
             round(coalesce(sum(e.food) filter (where e.order_date between p_from and p_to), 0), 2) as food,
             round(coalesce(sum(e.fee) filter (where e.order_date between p_from and p_to), 0), 2) as fee,
             round(coalesce((select sum(x.deduction) from order_shortages x join orders o on o.id = x.order_id join pools p on p.id = o.pool_id
                              where x.kitchen_id = k.id and x.deduction > 0 and x.order_date between p_from and p_to and p.status = 'delivered'), 0), 2) as short,
             round(coalesce(sum(e.food - e.fee), 0) - coalesce((select sum(amount) from payouts py where py.kitchen_id = k.id and py.payee_type = 'seller'), 0)
                   - coalesce((select sum(x.deduction) from order_shortages x join orders o on o.id = x.order_id join pools p on p.id = o.pool_id
                                where x.kitchen_id = k.id and x.deduction > 0 and p.status = 'delivered' and o.status in ('paid', 'collected') and (o.received_at is not null or o.cashback_posted)), 0), 2) as due,
             coalesce((select sum(amount) from payouts py where py.kitchen_id = k.id and py.payee_type = 'seller'), 0) as paid
        from kitchens k
        left join (select p.kitchen_id, p.order_date, p.id,
                          coalesce((select sum((coalesce(o.quote_price, o.unit_price) + o.addons_total) * o.qty) from orders o
                                     where o.pool_id = p.id and o.status in ('paid', 'collected') and (o.received_at is not null or o.cashback_posted)), 0) as food,
                          coalesce(pool_fee(p.id), 0) as fee
                     from pools p where p.status = 'delivered') e on e.kitchen_id = k.id
       group by k.id) x where x.food > 0 or x.due <> 0), '[]'::json),
    'riders', coalesce((select json_agg(x order by x.due desc) from (
      select r.id, r.name, r.phone,
             round(coalesce(sum(p.trip_cost) filter (where p.order_date between p_from and p_to), 0), 2) as trips,
             round(coalesce(sum(p.trip_cost), 0) - coalesce((select sum(amount) from payouts py where py.rider_id = r.id and py.payee_type = 'rider'), 0), 2) as due,
             coalesce((select sum(amount) from payouts py where py.rider_id = r.id and py.payee_type = 'rider'), 0) as paid
        from riders r left join pools p on p.rider_id = r.id and p.status = 'delivered'
       group by r.id) x where x.trips > 0 or x.due <> 0), '[]'::json));
end $$;

select 'ChopPool database is up to date (version 58)' as result;
