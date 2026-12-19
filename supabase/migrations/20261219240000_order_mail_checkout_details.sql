-- Confirmation and owner emails include the shipping note and the checkout answers.
-- Those answers are saved on the order before the payment row sends the mail.

do $patch$
declare
  src text;
begin
  src := pg_get_functiondef('public.place_storefront_order(text,text,text,jsonb,text,text,text,text,text,text,text,text,text,text,text)'::regprocedure);
  src := replace(src, chr(13), '');
  if position('pregnancy_week integer' in src) > 0 then
    return;
  end if;
  if position('customer_note text DEFAULT ''''::text)' in src) = 0
     or position('  note_text text;' || chr(10) || 'begin' in src) = 0
     or position('note_text := left(btrim(coalesce(customer_note, '''')), 2000);' in src) = 0
     or position('insert into public.orders (store_id, customer_id, financial_status, fulfillment_status, total, order_number, channel, note, discount_code, discount_amount, shipping_name, shipping_amount)' in src) = 0 then
    raise exception 'place_storefront_order checkout fields moved';
  end if;
  src := replace(
    src,
    'customer_note text DEFAULT ''''::text)',
    'customer_note text DEFAULT ''''::text, pregnancy_week integer DEFAULT NULL::integer, baby_birth date DEFAULT NULL::date, heard text DEFAULT ''''::text, heard_detail text DEFAULT ''''::text, marketing_consent boolean DEFAULT false)'
  );
  src := replace(
    src,
    '  note_text text;' || chr(10) || 'begin',
    '  note_text text;' || chr(10) || '  week_value integer;' || chr(10) || '  birth_value date;' || chr(10) || '  heard_value text;' || chr(10) || '  detail_value text;' || chr(10) || 'begin'
  );
  src := replace(
    src,
    'note_text := left(btrim(coalesce(customer_note, '''')), 2000);',
    'note_text := left(btrim(coalesce(customer_note, '''')), 2000);' || chr(10)
      || '  week_value := case when pregnancy_week between 1 and 42 then pregnancy_week else null end;' || chr(10)
      || '  birth_value := case when baby_birth is not null and baby_birth <= current_date then baby_birth else null end;' || chr(10)
      || '  heard_value := case when btrim(coalesce(heard, '''')) in (''שמעתי מחברה'', ''רשתות חברתיות'', ''גוגל'', ''דרך הפודקאסט'', ''דולה/אשת מקצוע'', ''אחר'') then btrim(heard) else '''' end;' || chr(10)
      || '  detail_value := case when heard_value = ''אחר'' then left(btrim(coalesce(heard_detail, '''')), 200) else '''' end;'
  );
  src := replace(
    src,
    'insert into public.orders (store_id, customer_id, financial_status, fulfillment_status, total, order_number, channel, note, discount_code, discount_amount, shipping_name, shipping_amount)' || chr(10)
      || '  values (found_store, customer_id, payment_status, ''unfulfilled'', (quote->>''total'')::numeric, next_number, ''חנות אונליין'', note_text, coalesce(quote->>''discountCode'', ''''), (quote->>''discount'')::numeric, coalesce(shipping_name, ''''), (quote->>''shipping'')::numeric)',
    'insert into public.orders (store_id, customer_id, financial_status, fulfillment_status, total, order_number, channel, note, discount_code, discount_amount, shipping_name, shipping_amount, pregnancy_week, baby_birth_date, heard_about, heard_detail, marketing_consent)' || chr(10)
      || '  values (found_store, customer_id, payment_status, ''unfulfilled'', (quote->>''total'')::numeric, next_number, ''חנות אונליין'', note_text, coalesce(quote->>''discountCode'', ''''), (quote->>''discount'')::numeric, coalesce(shipping_name, ''''), (quote->>''shipping'')::numeric, week_value, birth_value, heard_value, detail_value, coalesce(marketing_consent, false))'
  );
  execute src;
end
$patch$;

do $patch$
declare
  src text;
begin
  src := pg_get_functiondef('public.begin_storefront_payment(text,text,text,jsonb,text,text,text,text,text,text,text,text,text,jsonb,text)'::regprocedure);
  src := replace(src, chr(13), '');
  if position('pregnancy_week integer' in src) > 0 then
    return;
  end if;
  if position('customer_note text DEFAULT ''''::text)' in src) = 0
     or position('''customerNote'', left(btrim(coalesce(customer_note, '''')), 2000)' in src) = 0
     or position('gift_code, ''paid'', customer_note' in src) = 0 then
    raise exception 'begin_storefront_payment checkout fields moved';
  end if;
  src := replace(
    src,
    'customer_note text DEFAULT ''''::text)',
    'customer_note text DEFAULT ''''::text, pregnancy_week integer DEFAULT NULL::integer, baby_birth date DEFAULT NULL::date, heard text DEFAULT ''''::text, heard_detail text DEFAULT ''''::text, marketing_consent boolean DEFAULT false)'
  );
  src := replace(
    src,
    '''customerNote'', left(btrim(coalesce(customer_note, '''')), 2000)',
    '''customerNote'', left(btrim(coalesce(customer_note, '''')), 2000),' || chr(10)
      || '    ''pregnancyWeek'', pregnancy_week,' || chr(10)
      || '    ''babyBirth'', baby_birth,' || chr(10)
      || '    ''heard'', btrim(coalesce(heard, '''')),' || chr(10)
      || '    ''heardDetail'', left(btrim(coalesce(heard_detail, '''')), 200),' || chr(10)
      || '    ''marketingConsent'', coalesce(marketing_consent, false)'
  );
  src := replace(
    src,
    'gift_code, ''paid'', customer_note',
    'gift_code, ''paid'', customer_note, pregnancy_week, baby_birth, heard, heard_detail, marketing_consent'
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
  if position('attempt.payload->>''pregnancyWeek''' in src) > 0 then
    return;
  end if;
  if position('coalesce(attempt.payload->>''customerNote'', '''')' in src) = 0 then
    raise exception 'complete_storefront_payment checkout fields moved';
  end if;
  src := replace(
    src,
    'coalesce(attempt.payload->>''customerNote'', '''')',
    'coalesce(attempt.payload->>''customerNote'', ''''),' || chr(10)
      || '      case when coalesce(attempt.payload->>''pregnancyWeek'', '''') ~ ''^[0-9]+$'' then (attempt.payload->>''pregnancyWeek'')::integer else null end,' || chr(10)
      || '      case when coalesce(attempt.payload->>''babyBirth'', '''') ~ ''^[0-9]{4}-[0-9]{2}-[0-9]{2}$'' then (attempt.payload->>''babyBirth'')::date else null end,' || chr(10)
      || '      coalesce(attempt.payload->>''heard'', ''''),' || chr(10)
      || '      coalesce(attempt.payload->>''heardDetail'', ''''),' || chr(10)
      || '      coalesce((attempt.payload->>''marketingConsent'')::boolean, false)'
  );
  execute src;
end
$patch$;

drop function if exists public.place_storefront_order(text, text, text, jsonb, text, text, text, text, text, text, text, text, text, text, text);
drop function if exists public.begin_storefront_payment(text, text, text, jsonb, text, text, text, text, text, text, text, text, text, jsonb, text);

revoke all on function public.place_storefront_order(text, text, text, jsonb, text, text, text, text, text, text, text, text, text, text, text, integer, date, text, text, boolean) from public;
grant execute on function public.place_storefront_order(text, text, text, jsonb, text, text, text, text, text, text, text, text, text, text, text, integer, date, text, text, boolean) to anon, authenticated;

revoke all on function public.begin_storefront_payment(text, text, text, jsonb, text, text, text, text, text, text, text, text, text, jsonb, text, integer, date, text, text, boolean) from public;
grant execute on function public.begin_storefront_payment(text, text, text, jsonb, text, text, text, text, text, text, text, text, text, jsonb, text, integer, date, text, text, boolean) to anon, authenticated;

create or replace function private.customer_order_letter(target_store uuid, target_order uuid)
returns table (recipient text, subject text, html text, plain text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  sale public.orders%rowtype;
  customer_name text := '';
  customer_email text := '';
  customer_phone text := '';
  ship_street text := '';
  ship_city text := '';
  ship_zip text := '';
  item_rows text := '';
  plain_items text := '';
  subtotal numeric := 0;
  currency text := 'ILS';
  store_name text := '';
  store_host text := '';
  store_url text := '';
  logo_url text := '';
  contact_email text := '';
  discount_label text;
  address_html text := '';
  address_plain text := '';
  extras_html text := '';
  extras_plain text := '';
  heard_label text := '';
begin
  select * into sale from public.orders where id = target_order and store_id = target_store;
  if sale.id is null then
    return;
  end if;
  select coalesce(customer.name, ''), lower(btrim(coalesce(customer.email, ''))), coalesce(customer.phone, '')
  into customer_name, customer_email, customer_phone
  from public.customers as customer
  where customer.store_id = target_store and customer.id = sale.customer_id;
  if coalesce(customer_email, '') !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    return;
  end if;
  select btrim(coalesce(addr.street, '')), btrim(coalesce(addr.city, '')), btrim(coalesce(addr.zip, ''))
  into ship_street, ship_city, ship_zip
  from public.customer_addresses as addr
  where addr.store_id = target_store and addr.customer_id = sale.customer_id
  limit 1;
  select coalesce(settings.currency, 'ILS'), coalesce(settings.display_name, ''),
    case when coalesce(settings.logo_url, '') ~ '^https://[^[:space:]<>"]+$' then settings.logo_url else '' end
  into currency, store_name, logo_url
  from public.store_settings as settings
  where settings.store_id = target_store;
  currency := coalesce(currency, 'ILS');
  store_name := coalesce(nullif(store_name, ''), 'החנות');
  logo_url := coalesce(logo_url, '');
  select domain.hostname into store_host
  from public.store_domains as domain
  where domain.store_id = target_store and domain.verified_at is not null
  order by domain.kind = 'primary' desc, domain.hostname
  limit 1;
  store_url := case when coalesce(store_host, '') = '' then '' else 'https://' || store_host end;
  select lower(btrim(coalesce(saved.resend_from_email, ''))) into contact_email
  from private.store_messaging as saved
  where saved.store_id = target_store;
  contact_email := case when coalesce(contact_email, '') ~ '^[^@[:space:]<>"]+@[^@[:space:]<>"]+\.[^@[:space:]<>"]+$' then contact_email else '' end;

  select
    coalesce(sum(item.unit_price * item.quantity), 0),
    coalesce(string_agg(item.title || ' × ' || item.quantity::text || ' · ' || private.mail_amount(item.unit_price * item.quantity, currency), E'\n' order by item.id), ''),
    coalesce(string_agg(
      '<tr>'
      || '<td width="76" valign="middle" style="padding:16px 0 16px 12px;border-bottom:1px solid #efe7df;">'
      || case when photo.image_url is null then
           '<div style="width:64px;height:64px;border-radius:12px;background:#f6f1eb;"></div>'
         else
           '<img src="' || private.mail_attr(photo.image_url) || '" width="64" height="64" alt="" style="display:block;width:64px;height:64px;object-fit:cover;border-radius:12px;border:1px solid #efe7df;">'
         end
      || '</td>'
      || '<td valign="middle" style="padding:16px 0;border-bottom:1px solid #efe7df;text-align:right;">'
      || '<div style="font-size:15px;line-height:1.5;">' || private.mail_escape(item.title) || '</div>'
      || '<div style="margin-top:4px;color:#7e746a;font-size:13px;">כמות ' || item.quantity::text || '</div></td>'
      || '<td valign="middle" style="padding:16px 12px 16px 0;border-bottom:1px solid #efe7df;text-align:left;white-space:nowrap;font-size:15px;">'
      || private.mail_amount(item.unit_price * item.quantity, currency) || '</td></tr>',
      '' order by item.id), '')
  into subtotal, plain_items, item_rows
  from public.order_items as item
  left join lateral (
    select public.product_media_public_url(media.path) as image_url
    from public.product_variants as variant
    join public.product_media as media
      on media.store_id = variant.store_id
     and media.product_id = variant.product_id
    where variant.store_id = item.store_id
      and variant.id = item.variant_id
      and media.path !~* '\.(mp4|webm|mov)(\?|$)'
    order by media.position, media.id
    limit 1
  ) as photo on true
  where item.store_id = target_store and item.order_id = sale.id;

  discount_label := 'הנחה' || case when btrim(coalesce(sale.discount_code, '')) <> '' then ' (' || btrim(sale.discount_code) || ')' else '' end;

  if ship_street <> '' or ship_city <> '' or customer_phone <> '' or customer_email <> '' then
    address_plain := E'\n\nמשלוח אל\n' || customer_name
      || case when ship_street <> '' then E'\n' || ship_street else '' end
      || case when ship_city <> '' then E'\n' || ship_city || case when ship_zip <> '' then ' ' || ship_zip else '' end else '' end
      || case when customer_phone <> '' then E'\n' || customer_phone else '' end
      || case when customer_email <> '' then E'\n' || customer_email else '' end
      || case when btrim(coalesce(sale.shipping_name, '')) <> '' then E'\n' || sale.shipping_name else '' end;
    address_html := '<td valign="top" width="50%" style="padding:0 0 0 12px;font-size:14px;line-height:1.7;">'
      || '<div style="color:#7e746a;font-size:13px;margin-bottom:4px;">משלוח אל</div>'
      || private.mail_escape(customer_name)
      || case when ship_street <> '' then '<br>' || private.mail_escape(ship_street) else '' end
      || case when ship_city <> '' then '<br>' || private.mail_escape(ship_city) || case when ship_zip <> '' then ' <span dir="ltr">' || private.mail_escape(ship_zip) || '</span>' else '' end else '' end
      || case when customer_phone <> '' then '<br><span dir="ltr">' || private.mail_escape(customer_phone) || '</span>' else '' end
      || case when customer_email <> '' then '<br><span dir="ltr">' || private.mail_escape(customer_email) || '</span>' else '' end
      || case when btrim(coalesce(sale.shipping_name, '')) <> '' then '<br>' || private.mail_escape(sale.shipping_name) else '' end
      || '</td>';
  end if;

  if btrim(coalesce(sale.note, '')) <> '' then
    extras_html := extras_html || '<div style="margin-top:8px;"><div style="color:#7e746a;font-size:13px;margin-bottom:4px;">הערות משלוח</div>' || replace(private.mail_escape(sale.note), E'\n', '<br>') || '</div>';
    extras_plain := extras_plain || E'\nהערות משלוח: ' || sale.note;
  end if;
  if sale.pregnancy_week is not null then
    extras_html := extras_html || '<div style="margin-top:8px;"><div style="color:#7e746a;font-size:13px;margin-bottom:4px;">שבוע הריון</div>' || sale.pregnancy_week::text || '</div>';
    extras_plain := extras_plain || E'\nשבוע הריון: ' || sale.pregnancy_week::text;
  end if;
  if sale.baby_birth_date is not null then
    extras_html := extras_html || '<div style="margin-top:8px;"><div style="color:#7e746a;font-size:13px;margin-bottom:4px;">תאריך לידה</div>' || to_char(sale.baby_birth_date, 'DD.MM.YYYY') || '</div>';
    extras_plain := extras_plain || E'\nתאריך לידה: ' || to_char(sale.baby_birth_date, 'DD.MM.YYYY');
  end if;
  if btrim(coalesce(sale.heard_about, '')) <> '' then
    heard_label := sale.heard_about || case when btrim(coalesce(sale.heard_detail, '')) <> '' then ' · ' || sale.heard_detail else '' end;
    extras_html := extras_html || '<div style="margin-top:8px;"><div style="color:#7e746a;font-size:13px;margin-bottom:4px;">איך שמעת עלינו</div>' || private.mail_escape(heard_label) || '</div>';
    extras_plain := extras_plain || E'\nאיך שמעת עלינו: ' || heard_label;
  end if;
  if sale.marketing_consent then
    extras_html := extras_html || '<div style="margin-top:8px;"><div style="color:#7e746a;font-size:13px;margin-bottom:4px;">דיוור</div>אישרת לקבל עדכונים</div>';
    extras_plain := extras_plain || E'\nדיוור: אישרת לקבל עדכונים';
  end if;

  recipient := customer_email;
  subject := 'ההזמנה שלך #' || sale.order_number::text || ' התקבלה';
  plain := store_name || E'\nההזמנה התקבלה\nמספר הזמנה ' || sale.order_number::text || E'\n\n'
    || plain_items
    || E'\n\nסכום ביניים: ' || private.mail_amount(subtotal, currency)
    || E'\n' || coalesce(nullif(sale.shipping_name, ''), 'משלוח') || ': ' || case when coalesce(sale.shipping_amount, 0) > 0 then private.mail_amount(sale.shipping_amount, currency) else 'חינם' end
    || case when coalesce(sale.discount_amount, 0) > 0 then E'\n' || discount_label || ': −' || private.mail_amount(sale.discount_amount, currency) else '' end
    || E'\nסה״כ ששולם: ' || private.mail_amount(sale.total, currency)
    || address_plain
    || case when extras_plain <> '' then E'\n' || extras_plain else '' end
    || case when contact_email <> '' then E'\n\nיש שאלה? כתבו לנו: ' || contact_email else '' end
    || case when store_url = '' then '' else E'\n' || store_url end;
  html := '<div dir="rtl" style="margin:0;padding:32px 12px;background:#f6f1eb;font-family:Arial,Helvetica,sans-serif;color:#43392f;">'
    || '<div style="max-width:560px;margin:0 auto;background:#ffffff;border-radius:18px;overflow:hidden;">'
    || '<div style="padding:28px 28px 8px;text-align:center;">'
    || case when logo_url = '' then
         '<div style="font-size:13px;letter-spacing:2px;color:#8f6a4b;">' || private.mail_escape(store_name) || '</div>'
       else
         '<img src="' || private.mail_attr(logo_url) || '" alt="' || private.mail_attr(store_name) || '" width="148" style="display:inline-block;width:148px;max-width:148px;height:auto;border:0;">'
       end
    || '</div>'
    || '<div style="padding:8px 28px 26px;text-align:center;">'
    || '<div style="font-size:26px;font-weight:400;letter-spacing:-0.02em;">ההזמנה התקבלה</div>'
    || '<div style="margin-top:10px;display:inline-block;padding:6px 14px;border-radius:999px;background:#f6f1eb;font-size:13px;">מספר הזמנה ' || sale.order_number::text || '</div></div>'
    || '<div style="padding:0 28px 28px;">'
    || '<p style="margin:0 0 8px;font-size:15px;line-height:1.7;">היי ' || private.mail_escape(split_part(btrim(customer_name), ' ', 1)) || ', תודה שהזמנת! קיבלנו את ההזמנה ואת התשלום, ונעדכן כשהיא יוצאת אלייך.</p>'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;">' || item_rows || '</table>'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;margin-top:14px;">'
    || '<tr><td style="padding:4px 0;font-size:14px;color:#7e746a;text-align:right;">סכום ביניים</td><td style="padding:4px 0;font-size:14px;text-align:left;white-space:nowrap;">' || private.mail_amount(subtotal, currency) || '</td></tr>'
    || '<tr><td style="padding:4px 0;font-size:14px;color:#7e746a;text-align:right;">' || private.mail_escape(coalesce(nullif(sale.shipping_name, ''), 'משלוח')) || '</td><td style="padding:4px 0;font-size:14px;text-align:left;white-space:nowrap;">'
    || case when coalesce(sale.shipping_amount, 0) > 0 then private.mail_amount(sale.shipping_amount, currency) else 'חינם' end || '</td></tr>'
    || case when coalesce(sale.discount_amount, 0) > 0 then
         '<tr><td style="padding:4px 0;font-size:14px;color:#7e746a;text-align:right;">' || private.mail_escape(discount_label) || '</td><td style="padding:4px 0;font-size:14px;text-align:left;white-space:nowrap;color:#8f6a4b;">−' || private.mail_amount(sale.discount_amount, currency) || '</td></tr>'
       else '' end
    || '<tr><td style="padding:12px 0 0;border-top:1px solid #efe7df;font-size:17px;text-align:right;"><b>סה״כ ששולם</b></td><td style="padding:12px 0 0;border-top:1px solid #efe7df;font-size:17px;text-align:left;white-space:nowrap;"><b>' || private.mail_amount(sale.total, currency) || '</b></td></tr>'
    || '</table>'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;margin-top:22px;background:#faf6f2;border-radius:12px;"><tr><td style="padding:16px;">'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;"><tr>'
    || address_html
    || '<td valign="top" style="font-size:14px;line-height:1.7;">'
    || '<div style="color:#7e746a;font-size:13px;margin-bottom:4px;">תשלום</div>התשלום התקבל<br>'
    || '<span style="color:#7e746a;font-size:13px;">' || to_char(sale.created_at at time zone 'Asia/Jerusalem', 'DD.MM.YYYY') || '</span>'
    || extras_html
    || '</td></tr></table></td></tr></table>'
    || case when store_url = '' then '' else '<p style="margin:24px 0 0;text-align:center;"><a href="' || private.mail_attr(store_url) || '" style="display:inline-block;padding:14px 28px;border-radius:8px;background:#8f6a4b;color:#fffaf5;text-decoration:none;">חזרה לאתר</a></p>' end
    || case when contact_email = '' then '' else
         '<p style="margin:22px 0 0;text-align:center;font-size:13px;line-height:1.7;color:#7e746a;">יש שאלה על ההזמנה? כתבו לנו ל-<a href="mailto:' || private.mail_attr(contact_email) || '" style="color:#8f6a4b;">' || private.mail_escape(contact_email) || '</a></p>'
       end
    || '</div></div></div>';
  return next;
end;
$$;

revoke all on function private.customer_order_letter(uuid, uuid) from public, anon, authenticated;

do $patch$
declare
  src text;
begin
  src := pg_get_functiondef('private.owner_order_letter(uuid,uuid)'::regprocedure);
  src := replace(src, chr(13), '');
  if position('הערות משלוח' in src) > 0 then
    return;
  end if;
  if position('>הערה</td>' in src) = 0 or position('הערה: ' in src) = 0 then
    raise exception 'owner_order_letter note label moved';
  end if;
  if position('if sale.checkout_recorded then' in src) = 0 then
    raise exception 'owner_order_letter consent check moved';
  end if;
  src := replace(src, '>הערה</td>', '>הערות משלוח</td>');
  src := replace(src, 'הערה: ', 'הערות משלוח: ');
  src := replace(src, 'if sale.checkout_recorded then', 'if sale.checkout_recorded or sale.channel = ''חנות אונליין'' then');
  execute src;
end
$patch$;

notify pgrst, 'reload schema';
