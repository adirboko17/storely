-- Sales and order counts come from the orders themselves, so manual orders and orders from before tracking are included.
-- Orders of 0 (gifts, collaborations) are left out. Site purchases stay available as "purchases", for the conversion rate.

create or replace function private.order_series(target_store uuid, first_day date, bucket_count integer, bucket_unit text, aggregate_mode text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(coalesce(bucket.total, 0) order by slot.n), '[]'::jsonb)
  from generate_series(0, bucket_count - 1) as slot(n)
  left join (
    select
      (
        case
          when bucket_unit = 'hour' then extract(hour from sale.created_at at time zone 'Asia/Jerusalem')
          else (sale.created_at at time zone 'Asia/Jerusalem')::date - first_day
        end
      )::int as n,
      case when aggregate_mode = 'sum' then sum(sale.total) else count(*)::numeric end as total
    from public.orders as sale
    where sale.store_id = target_store
      and sale.order_number is not null
      and sale.financial_status in ('paid', 'partially_refunded', 'refunded')
      and sale.total > 0
      and sale.created_at >= first_day::timestamp at time zone 'Asia/Jerusalem'
      and sale.created_at < (
        first_day + case when bucket_unit = 'hour' then 1 else bucket_count end
      )::timestamp at time zone 'Asia/Jerusalem'
    group by 1
  ) as bucket on bucket.n = slot.n;
$$;

revoke all on function private.order_series(uuid, date, integer, text, text) from public, anon, authenticated;

do $patch$
declare
  src text;
  part record;
  day record;
  old_text text;
  new_text text;
  local_day text;
begin
  src := replace(pg_get_functiondef('public.store_traffic_snapshot(uuid)'::regprocedure), chr(13), '');
  if position('order_series' in src) > 0 then
    return;
  end if;

  for day in
    select * from (values
      ('today_start', 'tomorrow_start'),
      ('yesterday_start', 'today_start')
    ) as v(day_start, day_end)
  loop
    local_day := format('(%s at time zone ''Asia/Jerusalem'')::date', day.day_start);

    old_text := format($sql$      'orders', (
        select count(*)::int from public.storefront_events as event
        where event.store_id = target_store and event.name = 'purchase'
          and event.occurred_at >= %s and event.occurred_at < %s
      ),
      'sales', (
        select coalesce(sum(event.amount), 0) from public.storefront_events as event
        where event.store_id = target_store and event.name = 'purchase'
          and event.occurred_at >= %s and event.occurred_at < %s
      ),$sql$, day.day_start, day.day_end, day.day_start, day.day_end);
    new_text := format($sql$      'purchases', (
        select count(*)::int from public.storefront_events as event
        where event.store_id = target_store and event.name = 'purchase'
          and event.occurred_at >= %s and event.occurred_at < %s
      ),
      'orders', (
        select coalesce(sum(slot.value::numeric), 0)
        from jsonb_array_elements_text(private.order_series(target_store, %s, 24, 'hour', 'count')) as slot(value)
      ),
      'sales', (
        select coalesce(sum(slot.value::numeric), 0)
        from jsonb_array_elements_text(private.order_series(target_store, %s, 24, 'hour', 'sum')) as slot(value)
      ),$sql$, day.day_start, day.day_end, local_day, local_day);
    old_text := replace(old_text, chr(13), '');
    if position(old_text in src) = 0 then
      raise exception 'store_traffic_snapshot % totals moved', day.day_start;
    end if;
    src := replace(src, old_text, replace(new_text, chr(13), ''));

    old_text := format($sql$'ordersByHour', private.event_series(target_store, %s, 24, 'hour', 'purchase', 'count')$sql$, day.day_start);
    if position(old_text in src) = 0 then
      raise exception 'store_traffic_snapshot % hourly orders moved', day.day_start;
    end if;
    src := replace(src, old_text, format(
      $sql$'purchasesByHour', private.event_series(target_store, %s, 24, 'hour', 'purchase', 'count'), 'ordersByHour', private.order_series(target_store, %s, 24, 'hour', 'count')$sql$,
      day.day_start, local_day
    ));

    old_text := format($sql$'salesByHour', private.event_series(target_store, %s, 24, 'hour', 'purchase', 'sum')$sql$, day.day_start);
    if position(old_text in src) = 0 then
      raise exception 'store_traffic_snapshot % hourly sales moved', day.day_start;
    end if;
    src := replace(src, old_text, format(
      $sql$'salesByHour', private.order_series(target_store, %s, 24, 'hour', 'sum')$sql$, local_day
    ));
  end loop;

  for part in
    select * from (values
      ('sales', 'orders', 'purchases', 'day_window_start', 29),
      ('previousSales', 'previousOrders', 'previousPurchases', 'previous_window_start', 59)
    ) as v(sales_key, orders_key, purchases_key, window_start, days_back)
  loop
    local_day := format('(today_start at time zone ''Asia/Jerusalem'')::date - %s', part.days_back);

    old_text := format($sql$'%s', private.event_series(target_store, %s, 30, 'day', 'purchase', 'sum')$sql$, part.sales_key, part.window_start);
    if position(old_text in src) = 0 then
      raise exception 'store_traffic_snapshot % moved', part.sales_key;
    end if;
    src := replace(src, old_text, format(
      $sql$'%s', private.order_series(target_store, %s, 30, 'day', 'sum')$sql$, part.sales_key, local_day
    ));

    old_text := format($sql$'%s', private.event_series(target_store, %s, 30, 'day', 'purchase', 'count')$sql$, part.orders_key, part.window_start);
    if position(old_text in src) = 0 then
      raise exception 'store_traffic_snapshot % moved', part.orders_key;
    end if;
    src := replace(src, old_text, format(
      $sql$'%s', private.event_series(target_store, %s, 30, 'day', 'purchase', 'count'), '%s', private.order_series(target_store, %s, 30, 'day', 'count')$sql$,
      part.purchases_key, part.window_start, part.orders_key, local_day
    ));
  end loop;

  execute src;
end
$patch$;
