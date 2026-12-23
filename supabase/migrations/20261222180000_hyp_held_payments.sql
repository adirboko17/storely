-- A charge that Hyp approved but Storely could not verify used to stay "pending" with no order,
-- and the shopper was sent back to pay again. Now the return is saved first, the verify is retried,
-- the attempt is held for the manager, and the same shopper cannot open a second payment while it is held.

alter table private.storefront_payments
  add column if not exists returned_at timestamptz,
  add column if not exists return_query text,
  add column if not exists verify_response text,
  add column if not exists problem text;

alter table private.storefront_payments drop constraint if exists storefront_payments_status_check;
alter table private.storefront_payments
  add constraint storefront_payments_status_check
  check (status in ('pending', 'charged', 'paid', 'failed', 'unverified'));

create index if not exists storefront_payments_visitor_idx
  on private.storefront_payments (store_id, visitor_key);

create or replace function private.held_payment_status(status text, returned_at timestamptz)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select status in ('unverified', 'charged') or (status = 'pending' and returned_at is not null);
$$;

revoke all on function private.held_payment_status(text, timestamptz) from public, anon, authenticated;

create or replace function public.note_storefront_payment_return(tracking_key text, hostname text, query text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  found_store uuid;
  clean_query text := btrim(coalesce(query, ''));
  order_ref text;
  paid_text text;
begin
  if left(clean_query, 1) = '?' then
    clean_query := substr(clean_query, 2);
  end if;
  if clean_query = '' or char_length(clean_query) > 8000 or clean_query ~* '(^|&)(key|passp)=' then
    return jsonb_build_object('ok', false);
  end if;
  if private.form_value(clean_query, 'CCode') <> '0' then
    return jsonb_build_object('ok', false);
  end if;
  found_store := private.resolve_storefront(tracking_key, hostname);
  if found_store is null then
    return jsonb_build_object('ok', false);
  end if;
  order_ref := private.form_value(clean_query, 'Order');
  paid_text := private.form_value(clean_query, 'Amount');
  if order_ref !~ '^[0-9]{1,12}$' or paid_text !~ '^[0-9]+(\.[0-9]+)?$' then
    return jsonb_build_object('ok', false);
  end if;

  update private.storefront_payments as payment
  set returned_at = coalesce(payment.returned_at, now()),
      return_query = coalesce(payment.return_query, left(clean_query, 4000))
  where payment.store_id = found_store
    and payment.hyp_order = lpad(order_ref, 10, '0')
    and payment.status in ('pending', 'unverified')
    and abs(payment.amount - paid_text::numeric) <= 0.009;

  return jsonb_build_object('ok', true);
end;
$$;

revoke all on function public.note_storefront_payment_return(text, text, text) from public;
grant execute on function public.note_storefront_payment_return(text, text, text) to anon, authenticated;

create or replace function private.settle_storefront_attempt(payment_id uuid, store_key text, store_host text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  attempt private.storefront_payments%rowtype;
  placed jsonb;
  settled jsonb;
  receipt jsonb;
  final_number text;
  held_reason text := 'התשלום התקבל, אבל שמירת ההזמנה נכשלה. אין צורך לשלם שוב, ניצור איתך קשר בהקדם.';
begin
  select payment.*
  into attempt
  from private.storefront_payments as payment
  where payment.id = payment_id
  for update;
  if attempt.id is null then
    return jsonb_build_object('ok', false, 'reason', 'התשלום לא נמצא');
  end if;

  perform set_config('storely.payment_verified', '1', true);
  if coalesce(attempt.order_number, '') <> '' then
    placed := jsonb_build_object('ok', true, 'orderNumber', attempt.order_number);
  else
    begin
      if jsonb_typeof(coalesce(attempt.payload->'lines', '[]'::jsonb)) = 'array'
         and jsonb_array_length(coalesce(attempt.payload->'lines', '[]'::jsonb)) > 0 then
        placed := public.place_storefront_order(
          store_key,
          store_host,
          attempt.visitor_key,
          attempt.payload->'lines',
          attempt.payload->>'customerName',
          attempt.payload->>'customerEmail',
          attempt.payload->>'customerPhone',
          attempt.payload->>'customerStreet',
          attempt.payload->>'customerCity',
          attempt.payload->>'customerZip',
          attempt.payload->>'shippingName',
          attempt.payload->>'code',
          attempt.payload->>'giftCode',
          'paid',
          coalesce(attempt.payload->>'customerNote', ''),
          case when coalesce(attempt.payload->>'pregnancyWeek', '') ~ '^[0-9]+$' then (attempt.payload->>'pregnancyWeek')::integer else null end,
          case when coalesce(attempt.payload->>'babyBirth', '') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then (attempt.payload->>'babyBirth')::date else null end,
          coalesce(attempt.payload->>'heard', ''),
          coalesce(attempt.payload->>'heardDetail', ''),
          coalesce((attempt.payload->>'marketingConsent')::boolean, false)
        );
      else
        placed := jsonb_build_object('ok', true);
      end if;
    exception
      when others then
        update private.storefront_payments as payment
        set problem = left('שמירת ההזמנה נכשלה: ' || sqlerrm, 500)
        where payment.id = attempt.id;
        return jsonb_build_object('ok', false, 'received', true, 'reason', held_reason);
    end;
    if coalesce(placed->>'ok', 'false') <> 'true' then
      update private.storefront_payments as payment
      set problem = left('שמירת ההזמנה נכשלה: ' || coalesce(placed->>'reason', ''), 500)
      where payment.id = attempt.id;
      return jsonb_build_object('ok', false, 'received', true, 'reason', held_reason, 'detail', coalesce(placed->>'reason', ''));
    end if;
    if coalesce(placed->>'orderNumber', '') <> '' then
      update private.storefront_payments as payment
      set order_number = placed->>'orderNumber'
      where payment.id = attempt.id;
    end if;
  end if;

  if jsonb_typeof(coalesce(attempt.payload->'giftPurchases', '[]'::jsonb)) = 'array'
     and jsonb_array_length(coalesce(attempt.payload->'giftPurchases', '[]'::jsonb)) > 0
     and coalesce(attempt.payload->>'giftsSettled', '') <> 'true' then
    settled := public.settle_store_gifts(
      attempt.store_id,
      attempt.payload->>'customerName',
      attempt.payload->>'customerEmail',
      case
        when jsonb_typeof(coalesce(attempt.payload->'lines', '[]'::jsonb)) = 'array'
         and jsonb_array_length(coalesce(attempt.payload->'lines', '[]'::jsonb)) > 0 then ''
        else coalesce(attempt.payload->>'giftCode', '')
      end,
      case
        when jsonb_typeof(coalesce(attempt.payload->'lines', '[]'::jsonb)) = 'array'
         and jsonb_array_length(coalesce(attempt.payload->'lines', '[]'::jsonb)) > 0 then 0
        else private.storefront_gift_sale(attempt.payload->'giftPurchases')
      end,
      attempt.payload->'giftPurchases',
      coalesce(attempt.payload->>'customerPhone', ''),
      coalesce(attempt.payload->>'customerStreet', ''),
      coalesce(attempt.payload->>'customerCity', ''),
      coalesce(attempt.payload->>'customerZip', ''),
      coalesce(attempt.payload->>'shippingName', '')
    );
    if coalesce(settled->>'ok', 'false') <> 'true' then
      update private.storefront_payments as payment
      set problem = left('הנפקת כרטיס המתנה נכשלה: ' || coalesce(settled->>'reason', ''), 500)
      where payment.id = attempt.id;
      return jsonb_build_object('ok', false, 'received', true, 'reason', held_reason, 'detail', coalesce(settled->>'reason', ''));
    end if;
    attempt.payload := attempt.payload || jsonb_build_object('giftsSettled', true, 'issued', coalesce(settled->'issued', '[]'::jsonb));
  end if;

  final_number := coalesce(nullif(placed->>'orderNumber', ''), nullif(settled->>'orderNumber', ''));
  update private.storefront_payments as payment
  set status = 'paid',
      order_number = final_number,
      payload = attempt.payload,
      problem = null
  where payment.id = attempt.id;

  receipt := private.storefront_order_summary(attempt.store_id, final_number::integer);
  return placed || jsonb_build_object(
    'currency', attempt.currency,
    'visitorKey', attempt.visitor_key,
    'receipt', receipt,
    'issued', coalesce(attempt.payload->'issued', '[]'::jsonb),
    'orderNumber', final_number
  );
end;
$$;

revoke all on function private.settle_storefront_attempt(uuid, text, text) from public, anon, authenticated;

create or replace function public.complete_storefront_payment(tracking_key text, hostname text, query text)
returns jsonb
language plpgsql
security definer
set search_path = ''
set statement_timeout = '15s'
as $$
declare
  found_store uuid;
  clean_query text := btrim(coalesce(query, ''));
  order_ref text;
  attempt private.storefront_payments%rowtype;
  terminal text;
  api_key text;
  api_password text;
  verify_url text;
  response extensions.http_response;
  verified text;
  verify_note text := '';
  try_index integer;
  paid_amount numeric(12, 2);
  receipt jsonb;
  held_reason text := 'התשלום התקבל אבל עדיין לא אושר אצלנו. אין צורך לשלם שוב, ניצור איתך קשר בהקדם.';
begin
  if left(clean_query, 1) = '?' then
    clean_query := substr(clean_query, 2);
  end if;
  if clean_query = '' or char_length(clean_query) > 8000 or clean_query ~* '(^|&)(key|passp)=' then
    return jsonb_build_object('ok', false, 'reason', 'אישור התשלום לא תקין');
  end if;
  if private.form_value(clean_query, 'CCode') <> '0' then
    return jsonb_build_object('ok', false, 'reason', 'התשלום לא אושר');
  end if;
  found_store := private.resolve_storefront(tracking_key, hostname);
  if found_store is null then
    return jsonb_build_object('ok', false, 'reason', 'החנות לא נמצאה');
  end if;
  order_ref := private.form_value(clean_query, 'Order');
  if order_ref !~ '^[0-9]{1,12}$' then
    return jsonb_build_object('ok', false, 'reason', 'אישור התשלום לא תקין');
  end if;
  order_ref := lpad(order_ref, 10, '0');

  select payment.*
  into attempt
  from private.storefront_payments as payment
  where payment.store_id = found_store
    and payment.hyp_order = order_ref
  for update;
  if attempt.id is null then
    return jsonb_build_object('ok', false, 'reason', 'התשלום לא נמצא');
  end if;
  if attempt.status = 'paid' and coalesce(attempt.order_number, '') <> '' then
    receipt := private.storefront_order_summary(found_store, attempt.order_number::integer);
    return jsonb_build_object(
      'ok', true,
      'orderNumber', attempt.order_number,
      'total', coalesce((receipt->>'total')::numeric, attempt.amount),
      'currency', attempt.currency,
      'visitorKey', attempt.visitor_key,
      'receipt', receipt,
      'issued', coalesce(attempt.payload->'issued', '[]'::jsonb)
    );
  end if;
  if attempt.status = 'failed' then
    return jsonb_build_object('ok', false, 'received', true, 'reason', 'התשלום הזה כבר טופל על ידי החנות. לשאלות אפשר לפנות לחנות.');
  end if;
  if private.form_value(clean_query, 'Amount') !~ '^[0-9]+(\.[0-9]+)?$' then
    return jsonb_build_object('ok', false, 'reason', 'אישור התשלום לא תקין');
  end if;
  paid_amount := private.form_value(clean_query, 'Amount')::numeric;
  if abs(paid_amount - attempt.amount) > 0.009 then
    return jsonb_build_object('ok', false, 'reason', 'הסכום ששולם לא תואם את ההזמנה');
  end if;

  update private.storefront_payments as payment
  set returned_at = coalesce(payment.returned_at, now()),
      return_query = left(clean_query, 4000)
  where payment.id = attempt.id;

  if attempt.status <> 'charged' then
    select credentials.terminal, credentials.api_key, credentials.api_password
    into terminal, api_key, api_password
    from private.hyp_credentials(found_store) as credentials;

    if coalesce(terminal, '') = '' or coalesce(api_key, '') = '' or coalesce(api_password, '') = '' then
      verify_note := 'הסליקה של החנות לא מחוברת';
    else
      verify_url := 'https://pay.hyp.co.il/p/?action=APISign&What=VERIFY&Masof=' || private.percent_encode(terminal)
        || '&KEY=' || private.percent_encode(api_key)
        || '&PassP=' || private.percent_encode(api_password)
        || '&' || clean_query;
      for try_index in 1..2 loop
        begin
          response := extensions.http_get(verify_url);
          verify_note := 'HTTP ' || response.status::text || ' ' || left(coalesce(response.content, ''), 500);
          if response.status = 200 and response.content is not null and position('<html' in lower(response.content)) = 0 then
            verified := left(response.content, 8000);
          else
            verified := null;
          end if;
        exception
          when others then
            verified := null;
            verify_note := 'error ' || left(sqlerrm, 300);
        end;
        exit when private.form_value(coalesce(verified, ''), 'CCode') = '0';
        exit when clock_timestamp() - statement_timestamp() > interval '1200 milliseconds';
      end loop;
    end if;

    update private.storefront_payments as payment
    set verify_response = regexp_replace(verify_note, '(KEY|PassP)=[^&[:space:]]*', '\1=***', 'gi')
    where payment.id = attempt.id;

    if private.form_value(coalesce(verified, ''), 'CCode') <> '0' then
      update private.storefront_payments as payment
      set status = 'unverified',
          problem = 'Hyp אישר את החיוב, אבל האימות מול Hyp נכשל'
      where payment.id = attempt.id;
      return jsonb_build_object('ok', false, 'received', true, 'reason', held_reason);
    end if;

    update private.storefront_payments as payment
    set status = 'charged',
        hyp_id = nullif(private.form_value(clean_query, 'Id'), ''),
        problem = null
    where payment.id = attempt.id;
  end if;

  return private.settle_storefront_attempt(attempt.id, tracking_key, hostname);
end;
$$;

revoke all on function public.complete_storefront_payment(text, text, text) from public;
grant execute on function public.complete_storefront_payment(text, text, text) to anon, authenticated;

create or replace function public.resolve_store_held_payment(target_store uuid, payment_id uuid, decision text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  attempt private.storefront_payments%rowtype;
  store_key text;
  store_host text;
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

  return private.settle_storefront_attempt(attempt.id, store_key, store_host);
end;
$$;

revoke all on function public.resolve_store_held_payment(uuid, uuid, text) from public, anon;
grant execute on function public.resolve_store_held_payment(uuid, uuid, text) to authenticated;

do $patch$
declare
  src text;
  marker text := '  begin' || chr(10) || '    gift_sale := private.storefront_gift_sale(gift_purchases);';
  gate text := '  if exists (
    select 1
    from private.storefront_payments as held
    where held.store_id = found_store
      and held.created_at > now() - interval ''24 hours''
      and private.held_payment_status(held.status, held.returned_at)
      and (held.visitor_key = clean_visitor or lower(held.payload->>''customerEmail'') = lower(btrim(customer_email)))
  ) then
    return jsonb_build_object(''ok'', false, ''received'', true, ''reason'', ''כבר קיבלנו ממך תשלום שעדיין בבדיקה אצלנו, ולכן לא פתחנו תשלום נוסף. אין צורך לשלם שוב, ניצור איתך קשר בהקדם.'');
  end if;
';
begin
  src := pg_get_functiondef('public.begin_storefront_payment(text,text,text,jsonb,text,text,text,text,text,text,text,text,text,jsonb,text,integer,date,text,text,boolean)'::regprocedure);
  src := replace(src, chr(13), '');
  if position('held_payment_status' in src) = 0 then
    if position(marker in src) = 0 or position(marker in substr(src, position(marker in src) + 1)) > 0 then
      raise exception 'begin_storefront_payment gift_sale block moved';
    end if;
    src := replace(src, marker, gate || marker);
    execute src;
  end if;
end
$patch$;

do $patch$
declare
  src text;
  marker text := '''recovered'', draft.recovered' || chr(10) || '    ) order by draft.updated_at desc)';
  held text := '''recovered'', draft.recovered,
      ''heldPayments'', coalesce((
        select jsonb_agg(jsonb_build_object(
          ''id'', held.id,
          ''amount'', held.amount,
          ''at'', coalesce(held.returned_at, held.created_at),
          ''status'', held.status,
          ''problem'', coalesce(held.problem, '''')
        ) order by held.created_at)
        from private.storefront_payments as held
        where held.store_id = draft.store_id
          and held.visitor_key = draft.visitor_key
          and private.held_payment_status(held.status, held.returned_at)
      ), ''[]''::jsonb)
    ) order by draft.updated_at desc)';
begin
  src := pg_get_functiondef('public.store_admin_slice(uuid,text)'::regprocedure);
  src := replace(src, chr(13), '');
  if position('heldPayments' in src) = 0 then
    if position(marker in src) = 0 then
      raise exception 'store_admin_slice checkouts block moved';
    end if;
    src := replace(src, marker, held);
    execute src;
  end if;
end
$patch$;

notify pgrst, 'reload schema';
