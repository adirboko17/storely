-- Refunds keep their reason, can return items to stock, and are written to the order timeline.
-- Orders without a Hyp charge (for example imported from Wix) can record a refund made elsewhere.

alter table public.refunds
  add column if not exists reason text not null default '',
  add column if not exists manual boolean not null default false,
  add column if not exists created_at timestamptz not null default now();

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'refunds_reason_length' and conrelid = 'public.refunds'::regclass) then
    alter table public.refunds add constraint refunds_reason_length check (char_length(reason) <= 300);
  end if;
end $$;

create or replace function public.store_order_refund_info(target_store uuid, order_no integer)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  sale public.orders%rowtype;
begin
  if not private.can_manage_store(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  select * into sale
  from public.orders as saved
  where saved.store_id = target_store
    and saved.order_number = order_no;
  if not found then
    return null;
  end if;
  return jsonb_build_object(
    'hyp', exists (
      select 1
      from private.storefront_payments as payment
      where payment.store_id = target_store
        and payment.order_number = sale.order_number::text
        and payment.status = 'paid'
        and coalesce(payment.hyp_id, '') <> ''
    ),
    'total', sale.total,
    'refunded', coalesce(sale.refunded, 0),
    'refunds', coalesce((
      select jsonb_agg(jsonb_build_object('amount', refund.amount, 'reason', refund.reason, 'manual', refund.manual, 'at', refund.created_at) order by refund.created_at)
      from public.refunds as refund
      join public.payments as card on card.store_id = refund.store_id and card.id = refund.payment_id
      where refund.store_id = target_store
        and card.order_id = sale.id
    ), '[]'::jsonb)
  );
end;
$$;

revoke all on function public.store_order_refund_info(uuid, integer) from public, anon;
grant execute on function public.store_order_refund_info(uuid, integer) to authenticated;

drop function if exists public.refund_store_order(uuid, integer, numeric);

create or replace function public.refund_store_order(
  target_store uuid,
  order_number integer,
  amount numeric,
  reason text default '',
  restock jsonb default '[]'::jsonb,
  manual boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  sale public.orders%rowtype;
  attempt private.storefront_payments%rowtype;
  payment_id uuid;
  terminal text;
  api_password text;
  credit numeric(12, 2) := round(coalesce(amount, 0), 2);
  clean_reason text := left(btrim(coalesce(reason, '')), 300);
  already numeric(12, 2);
  response text;
  refund_url text;
  line record;
  back integer;
  stock_id uuid;
  restocked integer := 0;
  entry_text text;
  wanted_lines jsonb;
begin
  if not private.can_manage_store(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if credit <= 0 or credit > 1000000 then
    return jsonb_build_object('ok', false, 'reason', 'הסכום לזיכוי לא תקין');
  end if;

  select sale_row.*
  into sale
  from public.orders as sale_row
  where sale_row.store_id = target_store
    and sale_row.order_number = refund_store_order.order_number
  for update;
  if sale.id is null then
    return jsonb_build_object('ok', false, 'reason', 'ההזמנה לא נמצאה');
  end if;

  already := round(coalesce(sale.refunded, 0), 2);
  if credit > round(sale.total - already, 2) + 0.009 then
    return jsonb_build_object('ok', false, 'reason', 'הסכום גבוה מהיתרה לזיכוי');
  end if;

  select coalesce(jsonb_agg(jsonb_build_object('line', (entry->>'line')::integer, 'quantity', (entry->>'quantity')::integer)), '[]'::jsonb)
  into wanted_lines
  from jsonb_array_elements(case when jsonb_typeof(restock) = 'array' then restock else '[]'::jsonb end) as entry
  where jsonb_typeof(entry) = 'object'
    and coalesce(entry->>'line', '') ~ '^[0-9]{1,4}$'
    and coalesce(entry->>'quantity', '') ~ '^[0-9]{1,6}$';

  select payment.*
  into attempt
  from private.storefront_payments as payment
  where payment.store_id = target_store
    and payment.order_number = sale.order_number::text
    and payment.status = 'paid'
    and coalesce(payment.hyp_id, '') <> ''
  order by payment.created_at desc
  limit 1
  for update;

  if attempt.id is not null and coalesce(manual, false) then
    return jsonb_build_object('ok', false, 'reason', 'ההזמנה שולמה ב-Hyp, אז מזכים דרך Hyp');
  end if;
  if attempt.id is null and not coalesce(manual, false) then
    return jsonb_build_object('ok', false, 'reason', 'אין עסקת סליקה לזיכוי');
  end if;

  if attempt.id is not null then
    select credentials.terminal, credentials.api_password
    into terminal, api_password
    from private.hyp_credentials(target_store) as credentials;
    if coalesce(terminal, '') = '' or coalesce(api_password, '') = '' then
      return jsonb_build_object('ok', false, 'reason', 'הסליקה של החנות לא מחוברת');
    end if;

    refund_url := 'https://pay.hyp.co.il/p/?action=zikoyAPI'
      || '&Masof=' || private.percent_encode(terminal)
      || '&PassP=' || private.percent_encode(api_password)
      || '&TransId=' || private.percent_encode(attempt.hyp_id)
      || '&Amount=' || private.percent_encode(private.hyp_money(credit));
    response := private.hyp_get(refund_url || '&SendHesh=True');
    if private.form_value(coalesce(response, ''), 'CCode') <> '0' then
      response := private.hyp_get(refund_url);
    end if;
    if position('PassP=' in coalesce(response, '')) > 0 or position('KEY=' in coalesce(response, '')) > 0 then
      return jsonb_build_object('ok', false, 'reason', 'לא הצלחנו לזכות ב-Hyp');
    end if;
    if private.form_value(coalesce(response, ''), 'CCode') = '33' then
      return jsonb_build_object('ok', false, 'reason', 'הסכום גבוה מהחיוב המקורי');
    end if;
    if private.form_value(coalesce(response, ''), 'CCode') = '902' then
      return jsonb_build_object('ok', false, 'reason', 'Hyp דחה את פרטי המסוף');
    end if;
    if private.form_value(coalesce(response, ''), 'CCode') <> '0' then
      return jsonb_build_object('ok', false, 'reason', 'Hyp לא אישר את הזיכוי (קוד ' || coalesce(nullif(private.form_value(coalesce(response, ''), 'CCode'), ''), '?') || ')');
    end if;
  end if;

  select card.id
  into payment_id
  from public.payments as card
  where card.store_id = target_store
    and card.order_id = sale.id
  limit 1;
  if payment_id is null then
    insert into public.payments (store_id, order_id, amount, status)
    values (target_store, sale.id, sale.total, 'paid')
    returning id into payment_id;
  end if;

  insert into public.refunds (store_id, payment_id, amount, reason, manual)
  values (target_store, payment_id, credit, clean_reason, coalesce(manual, false));

  begin
    for line in
      select item.variant_id, least((wanted.value->>'quantity')::integer, item.quantity) as wanted
      from (
        select saved.*, row_number() over (order by saved.id) - 1 as position
        from public.order_items as saved
        where saved.store_id = target_store
          and saved.order_id = sale.id
      ) as item
      join jsonb_array_elements(wanted_lines) as wanted
        on (wanted.value->>'line')::integer = item.position
      where item.variant_id is not null
    loop
      back := line.wanted;
      continue when back <= 0 or not private.variant_tracks_inventory(target_store, line.variant_id);
      stock_id := null;
      update public.inventory_items as inventory
      set available = inventory.available + back
      where inventory.store_id = target_store
        and inventory.variant_id = line.variant_id
      returning inventory.id into stock_id;
      continue when stock_id is null;
      insert into public.inventory_movements (store_id, inventory_item_id, quantity, reason)
      values (target_store, stock_id, back, 'refund');
      restocked := restocked + back;
    end loop;
  exception when others then
    restocked := 0;
  end;

  entry_text := case when attempt.id is not null
      then 'זוכו ₪' || to_char(credit, 'FM999,999,990.00') || ' לכרטיס ששילם, דרך Hyp.'
      else 'נרשם החזר של ₪' || to_char(credit, 'FM999,999,990.00') || ' שבוצע מחוץ ל-Storely.'
    end
    || case when clean_reason <> '' then ' סיבה: ' || clean_reason || '.' else '' end
    || case when restocked = 1 then ' פריט אחד הוחזר למלאי.' when restocked > 1 then ' ' || restocked || ' פריטים הוחזרו למלאי.' else '' end;

  update public.orders as sale_row
  set refunded = round(coalesce(sale_row.refunded, 0) + credit, 2),
      financial_status = case
        when round(coalesce(sale_row.refunded, 0) + credit, 2) >= sale_row.total - 0.009 then 'refunded'
        else 'partially_refunded'
      end,
      timeline = sale_row.timeline || jsonb_build_array(jsonb_build_object('text', entry_text, 'at', now()))
  where sale_row.id = sale.id;

  update public.payments as card
  set status = case
    when round(already + credit, 2) >= sale.total - 0.009 then 'refunded'
    else 'partially_refunded'
  end
  where card.id = payment_id;

  return jsonb_build_object(
    'ok', true,
    'refunded', round(already + credit, 2),
    'remaining', round(sale.total - already - credit, 2),
    'status', case when round(already + credit, 2) >= sale.total - 0.009 then 'refunded' else 'partially_refunded' end,
    'restocked', restocked,
    'text', entry_text
  );
end;
$$;

revoke all on function public.refund_store_order(uuid, integer, numeric, text, jsonb, boolean) from public, anon;
grant execute on function public.refund_store_order(uuid, integer, numeric, text, jsonb, boolean) to authenticated;
