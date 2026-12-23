-- The dashboard counts purchase events that the storefront sends from its thank-you page.
-- An order the manager creates from a held payment never reaches that page, so it records the purchase itself.

create or replace function private.record_held_purchase(payment_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  attempt private.storefront_payments%rowtype;
  found_session public.storefront_sessions%rowtype;
  paid_at timestamptz;
begin
  select payment.*
  into attempt
  from private.storefront_payments as payment
  where payment.id = payment_id;
  if attempt.id is null then
    return;
  end if;
  paid_at := coalesce(attempt.returned_at, attempt.created_at);

  select session.*
  into found_session
  from public.storefront_sessions as session
  where session.store_id = attempt.store_id
    and session.visitor_key = attempt.visitor_key
  order by (session.started_at <= paid_at) desc, session.started_at desc
  limit 1;
  if found_session.id is null then
    return;
  end if;

  if exists (
    select 1
    from public.storefront_events as event
    where event.store_id = attempt.store_id
      and event.session_id = found_session.id
      and event.name = 'purchase'
      and event.occurred_at >= attempt.created_at
  ) then
    return;
  end if;

  insert into public.storefront_events (store_id, session_id, hostname, name, path, amount, occurred_at)
  values (attempt.store_id, found_session.id, found_session.hostname, 'purchase', '/checkout', attempt.amount, paid_at);

  update public.storefront_sessions as session
  set converted_at = coalesce(session.converted_at, paid_at)
  where session.id = found_session.id;
end;
$$;

revoke all on function private.record_held_purchase(uuid) from public, anon, authenticated;

create or replace function public.resolve_store_held_payment(target_store uuid, payment_id uuid, decision text)
returns jsonb
language plpgsql
security definer
set search_path = ''
set statement_timeout = '15s'
as $$
declare
  attempt private.storefront_payments%rowtype;
  store_key text;
  store_host text;
  result jsonb;
begin
  if not private.can_manage_store(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if decision not in ('order', 'dismiss') then
    return jsonb_build_object('ok', false, 'reason', 'הפעולה לא מוכרת');
  end if;

  select payment.*
  into attempt
  from private.storefront_payments as payment
  where payment.id = payment_id
    and payment.store_id = target_store
  for update;
  if attempt.id is null or not private.held_payment_status(attempt.status, attempt.returned_at) then
    return jsonb_build_object('ok', false, 'reason', 'התשלום הזה כבר טופל');
  end if;

  if decision = 'dismiss' then
    update private.storefront_payments as payment
    set status = 'failed',
        problem = 'סומן ידנית כטופל, בלי הזמנה'
    where payment.id = attempt.id;
    return jsonb_build_object('ok', true);
  end if;

  select keys.tracking_key
  into store_key
  from private.store_tracking_keys as keys
  where keys.store_id = target_store
  limit 1;
  select domain.hostname
  into store_host
  from public.store_domains as domain
  where domain.store_id = target_store
    and domain.verified_at is not null
  order by domain.verified_at desc
  limit 1;
  if store_key is null or store_host is null then
    return jsonb_build_object('ok', false, 'reason', 'לחנות אין דומיין מחובר');
  end if;

  update private.storefront_payments as payment
  set status = 'charged',
      hyp_id = coalesce(payment.hyp_id, nullif(private.form_value(coalesce(payment.return_query, ''), 'Id'), ''))
  where payment.id = attempt.id;

  result := private.settle_storefront_attempt(attempt.id, store_key, store_host);
  if coalesce(result->>'ok', 'false') = 'true' then
    perform private.record_held_purchase(attempt.id);
  end if;
  return result;
end;
$$;

revoke all on function public.resolve_store_held_payment(uuid, uuid, text) from public, anon;
grant execute on function public.resolve_store_held_payment(uuid, uuid, text) to authenticated;

notify pgrst, 'reload schema';
