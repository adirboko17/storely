-- An automatic free-shipping discount joins every other discount. Nothing else stacks.
-- Its minimum order is checked on what is left after the sale and the coupon.

create or replace function private.auto_free_shipping(target_store uuid, cart jsonb, merchandise numeric, customer_email text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.discounts as discount
    where discount.store_id = target_store
      and discount.kind = 'ship'
      and discount.method = 'auto'
      and discount.status = 'active'
      and (discount.starts_on is null or discount.starts_on <= current_date)
      and (discount.ends_on is null or discount.ends_on >= current_date)
      and (discount.usage_limit is null or discount.uses < discount.usage_limit)
      and (
        discount.min_type = 'none'
        or (discount.min_type = 'amount' and coalesce(merchandise, 0) >= discount.min_value)
        or (discount.min_type = 'qty' and coalesce((cart->>'quantity')::integer, 0) >= discount.min_value)
      )
      and not (discount.block_gift and private.checkout_has_gift(target_store, cart))
      and not (
        discount.once_per_customer
        and btrim(coalesce(customer_email, '')) <> ''
        and exists (
          select 1
          from public.orders as sale
          join public.customers as customer
            on customer.store_id = sale.store_id
           and customer.id = sale.customer_id
          where sale.store_id = target_store
            and lower(coalesce(customer.email, '')) = lower(btrim(customer_email))
            and lower(sale.discount_code) = lower(coalesce(discount.code, ''))
        )
      )
  );
$$;

revoke all on function private.auto_free_shipping(uuid, jsonb, numeric, text) from public, anon, authenticated;

-- A free-shipping coupon the customer typed keeps working as before.
do $patch$
declare
  src text;
  old_check text := $sql$    if coalesce(discount->>'freeShipping', 'false') = 'true' then
      ship := 0;
    end if;$sql$;
  new_check text := $sql$    if private.auto_free_shipping(
      found_store,
      cart || jsonb_build_object('giftCode', coalesce(gift_code, '')),
      (cart->>'subtotal')::numeric - (discount->>'amount')::numeric,
      customer_email
    ) or (btrim(coalesce(code, '')) <> '' and coalesce(discount->>'freeShipping', 'false') = 'true') then
      ship := 0;
      discount := discount || jsonb_build_object('freeShipping', true);
    elsif coalesce(discount->>'freeShipping', 'false') = 'true' then
      discount := discount || jsonb_build_object('freeShipping', false, 'code', '');
    end if;$sql$;
  old_field text := $sql$    'shipping', ship,$sql$;
  new_field text := $sql$    'shipping', ship,
    'freeShipping', coalesce(cart->>'saleLocked', 'false') <> 'true' and coalesce(discount->>'freeShipping', 'false') = 'true',$sql$;
begin
  src := replace(pg_get_functiondef('public.quote_storefront(text, text, text, jsonb, text, text, text)'::regprocedure), chr(13), '');
  if position('auto_free_shipping' in src) > 0 then
    return;
  end if;
  old_check := replace(old_check, chr(13), '');
  old_field := replace(old_field, chr(13), '');
  if position(old_check in src) = 0 or position(old_field in src) = 0 then
    raise exception 'quote_storefront free shipping check moved';
  end if;
  src := replace(src, old_check, replace(new_check, chr(13), ''));
  src := replace(src, old_field, replace(new_field, chr(13), ''));
  execute src;
end
$patch$;
