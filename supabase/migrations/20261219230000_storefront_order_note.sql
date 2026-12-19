-- Checkout notes from the storefront belong on the order, not inside the street line.

do $patch$
declare
  src text;
begin
  src := pg_get_functiondef('public.place_storefront_order(text,text,text,jsonb,text,text,text,text,text,text,text,text,text,text)'::regprocedure);
  src := replace(src, chr(13), '');
  if position('customer_note text' in src) > 0 then
    return;
  end if;
  if position('payment_status text DEFAULT ''paid''::text)' in src) = 0
     or position('  remaining numeric(12, 2);' || chr(10) || 'begin' in src) = 0
     or position('insert into public.orders (store_id, customer_id, financial_status, fulfillment_status, total, order_number, channel, discount_code, discount_amount, shipping_name, shipping_amount)' in src) = 0 then
    raise exception 'place_storefront_order note insert moved';
  end if;
  src := replace(
    src,
    'payment_status text DEFAULT ''paid''::text)',
    'payment_status text DEFAULT ''paid''::text, customer_note text DEFAULT ''''::text)'
  );
  src := replace(
    src,
    '  remaining numeric(12, 2);' || chr(10) || 'begin',
    '  remaining numeric(12, 2);' || chr(10) || '  note_text text;' || chr(10) || 'begin'
  );
  src := replace(
    src,
    'begin' || chr(10) || '  if clean_visitor',
    'begin' || chr(10) || '  note_text := left(btrim(coalesce(customer_note, '''')), 2000);' || chr(10) || '  if clean_visitor'
  );
  src := replace(
    src,
    'insert into public.orders (store_id, customer_id, financial_status, fulfillment_status, total, order_number, channel, discount_code, discount_amount, shipping_name, shipping_amount)' || chr(10)
      || '  values (found_store, customer_id, payment_status, ''unfulfilled'', (quote->>''total'')::numeric, next_number, ''חנות אונליין'', coalesce(quote->>''discountCode'', ''''), (quote->>''discount'')::numeric, coalesce(shipping_name, ''''), (quote->>''shipping'')::numeric)',
    'insert into public.orders (store_id, customer_id, financial_status, fulfillment_status, total, order_number, channel, note, discount_code, discount_amount, shipping_name, shipping_amount)' || chr(10)
      || '  values (found_store, customer_id, payment_status, ''unfulfilled'', (quote->>''total'')::numeric, next_number, ''חנות אונליין'', note_text, coalesce(quote->>''discountCode'', ''''), (quote->>''discount'')::numeric, coalesce(shipping_name, ''''), (quote->>''shipping'')::numeric)'
  );
  execute src;
end
$patch$;

do $patch$
declare
  src text;
begin
  src := pg_get_functiondef('public.begin_storefront_payment(text,text,text,jsonb,text,text,text,text,text,text,text,text,text,jsonb)'::regprocedure);
  src := replace(src, chr(13), '');
  if position('customer_note text' in src) > 0 then
    return;
  end if;
  if position('gift_purchases jsonb DEFAULT ''[]''::jsonb)' in src) = 0
     or position('''giftPurchases'', coalesce(gift_purchases, ''[]''::jsonb)' in src) = 0
     or position('customer_street, customer_city, customer_zip, shipping_name, code, gift_code, ''paid''' in src) = 0 then
    raise exception 'begin_storefront_payment note path moved';
  end if;
  src := replace(
    src,
    'gift_purchases jsonb DEFAULT ''[]''::jsonb)',
    'gift_purchases jsonb DEFAULT ''[]''::jsonb, customer_note text DEFAULT ''''::text)'
  );
  src := replace(
    src,
    '''giftPurchases'', coalesce(gift_purchases, ''[]''::jsonb)',
    '''giftPurchases'', coalesce(gift_purchases, ''[]''::jsonb),' || chr(10) || '    ''customerNote'', left(btrim(coalesce(customer_note, '''')), 2000)'
  );
  src := replace(
    src,
    'customer_street, customer_city, customer_zip, shipping_name, code, gift_code, ''paid''',
    'customer_street, customer_city, customer_zip, shipping_name, code, gift_code, ''paid'', customer_note'
  );
  execute src;
end
$patch$;

do $patch$
declare
  src text;
begin
  src := pg_get_functiondef('public.complete_storefront_payment(text,text,text)'::regprocedure);
  src := replace(src, chr(13), '');
  if position('attempt.payload->>''customerNote''' in src) > 0 then
    return;
  end if;
  if position('attempt.payload->>''giftCode'',' || chr(10) || '      ''paid''' in src) = 0 then
    raise exception 'complete_storefront_payment note path moved';
  end if;
  src := replace(
    src,
    'attempt.payload->>''giftCode'',' || chr(10) || '      ''paid''',
    'attempt.payload->>''giftCode'',' || chr(10) || '      ''paid'',' || chr(10) || '      coalesce(attempt.payload->>''customerNote'', '''')'
  );
  execute src;
end
$patch$;

drop function if exists public.place_storefront_order(text, text, text, jsonb, text, text, text, text, text, text, text, text, text, text);
drop function if exists public.begin_storefront_payment(text, text, text, jsonb, text, text, text, text, text, text, text, text, text, jsonb);

revoke all on function public.place_storefront_order(text, text, text, jsonb, text, text, text, text, text, text, text, text, text, text, text) from public;
grant execute on function public.place_storefront_order(text, text, text, jsonb, text, text, text, text, text, text, text, text, text, text, text) to anon, authenticated;

revoke all on function public.begin_storefront_payment(text, text, text, jsonb, text, text, text, text, text, text, text, text, text, jsonb, text) from public;
grant execute on function public.begin_storefront_payment(text, text, text, jsonb, text, text, text, text, text, text, text, text, text, jsonb, text) to anon, authenticated;

notify pgrst, 'reload schema';
