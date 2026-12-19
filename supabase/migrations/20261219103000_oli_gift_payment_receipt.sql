-- Gift-only Hyp returns have no product order on the payment row's place result.
-- The receipt should come from the gift order that settlement created.

do $patch$
declare
  src text;
begin
  src := pg_get_functiondef('public.complete_storefront_payment(text,text,text)'::regprocedure);
  src := replace(src, chr(13), '');
  if position('coalesce(nullif(placed->>''orderNumber'', ''''), nullif(settled->>''orderNumber'', ''''))::integer' in src) > 0 then
    return;
  end if;
  if position('receipt := private.storefront_order_summary(found_store, (placed->>''orderNumber'')::integer);' in src) = 0 then
    raise exception 'complete receipt lookup moved';
  end if;
  src := replace(
    src,
    'receipt := private.storefront_order_summary(found_store, (placed->>''orderNumber'')::integer);',
    'receipt := private.storefront_order_summary(found_store, coalesce(nullif(placed->>''orderNumber'', ''''), nullif(settled->>''orderNumber'', ''''))::integer);'
  );
  execute src;
end;
$patch$;

notify pgrst, 'reload schema';
