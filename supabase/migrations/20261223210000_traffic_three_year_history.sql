-- Daily figures for the last 1096 days (3 years), oldest first and ending today, for ranges longer than 30 days.
-- "days" keeps its 30 + 30 day shape for admin tabs that still run the previous version.
do $patch$
declare
  src text;
  anchor text := $sql$    'days', jsonb_build_object($sql$;
  history text := $sql$    'history', jsonb_build_object(
      'sales', private.order_series(target_store, (today_start at time zone 'Asia/Jerusalem')::date - 1095, 1096, 'day', 'sum'),
      'orders', private.order_series(target_store, (today_start at time zone 'Asia/Jerusalem')::date - 1095, 1096, 'day', 'count'),
      'visits', private.event_series(target_store, ((today_start at time zone 'Asia/Jerusalem')::date - 1095)::timestamp at time zone 'Asia/Jerusalem', 1096, 'day', 'page_view', 'count'),
      'purchases', private.event_series(target_store, ((today_start at time zone 'Asia/Jerusalem')::date - 1095)::timestamp at time zone 'Asia/Jerusalem', 1096, 'day', 'purchase', 'count')
    ),
$sql$;
begin
  src := replace(pg_get_functiondef('public.store_traffic_snapshot(uuid)'::regprocedure), chr(13), '');
  if position('''history''' in src) > 0 then
    return;
  end if;
  if position(anchor in src) = 0 then
    raise exception 'store_traffic_snapshot days moved';
  end if;
  execute replace(src, anchor, replace(history, chr(13), '') || anchor);
end
$patch$;
