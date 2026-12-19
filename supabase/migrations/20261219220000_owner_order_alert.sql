-- The new-order email to the store team: designed like the customer's confirmation, with everything needed to ship it,
-- and sent to the owners plus up to 5 extra addresses the store chooses.

alter table private.store_messaging
  add column if not exists order_alert_emails text[] not null default '{}';

alter table private.store_messaging
  drop constraint if exists store_messaging_order_alert_emails_check;
alter table private.store_messaging
  add constraint store_messaging_order_alert_emails_check check (cardinality(order_alert_emails) <= 5);

-- Item rows with a photo, the same look as the customer's confirmation.
create or replace function private.order_item_rows(target_store uuid, target_order uuid, currency text)
returns table (subtotal numeric, plain text, rows text, units integer)
language sql
stable
security definer
set search_path = ''
as $$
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
      '' order by item.id), ''),
    coalesce(sum(item.quantity), 0)::integer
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
  where item.store_id = target_store and item.order_id = target_order;
$$;

revoke all on function private.order_item_rows(uuid, uuid, text) from public, anon, authenticated;

create or replace function private.owner_order_letter(target_store uuid, target_order uuid)
returns table (subject text, html text, plain text)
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
  lines record;
  currency text := 'ILS';
  store_name text := '';
  logo_url text := '';
  admin_url text;
  mobile text;
  discount_label text;
  placed text;
  extras_html text := '';
  extras_plain text := '';
  label_style text := 'padding:3px 0;font-size:13px;color:#7e746a;text-align:right;vertical-align:top;white-space:nowrap;';
  value_style text := 'padding:3px 12px 3px 0;font-size:14px;text-align:right;';
begin
  select * into sale from public.orders where id = target_order and store_id = target_store;
  if sale.id is null then
    return;
  end if;
  select coalesce(customer.name, ''), lower(btrim(coalesce(customer.email, ''))), btrim(coalesce(customer.phone, ''))
  into customer_name, customer_email, customer_phone
  from public.customers as customer
  where customer.store_id = target_store and customer.id = sale.customer_id;
  customer_name := coalesce(nullif(btrim(customer_name), ''), 'לקוח');
  customer_email := coalesce(customer_email, '');
  customer_phone := coalesce(customer_phone, '');
  select btrim(coalesce(addr.street, '')), btrim(coalesce(addr.city, '')), btrim(coalesce(addr.zip, ''))
  into ship_street, ship_city, ship_zip
  from public.customer_addresses as addr
  where addr.store_id = target_store and addr.customer_id = sale.customer_id
  limit 1;
  ship_street := coalesce(ship_street, '');
  ship_city := coalesce(ship_city, '');
  ship_zip := coalesce(ship_zip, '');
  select coalesce(settings.currency, 'ILS'), coalesce(settings.display_name, ''),
    case when coalesce(settings.logo_url, '') ~ '^https://[^[:space:]<>"]+$' then settings.logo_url else '' end
  into currency, store_name, logo_url
  from public.store_settings as settings
  where settings.store_id = target_store;
  currency := coalesce(currency, 'ILS');
  store_name := coalesce(nullif(store_name, ''), 'החנות');
  logo_url := coalesce(logo_url, '');
  admin_url := private.platform_url() || '/admin/orders/' || sale.order_number::text;
  mobile := coalesce(private.il_mobile(customer_phone), '');
  select * into lines from private.order_item_rows(target_store, target_order, currency);
  discount_label := 'הנחה' || case when btrim(coalesce(sale.discount_code, '')) <> '' then ' (' || btrim(sale.discount_code) || ')' else '' end;
  placed := to_char(sale.created_at at time zone 'Asia/Jerusalem', 'DD.MM.YYYY · HH24:MI');

  if sale.pregnancy_week is not null then
    extras_html := extras_html || '<tr><td style="' || label_style || '">שבוע הריון</td><td style="' || value_style || '">' || sale.pregnancy_week::text || '</td></tr>';
    extras_plain := extras_plain || E'\nשבוע הריון: ' || sale.pregnancy_week::text;
  end if;
  if sale.baby_birth_date is not null then
    extras_html := extras_html || '<tr><td style="' || label_style || '">תאריך לידה</td><td style="' || value_style || '">' || to_char(sale.baby_birth_date, 'DD.MM.YYYY') || '</td></tr>';
    extras_plain := extras_plain || E'\nתאריך לידה: ' || to_char(sale.baby_birth_date, 'DD.MM.YYYY');
  end if;
  if btrim(coalesce(sale.heard_about, '')) <> '' then
    extras_html := extras_html || '<tr><td style="' || label_style || '">איך שמעה עלינו</td><td style="' || value_style || '">'
      || private.mail_escape(sale.heard_about || case when btrim(coalesce(sale.heard_detail, '')) <> '' then ' · ' || sale.heard_detail else '' end) || '</td></tr>';
    extras_plain := extras_plain || E'\nאיך שמעה עלינו: ' || sale.heard_about || case when btrim(coalesce(sale.heard_detail, '')) <> '' then ' · ' || sale.heard_detail else '' end;
  end if;
  if sale.checkout_recorded then
    extras_html := extras_html || '<tr><td style="' || label_style || '">דיוור</td><td style="' || value_style || '">' || case when sale.marketing_consent then 'אישרה לקבל דיוור' else 'לא אישרה דיוור' end || '</td></tr>';
    extras_plain := extras_plain || E'\nדיוור: ' || case when sale.marketing_consent then 'אישרה' else 'לא אישרה' end;
  end if;
  if btrim(coalesce(sale.note, '')) <> '' then
    extras_html := extras_html || '<tr><td style="' || label_style || '">הערה</td><td style="' || value_style || '">' || replace(private.mail_escape(sale.note), E'\n', '<br>') || '</td></tr>';
    extras_plain := extras_plain || E'\nהערה: ' || sale.note;
  end if;

  subject := 'הזמנה חדשה #' || sale.order_number::text || ' · ' || private.mail_amount(sale.total, currency) || ' · ' || customer_name;
  plain := 'הזמנה חדשה #' || sale.order_number::text || ' · ' || placed
    || E'\nסה״כ ' || private.mail_amount(sale.total, currency) || E'\n\nלקוח\n' || customer_name
    || case when customer_email <> '' then E'\n' || customer_email else '' end
    || case when customer_phone <> '' then E'\n' || customer_phone else '' end
    || E'\n\nמשלוח: ' || coalesce(nullif(sale.shipping_name, ''), 'משלוח')
    || case when ship_street <> '' then E'\n' || ship_street else '' end
    || case when ship_city <> '' then E'\n' || ship_city || case when ship_zip <> '' then ' ' || ship_zip else '' end else '' end
    || E'\n\n' || lines.plain
    || E'\n\nסכום ביניים: ' || private.mail_amount(lines.subtotal, currency)
    || E'\nמשלוח: ' || case when coalesce(sale.shipping_amount, 0) > 0 then private.mail_amount(sale.shipping_amount, currency) else 'חינם' end
    || case when coalesce(sale.discount_amount, 0) > 0 then E'\n' || discount_label || ': −' || private.mail_amount(sale.discount_amount, currency) else '' end
    || E'\nסה״כ: ' || private.mail_amount(sale.total, currency)
    || case when extras_plain <> '' then E'\n\nמהקופה' || extras_plain else '' end
    || E'\n\nלהזמנה בניהול: ' || admin_url;

  html := '<div dir="rtl" style="margin:0;padding:32px 12px;background:#f6f1eb;font-family:Arial,Helvetica,sans-serif;color:#43392f;">'
    || '<div style="max-width:560px;margin:0 auto;background:#ffffff;border-radius:18px;overflow:hidden;">'
    || '<div style="padding:28px 28px 8px;text-align:center;">'
    || case when logo_url = '' then
         '<div style="font-size:13px;letter-spacing:2px;color:#8f6a4b;">' || private.mail_escape(store_name) || '</div>'
       else
         '<img src="' || private.mail_attr(logo_url) || '" alt="' || private.mail_attr(store_name) || '" width="120" style="display:inline-block;width:120px;max-width:120px;height:auto;border:0;">'
       end
    || '</div>'
    || '<div style="padding:8px 28px 22px;text-align:center;">'
    || '<div style="font-size:13px;letter-spacing:1px;color:#8f6a4b;">יש הזמנה חדשה</div>'
    || '<div style="margin-top:6px;font-size:40px;font-weight:700;letter-spacing:-0.02em;color:#2f2721;" dir="ltr">' || private.mail_amount(sale.total, currency) || '</div>'
    || '<div style="margin-top:10px;display:inline-block;padding:6px 14px;border-radius:999px;background:#f6f1eb;font-size:13px;">הזמנה #' || sale.order_number::text || ' · ' || lines.units::text || ' פריטים · ' || placed || '</div></div>'
    || '<div style="padding:0 28px 28px;">'

    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;background:#faf6f2;border-radius:12px;"><tr><td style="padding:16px;">'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;"><tr>'
    || '<td valign="top" width="50%" style="padding:0 0 0 12px;font-size:14px;line-height:1.7;">'
    || '<div style="color:#7e746a;font-size:13px;margin-bottom:4px;">לקוח</div>'
    || '<b>' || private.mail_escape(customer_name) || '</b>'
    || case when customer_email <> '' then '<br><a href="mailto:' || private.mail_attr(customer_email) || '" style="color:#8f6a4b;" dir="ltr">' || private.mail_escape(customer_email) || '</a>' else '' end
    || case when customer_phone <> '' then '<br><a href="tel:' || private.mail_attr(customer_phone) || '" style="color:#43392f;text-decoration:none;" dir="ltr">' || private.mail_escape(customer_phone) || '</a>' else '' end
    || case when mobile <> '' then ' · <a href="https://wa.me/' || mobile || '" style="color:#8f6a4b;">וואטסאפ</a>' else '' end
    || '</td>'
    || '<td valign="top" style="font-size:14px;line-height:1.7;">'
    || '<div style="color:#7e746a;font-size:13px;margin-bottom:4px;">' || private.mail_escape(coalesce(nullif(sale.shipping_name, ''), 'משלוח')) || '</div>'
    || case when ship_street = '' and ship_city = '' then 'בלי כתובת משלוח' else
         private.mail_escape(ship_street)
         || case when ship_city <> '' then case when ship_street <> '' then '<br>' else '' end || private.mail_escape(ship_city) || case when ship_zip <> '' then ' <span dir="ltr">' || private.mail_escape(ship_zip) || '</span>' else '' end else '' end
       end
    || '</td></tr></table></td></tr></table>'

    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;margin-top:8px;">' || lines.rows || '</table>'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;margin-top:14px;">'
    || '<tr><td style="padding:4px 0;font-size:14px;color:#7e746a;text-align:right;">סכום ביניים</td><td style="padding:4px 0;font-size:14px;text-align:left;white-space:nowrap;">' || private.mail_amount(lines.subtotal, currency) || '</td></tr>'
    || '<tr><td style="padding:4px 0;font-size:14px;color:#7e746a;text-align:right;">' || private.mail_escape(coalesce(nullif(sale.shipping_name, ''), 'משלוח')) || '</td><td style="padding:4px 0;font-size:14px;text-align:left;white-space:nowrap;">'
    || case when coalesce(sale.shipping_amount, 0) > 0 then private.mail_amount(sale.shipping_amount, currency) else 'חינם' end || '</td></tr>'
    || case when coalesce(sale.discount_amount, 0) > 0 then
         '<tr><td style="padding:4px 0;font-size:14px;color:#7e746a;text-align:right;">' || private.mail_escape(discount_label) || '</td><td style="padding:4px 0;font-size:14px;text-align:left;white-space:nowrap;color:#8f6a4b;">−' || private.mail_amount(sale.discount_amount, currency) || '</td></tr>'
       else '' end
    || '<tr><td style="padding:12px 0 0;border-top:1px solid #efe7df;font-size:17px;text-align:right;"><b>סה״כ ששולם</b></td><td style="padding:12px 0 0;border-top:1px solid #efe7df;font-size:17px;text-align:left;white-space:nowrap;"><b>' || private.mail_amount(sale.total, currency) || '</b></td></tr>'
    || '</table>'

    || case when extras_html = '' then '' else
         '<div style="margin-top:22px;padding:14px 16px;border:1px solid #efe7df;border-radius:12px;">'
         || '<div style="color:#7e746a;font-size:13px;margin-bottom:6px;">פרטים מהקופה</div>'
         || '<table role="presentation" cellpadding="0" cellspacing="0" style="border-collapse:collapse;">' || extras_html || '</table></div>'
       end

    || '<p style="margin:24px 0 0;text-align:center;"><a href="' || private.mail_attr(admin_url) || '" style="display:inline-block;padding:14px 28px;border-radius:8px;background:#8f6a4b;color:#fffaf5;text-decoration:none;">לפתיחת ההזמנה בניהול</a></p>'
    || '<p style="margin:18px 0 0;text-align:center;font-size:12px;color:#9a9088;">ההתראה נשלחה מ-Storely לצוות של ' || private.mail_escape(store_name) || '</p>'
    || '</div></div></div>';
  return next;
end;
$$;

revoke all on function private.owner_order_letter(uuid, uuid) from public, anon, authenticated;

create or replace function private.order_alert_recipients(target_store uuid)
returns table (email text)
language sql
stable
security definer
set search_path = ''
as $$
  select distinct lower(btrim(found.email))
  from (
    select account.email::text as email
    from public.store_members as member
    join public.roles as role on role.store_id = member.store_id and role.id = member.role_id
    join auth.users as account on account.id = member.user_id
    where member.store_id = target_store and role.key = 'owner'
    union all
    select unnest(saved.order_alert_emails)
    from private.store_messaging as saved
    where saved.store_id = target_store
  ) as found
  where lower(btrim(found.email)) ~ '^[^@[:space:]<>"]+@[^@[:space:]<>"]+\.[^@[:space:]<>"]+$';
$$;

revoke all on function private.order_alert_recipients(uuid) from public, anon, authenticated;

create or replace function private.mail_new_order(target_store uuid, target_order uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  sale public.orders%rowtype;
  customer_name text := '';
  customer_email text := '';
  plain_items text := '';
  letter record;
  recipient text;
  sent_count integer := 0;
begin
  if exists (select 1 from private.order_mail_log where order_id = target_order and customer_sent_at is not null) then
    return;
  end if;
  if exists (select 1 from private.order_mail_log where order_id = target_order) then
    perform private.send_customer_order_mail(target_store, target_order);
    return;
  end if;
  if not exists (select 1 from private.store_messaging as saved where saved.store_id = target_store and saved.resend_api_key <> '' and saved.resend_from_email <> '') then
    return;
  end if;
  select * into sale from public.orders where id = target_order and store_id = target_store;
  if sale.id is null then
    return;
  end if;
  select coalesce(customer.name, ''), coalesce(customer.email, '')
  into customer_name, customer_email
  from public.customers as customer
  where customer.store_id = target_store and customer.id = sale.customer_id;
  customer_name := coalesce(customer_name, '');
  customer_email := coalesce(customer_email, '');
  select coalesce(string_agg(item.title || ' × ' || item.quantity::text || ' · ' || trim(to_char(item.unit_price, 'FM999999990.00')) || ' ₪', E'\n' order by item.id), '')
  into plain_items
  from public.order_items as item
  where item.store_id = target_store and item.order_id = sale.id;

  select * into letter from private.owner_order_letter(target_store, target_order);
  if letter.subject is not null then
    for recipient in select found.email from private.order_alert_recipients(target_store) as found loop
      if private.resend_send(target_store, recipient, letter.subject, letter.html, letter.plain) then
        sent_count := sent_count + 1;
      end if;
    end loop;
  end if;
  if sent_count > 0 then
    insert into private.order_mail_log (order_id, store_id) values (target_order, target_store) on conflict (order_id) do nothing;
  end if;
  if customer_email <> '' then
    update private.marketing_jobs set status = 'cancelled'
    where store_id = target_store and recipient = lower(customer_email) and status = 'pending' and event in ('checkout', 'cart');
    perform private.dispatch_marketing(target_store, 'paid', jsonb_build_object('email', customer_email, 'name', customer_name, 'items', plain_items, 'total', trim(to_char(sale.total, 'FM999999990.00')) || ' ₪', 'ref', sale.order_number::text));
  end if;
  perform private.send_customer_order_mail(target_store, target_order);
  perform private.flush_marketing_mail();
end;
$$;

revoke all on function private.mail_new_order(uuid, uuid) from public, anon, authenticated;

-- Admin: who gets the alert, changing the extra addresses, and a test with the latest order.

create or replace function public.store_order_alerts(target_store uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not private.can_manage_email(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'owners', coalesce((
      select jsonb_agg(lower(account.email::text) order by account.email)
      from public.store_members as member
      join public.roles as role on role.store_id = member.store_id and role.id = member.role_id
      join auth.users as account on account.id = member.user_id
      where member.store_id = target_store and role.key = 'owner'
    ), '[]'::jsonb),
    'extra', coalesce((select to_jsonb(saved.order_alert_emails) from private.store_messaging as saved where saved.store_id = target_store), '[]'::jsonb),
    'ready', exists (select 1 from private.store_messaging as saved where saved.store_id = target_store and saved.resend_api_key <> '' and saved.resend_from_email <> '')
  );
end;
$$;

revoke all on function public.store_order_alerts(uuid) from public, anon;
grant execute on function public.store_order_alerts(uuid) to authenticated;

create or replace function public.save_store_order_alerts(target_store uuid, emails text[])
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  cleaned text[];
begin
  if not private.can_manage_email(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  select coalesce(array_agg(distinct lower(btrim(item))), '{}') into cleaned
  from unnest(coalesce(emails, '{}')) as item
  where btrim(item) <> '';
  if exists (select 1 from unnest(cleaned) as item where item !~ '^[^@[:space:]<>"]+@[^@[:space:]<>"]+\.[^@[:space:]<>"]+$' or length(item) > 160) then
    raise exception 'אחת הכתובות לא תקינה' using errcode = '22023';
  end if;
  if cardinality(cleaned) > 5 then
    raise exception 'אפשר להוסיף עד 5 כתובות' using errcode = '22023';
  end if;
  insert into private.store_messaging (store_id, order_alert_emails)
  values (target_store, cleaned)
  on conflict (store_id) do update set order_alert_emails = excluded.order_alert_emails, updated_at = now();
  return public.store_order_alerts(target_store);
end;
$$;

revoke all on function public.save_store_order_alerts(uuid, text[]) from public, anon;
grant execute on function public.save_store_order_alerts(uuid, text[]) to authenticated;

create or replace function public.send_test_order_alert(target_store uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  latest uuid;
  latest_number bigint;
  letter record;
  recipient text;
  sent_count integer := 0;
begin
  if not private.can_manage_email(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if not exists (select 1 from private.store_messaging as saved where saved.store_id = target_store and saved.resend_api_key <> '' and saved.resend_from_email <> '') then
    raise exception 'קודם מחברים את Resend' using errcode = '22023';
  end if;
  select sale.id, sale.order_number into latest, latest_number
  from public.orders as sale
  where sale.store_id = target_store
  order by sale.created_at desc
  limit 1;
  if latest is null then
    raise exception 'עוד אין הזמנות בחנות' using errcode = '22023';
  end if;
  select * into letter from private.owner_order_letter(target_store, latest);
  for recipient in select found.email from private.order_alert_recipients(target_store) as found loop
    if private.resend_send(target_store, recipient, '[בדיקה] ' || letter.subject, letter.html, letter.plain) then
      sent_count := sent_count + 1;
    end if;
  end loop;
  return jsonb_build_object('sent', sent_count, 'order', latest_number);
end;
$$;

revoke all on function public.send_test_order_alert(uuid) from public, anon;
grant execute on function public.send_test_order_alert(uuid) to authenticated;
