-- Saving an edited order failed with "column reference discount_amount is ambiguous".
-- The discount and shipping variables had the same names as the columns they were saved to.

do $patch$
declare
  src text;
begin
  src := pg_get_functiondef('public.edit_store_order(uuid,integer,jsonb)'::regprocedure);
  if position('new_discount' in src) > 0 then
    return;
  end if;
  if position('discount_amount = discount_amount,' in src) = 0 or position('shipping_amount = shipping_amount,' in src) = 0 then
    raise exception 'edit_store_order amounts moved';
  end if;
  src := replace(src, 'discount_amount', 'new_discount');
  src := replace(src, 'shipping_amount', 'new_shipping');
  src := replace(src, 'new_discount = new_discount,', 'discount_amount = new_discount,');
  src := replace(src, 'new_shipping = new_shipping,', 'shipping_amount = new_shipping,');
  execute src;
end
$patch$;
