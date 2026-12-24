-- The call to Hyp sometimes fails to connect ("SSL connection timeout"), which left a paid charge without an order.
-- The verify now retries for a few seconds, and a cron job re-verifies every held return that still has Hyp's signature.

alter table private.storefront_payments
  add column if not exists retries integer not null default 0;

do $patch$
declare
  src text;
  loop_head text := '      for try_index in 1..2 loop';
  loop_exit text := '        exit when clock_timestamp() - statement_timestamp() > interval ''1200 milliseconds'';';
begin
  src := pg_get_functiondef('public.complete_storefront_payment(text,text,text)'::regprocedure);
  src := replace(src, chr(13), '');
  if position('http.timeout_msec' in src) = 0 then
    if position(loop_head in src) = 0 or position(loop_exit in src) = 0 then
      raise exception 'complete_storefront_payment verify loop moved';
    end if;
    src := replace(src, loop_head, '      perform set_config(''http.timeout_msec'', ''4000'', true);' || chr(10) || '      for try_index in 1..3 loop');
    src := replace(src, loop_exit, '        exit when try_index = 3 or clock_timestamp() - statement_timestamp() > interval ''6 seconds'';' || chr(10) || '        perform pg_sleep(0.5);');
    execute src;
  end if;
end
$patch$;

create or replace function private.retry_held_payments()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  attempt record;
  store_key text;
  store_host text;
  result jsonb;
  settled integer := 0;
begin
  for attempt in
    select payment.id, payment.store_id, payment.return_query
    from private.storefront_payments as payment
    where payment.return_query ~ '(^|&)Sign='
      and payment.returned_at > now() - interval '24 hours'
      and payment.returned_at < now() - interval '1 minute'
      and private.held_payment_status(payment.status, payment.returned_at)
      and payment.retries < 30
    order by payment.returned_at
    limit 5
  loop
    update private.storefront_payments as payment
    set retries = payment.retries + 1
    where payment.id = attempt.id;

    store_key := null;
    store_host := null;
    select keys.tracking_key
    into store_key
    from private.store_tracking_keys as keys
    where keys.store_id = attempt.store_id
    limit 1;
    select domain.hostname
    into store_host
    from public.store_domains as domain
    where domain.store_id = attempt.store_id
      and domain.verified_at is not null
    order by domain.verified_at desc
    limit 1;
    continue when store_key is null or store_host is null;

    begin
      result := public.complete_storefront_payment(store_key, store_host, attempt.return_query);
      if coalesce(result->>'ok', 'false') = 'true' then
        perform private.record_held_purchase(attempt.id);
        settled := settled + 1;
      end if;
    exception
      when others then
        update private.storefront_payments as payment
        set problem = left('ניסיון חוזר נכשל: ' || sqlerrm, 500)
        where payment.id = attempt.id;
    end;
  end loop;
  return settled;
end;
$$;

revoke all on function private.retry_held_payments() from public, anon, authenticated;

select cron.schedule('retry-held-payments', '* * * * *', 'select private.retry_held_payments()');
