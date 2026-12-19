-- What the customer filled in at checkout, for the admin order page.
create or replace function public.store_order_checkout(target_store uuid, order_no integer)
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
    'recorded', sale.checkout_recorded,
    'pregnancyWeek', sale.pregnancy_week,
    'babyBirthDate', sale.baby_birth_date,
    'heard', coalesce(sale.heard_about, ''),
    'heardDetail', coalesce(sale.heard_detail, ''),
    'marketingConsent', coalesce(sale.marketing_consent, false)
  );
end;
$$;

revoke all on function public.store_order_checkout(uuid, integer) from public, anon;
grant execute on function public.store_order_checkout(uuid, integer) to authenticated;
