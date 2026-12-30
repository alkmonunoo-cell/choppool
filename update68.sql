-- ChopPool update 68: adding a building. When another building is within 80 m the app asks "Same building?";
-- answering "No, it's different" adds the new one (a building with the very same name is still used instead). Safe to run more than once.
drop function if exists request_site(text, text, double precision, double precision, text, text);
CREATE OR REPLACE FUNCTION public.request_site(p_name text, p_drop_point text, p_lat double precision, p_lng double precision, p_note text DEFAULT NULL::text, p_endpoint text DEFAULT NULL::text, p_force_new boolean DEFAULT false)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare si sites; v_joined boolean := false; v_n int;
begin
  if char_length(trim(coalesce(p_name, ''))) < 3 then raise exception 'Add the building''s name.'; end if;
  if char_length(trim(coalesce(p_drop_point, ''))) < 3 then raise exception 'Say where the food should be dropped, like "Main gate".'; end if;
  if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then raise exception 'Drop a pin on the map first.'; end if;
  if p_endpoint is not null and (p_endpoint !~ '^https://' or length(p_endpoint) > 1000) then p_endpoint := null; end if;
  -- Already on ChopPool (or already asked for)? Same name, or a building within 80 m: use that one instead of a copy.
  -- update 68: the app asks first when one is within 80 m; "No, it's different" sends p_force_new, and then only the same name counts
  select * into si from sites
   where status in ('active', 'pending') and not archived
     and (lower(regexp_replace(name, '\s+', ' ', 'g')) = lower(regexp_replace(trim(p_name), '\s+', ' ', 'g'))
          or (not coalesce(p_force_new, false) and lat is not null and dist_m(lat, lng, p_lat, p_lng) <= 80))
   order by (status = 'active') desc, created_at limit 1;
  if found then
    v_joined := true;
  else
    if (select count(*) from site_waiters w where w.created_at > now() - interval '1 day'
        and ((auth.uid() is not null and w.user_id = auth.uid()) or (p_endpoint is not null and w.endpoint = p_endpoint))) >= 5
     or (select count(*) from sites where requested_by is not null and created_at > now() - interval '1 day') >= 300 then
      raise exception 'Too many building requests today. Please try again tomorrow.';
    end if;
    -- New buildings go live straight away; the team reviews them and merges any duplicates
    insert into sites (name, drop_point, lat, lng, status, requested_by, request_note)
    values (trim(p_name), trim(p_drop_point), p_lat, p_lng, 'active', auth.uid(), coalesce(nullif(trim(coalesce(p_note, '')), ''), 'Added by a customer'))
    returning * into si;
  end if;
  if auth.uid() is not null or p_endpoint is not null then
    insert into site_waiters (site_id, user_id, endpoint) values (si.id, auth.uid(), p_endpoint) on conflict do nothing;
  end if;
  select count(*) into v_n from site_waiters where site_id = si.id;
  return json_build_object('id', si.id, 'name', si.name, 'status', si.status, 'joined', v_joined, 'waiting', greatest(v_n, 1));
end $function$;
grant execute on function request_site(text, text, double precision, double precision, text, text, boolean) to anon, authenticated;

select 'ChopPool database is up to date (version 68)' as result;
