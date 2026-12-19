-- Oli checkout can charge a gift-card purchase together with the product quote.
-- The gift amounts are checked here. The site does not choose the Hyp amount.

create or replace function private.storefront_gift_sale(purchases jsonb)
returns numeric
language plpgsql
immutable
set search_path = ''
as $$
declare
  item jsonb;
  amount numeric(12, 2);
  total numeric(12, 2) := 0;
begin
  if purchases is null or purchases = 'null'::jsonb or purchases = '[]'::jsonb then
    return 0;
  end if;
  if jsonb_typeof(purchases) <> 'array' or jsonb_array_length(purchases) > 30 then
    raise exception 'ההזמנה לא תקינה' using errcode = '22023';
  end if;
  for item in select value from jsonb_array_elements(purchases) as value
  loop
    begin
      amount := round((item #>> '{}')::numeric, 2);
    exception
      when others then
        raise exception 'סכום הכרטיס לא תקין' using errcode = '22023';
    end;
    if amount is null or amount < 1 or amount > 2500 then
      raise exception 'סכום הכרטיס לא תקין' using errcode = '22023';
    end if;
    total := total + amount;
  end loop;
  return round(total, 2);
end;
$$;

revoke all on function private.storefront_gift_sale(jsonb) from public, anon, authenticated;

create or replace function private.storefront_gift_balance(target_store uuid, raw_code text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  wanted text := lower(btrim(coalesce(raw_code, '')));
  cards jsonb;
  card jsonb;
  remaining numeric(12, 2);
begin
  if wanted = '' then
    return jsonb_build_object('ok', true, 'balance', 0);
  end if;
  select settings.gift_cards
  into cards
  from public.store_settings as settings
  where settings.store_id = target_store;
  if cards is null or jsonb_typeof(cards) <> 'array' then
    return jsonb_build_object('ok', false, 'reason', 'קוד הכרטיס לא נמצא');
  end if;
  for card in select value from jsonb_array_elements(cards) as value
  loop
    if lower(coalesce(card->>'code', '')) = wanted then
      if coalesce(card->>'expires', '') ~ '^\d{4}-\d{2}-\d{2}$' and (card->>'expires')::date < current_date then
        return jsonb_build_object('ok', false, 'reason', 'תוקף הכרטיס פג');
      end if;
      remaining := greatest(coalesce(nullif(card->>'balance', ''), card->>'value', '0')::numeric, 0);
      if remaining <= 0 then
        return jsonb_build_object('ok', false, 'reason', 'היתרה בכרטיס נוצלה');
      end if;
      return jsonb_build_object('ok', true, 'balance', round(remaining, 2));
    end if;
  end loop;
  return jsonb_build_object('ok', false, 'reason', 'קוד הכרטיס לא נמצא');
end;
$$;

revoke all on function private.storefront_gift_balance(uuid, text) from public, anon, authenticated;

do $patch$
declare
  src text;
  old_sig text := 'gift_code text DEFAULT ''''::text)';
  new_sig text := 'gift_code text DEFAULT ''''::text, gift_purchases jsonb DEFAULT ''[]''::jsonb)';
  old_decl text := '  mail_items text;' || chr(10) || 'begin';
  new_decl text := '  mail_items text;' || chr(10) || '  gift_sale numeric(12, 2);' || chr(10) || '  gift_balance jsonb;' || chr(10) || '  line_count integer;' || chr(10) || '  settled jsonb;' || chr(10) || 'begin';
  old_quote text := '  quote := public.quote_storefront(tracking_key, hostname, code, lines, shipping_name, customer_email, gift_code);' || chr(10)
    || '  if coalesce(quote->>''ok'', ''false'') <> ''true'' then' || chr(10)
    || '    return quote;' || chr(10)
    || '  end if;' || chr(10)
    || '  due := round(coalesce((quote->>''total'')::numeric, 0), 2);' || chr(10)
    || '  if due < 0 then' || chr(10)
    || '    return jsonb_build_object(''ok'', false, ''reason'', ''הסכום לתשלום לא תקין'');' || chr(10)
    || '  end if;';
  new_quote text := $sql$
  begin
    gift_sale := private.storefront_gift_sale(gift_purchases);
  exception
    when others then
      return jsonb_build_object('ok', false, 'reason', sqlerrm);
  end;
  line_count := case
    when jsonb_typeof(coalesce(lines, '[]'::jsonb)) = 'array' then jsonb_array_length(coalesce(lines, '[]'::jsonb))
    else -1
  end;
  if line_count < 0 or (line_count = 0 and gift_sale = 0) then
    return jsonb_build_object('ok', false, 'reason', 'העגלה לא תקינה');
  end if;
  if line_count > 0 then
    quote := public.quote_storefront(tracking_key, hostname, code, lines, shipping_name, customer_email, gift_code);
    if coalesce(quote->>'ok', 'false') <> 'true' then
      return quote;
    end if;
    due := round(coalesce((quote->>'total')::numeric, 0), 2) + gift_sale;
  else
    quote := jsonb_build_object('ok', true, 'currency', 'ILS', 'subtotal', 0, 'shipping', 0, 'lines', '[]'::jsonb);
    due := gift_sale;
    if btrim(coalesce(gift_code, '')) <> '' then
      gift_balance := private.storefront_gift_balance(found_store, gift_code);
      if coalesce(gift_balance->>'ok', 'false') <> 'true' then
        return gift_balance;
      end if;
      due := round(greatest(gift_sale - least(coalesce((gift_balance->>'balance')::numeric, 0), gift_sale), 0), 2);
    end if;
  end if;
  if due < 0 then
    return jsonb_build_object('ok', false, 'reason', 'הסכום לתשלום לא תקין');
  end if;
$sql$;
  old_payload text := '    ''giftCode'', coalesce(gift_code, '''')' || chr(10) || '  );';
  new_payload text := '    ''giftCode'', coalesce(gift_code, ''''),' || chr(10) || '    ''giftPurchases'', coalesce(gift_purchases, ''[]''::jsonb)' || chr(10) || '  );';
  old_free text := '    perform set_config(''storely.payment_verified'', ''1'', true);' || chr(10)
    || '    placed := public.place_storefront_order(' || chr(10)
    || '      tracking_key, hostname, clean_visitor, lines, customer_name, customer_email, customer_phone,' || chr(10)
    || '      customer_street, customer_city, customer_zip, shipping_name, code, gift_code, ''paid''' || chr(10)
    || '    );' || chr(10)
    || '    return placed || jsonb_build_object(''currency'', coalesce(quote->>''currency'', ''ILS''));';
  new_free text := $sql$
    if line_count > 0 then
      perform set_config('storely.payment_verified', '1', true);
      placed := public.place_storefront_order(
        tracking_key, hostname, clean_visitor, lines, customer_name, customer_email, customer_phone,
        customer_street, customer_city, customer_zip, shipping_name, code, gift_code, 'paid'
      );
      if coalesce(placed->>'ok', 'false') <> 'true' then
        return placed;
      end if;
    else
      placed := jsonb_build_object('ok', true);
    end if;
    if gift_sale > 0 then
      settled := public.settle_store_gifts(
        found_store,
        btrim(customer_name),
        btrim(customer_email),
        case when line_count = 0 then coalesce(gift_code, '') else '' end,
        case when line_count = 0 then gift_sale else 0 end,
        coalesce(gift_purchases, '[]'::jsonb),
        coalesce(customer_phone, ''),
        coalesce(customer_street, ''),
        coalesce(customer_city, ''),
        coalesce(customer_zip, ''),
        coalesce(shipping_name, '')
      );
      if coalesce(settled->>'ok', 'false') <> 'true' then
        return settled;
      end if;
    end if;
    return coalesce(placed, '{}'::jsonb) || jsonb_build_object(
      'ok', true,
      'orderNumber', coalesce(nullif(placed->>'orderNumber', ''), nullif(settled->>'orderNumber', '')),
      'currency', coalesce(quote->>'currency', 'ILS'),
      'issued', coalesce(settled->'issued', '[]'::jsonb)
    );
$sql$;
  old_cart text := '  cart_text := private.hyp_cart_text(quote, shipping_name);';
  new_cart text := '  cart_text := private.hyp_cart_text(quote, shipping_name);' || chr(10)
    || '  if gift_sale > 0 then' || chr(10)
    || '    cart_text := cart_text || ''[0~כרטיס מתנה~1~'' || private.hyp_money(gift_sale) || '']'';' || chr(10)
    || '  end if;';
begin
  src := pg_get_functiondef('public.begin_storefront_payment(text,text,text,jsonb,text,text,text,text,text,text,text,text,text)'::regprocedure);
  src := replace(src, chr(13), '');
  if position('gift_purchases jsonb' in src) > 0 then
    return;
  end if;
  if position(old_sig in src) = 0 or position(old_decl in src) = 0 or position(old_quote in src) = 0
     or position(old_payload in src) = 0 or position(old_free in src) = 0 or position(old_cart in src) = 0 then
    raise exception 'begin_storefront_payment moved';
  end if;
  src := replace(src, old_sig, new_sig);
  src := replace(src, old_decl, new_decl);
  src := replace(src, old_quote, new_quote);
  src := replace(src, old_payload, new_payload);
  src := replace(src, old_free, new_free);
  src := replace(src, old_cart, new_cart);
  execute src;
end;
$patch$;

drop function if exists public.begin_storefront_payment(text, text, text, jsonb, text, text, text, text, text, text, text, text, text);

revoke all on function public.begin_storefront_payment(text, text, text, jsonb, text, text, text, text, text, text, text, text, text, jsonb) from public;
grant execute on function public.begin_storefront_payment(text, text, text, jsonb, text, text, text, text, text, text, text, text, text, jsonb) to anon, authenticated;

do $patch$
declare
  src text;
  old_place text := '  perform set_config(''storely.payment_verified'', ''1'', true);' || chr(10)
    || '  begin' || chr(10)
    || '    placed := public.place_storefront_order(';
  new_place text := '  perform set_config(''storely.payment_verified'', ''1'', true);' || chr(10)
    || '  begin' || chr(10)
    || '    if jsonb_typeof(coalesce(attempt.payload->''lines'', ''[]''::jsonb)) = ''array''' || chr(10)
    || '       and jsonb_array_length(coalesce(attempt.payload->''lines'', ''[]''::jsonb)) > 0 then' || chr(10)
    || '    placed := public.place_storefront_order(';
  old_place_end text := '      ''paid''' || chr(10)
    || '    );' || chr(10)
    || '  exception';
  new_place_end text := '      ''paid''' || chr(10)
    || '    );' || chr(10)
    || '    else' || chr(10)
    || '      placed := jsonb_build_object(''ok'', true);' || chr(10)
    || '    end if;' || chr(10)
    || '  exception';
  old_paid text := '  if coalesce(placed->>''ok'', ''false'') <> ''true'' then' || chr(10)
    || '    return placed;' || chr(10)
    || '  end if;' || chr(10)
    || chr(10)
    || '  update private.storefront_payments' || chr(10)
    || '  set status = ''paid'',' || chr(10)
    || '      order_number = placed->>''orderNumber''';
  new_paid text := $sql$
  if coalesce(placed->>'ok', 'false') <> 'true' then
    return placed;
  end if;

  if jsonb_typeof(coalesce(attempt.payload->'giftPurchases', '[]'::jsonb)) = 'array'
     and jsonb_array_length(coalesce(attempt.payload->'giftPurchases', '[]'::jsonb)) > 0
     and coalesce(attempt.payload->>'giftsSettled', '') <> 'true' then
    settled := public.settle_store_gifts(
      found_store,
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
      return settled;
    end if;
    attempt.payload := attempt.payload || jsonb_build_object('giftsSettled', true, 'issued', coalesce(settled->'issued', '[]'::jsonb));
  end if;

  update private.storefront_payments
  set status = 'paid',
      order_number = coalesce(nullif(placed->>'orderNumber', ''), nullif(settled->>'orderNumber', '')),
      payload = attempt.payload
$sql$;
begin
  src := pg_get_functiondef('public.complete_storefront_payment(text,text,text)'::regprocedure);
  src := replace(src, chr(13), '');
  if position('giftsSettled' in src) > 0 then
    return;
  end if;
  if position('settled jsonb;' in src) = 0 then
    if position('  receipt jsonb;' || chr(10) || 'begin' in src) = 0 then
      raise exception 'complete declare moved';
    end if;
    src := replace(src, '  receipt jsonb;' || chr(10) || 'begin', '  receipt jsonb;' || chr(10) || '  settled jsonb;' || chr(10) || 'begin');
  end if;
  if position(old_place in src) = 0 or position(old_place_end in src) = 0 or position(old_paid in src) = 0 then
    raise exception 'complete_storefront_payment moved';
  end if;
  src := replace(src, old_place, new_place);
  src := replace(src, old_place_end, new_place_end);
  src := replace(src, old_paid, new_paid);
  if position('''issued'', coalesce(attempt.payload->''issued''' in src) = 0 then
    src := replace(
      src,
      '''receipt'', receipt' || chr(10) || '    );',
      '''receipt'', receipt,' || chr(10) || '      ''issued'', coalesce(attempt.payload->''issued'', ''[]''::jsonb)' || chr(10) || '    );'
    );
  end if;
  src := replace(
    src,
    'return placed || jsonb_build_object(''currency'', attempt.currency, ''visitorKey'', attempt.visitor_key, ''receipt'', receipt);',
    'return placed || jsonb_build_object(''currency'', attempt.currency, ''visitorKey'', attempt.visitor_key, ''receipt'', receipt, ''issued'', coalesce(attempt.payload->''issued'', ''[]''::jsonb), ''orderNumber'', coalesce(nullif(placed->>''orderNumber'', ''''), nullif(settled->>''orderNumber'', '''')));'
  );
  execute src;
end;
$patch$;

insert into public.store_domains (store_id, hostname, environment, verified_at, kind)
select store.id, 'www.olisafecare.com', store.environment, now(), 'primary'
from public.stores as store
where store.name = 'oli safe care'
  and not exists (
    select 1 from public.store_domains as domain where domain.hostname = 'www.olisafecare.com'
  );

notify pgrst, 'reload schema';
