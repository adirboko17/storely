-- The storefront shows "free shipping from X" from the store's automatic free-shipping discount.
-- null means the store has no such discount, so the site shows no free-shipping message.
-- quote_storefront still decides the shipping that is charged.

create or replace function private.store_free_shipping_from(target_store uuid)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select min(case when discount.min_type = 'amount' then greatest(coalesce(discount.min_value, 0), 0) else 0 end)
  from public.discounts as discount
  where discount.store_id = target_store
    and discount.kind = 'ship'
    and discount.method = 'auto'
    and discount.status = 'active'
    and discount.min_type in ('amount', 'none')
    and coalesce(discount.eligibility, 'all') = 'all'
    and coalesce(discount.applies, 'all') = 'all'
    and (discount.starts_on is null or discount.starts_on <= current_date)
    and (discount.ends_on is null or discount.ends_on >= current_date)
    and (discount.usage_limit is null or discount.uses < discount.usage_limit);
$$;

revoke all on function private.store_free_shipping_from(uuid) from public, anon, authenticated;

do $patch$
declare
  src text;
  marker text := '    ''tracking'', jsonb_build_object(';
begin
  src := pg_get_functiondef('public.storefront_shop(text, text)'::regprocedure);
  if position('store_free_shipping_from' in src) > 0 then
    return;
  end if;
  if position(marker in src) = 0 then
    raise exception 'storefront_shop tracking field moved';
  end if;
  execute replace(src, marker, '    ''freeShippingFrom'', private.store_free_shipping_from(found_store),' || chr(10) || marker);
end
$patch$;
