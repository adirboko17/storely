-- The live funnel (carts, checkouts, purchased) used a 30 minute window while the
-- visitor count beside it uses 5 minutes, so the funnel could exceed the visitors.

do $$
declare
  definition text;
begin
  definition := pg_get_functiondef('public.store_traffic_snapshot(uuid)'::regprocedure);
  if position('interval ''30 minutes''' in definition) = 0 then
    raise exception 'store_traffic_snapshot 30 minute window not found';
  end if;
  execute replace(definition, 'interval ''30 minutes''', 'interval ''5 minutes''');
end;
$$;
