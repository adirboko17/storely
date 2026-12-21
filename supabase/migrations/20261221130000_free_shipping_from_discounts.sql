-- Free shipping comes only from a free-shipping discount, so each store sets its own minimum.
-- The fixed 250 threshold overrode a store's own discount, for example free shipping from 299.

do $patch$
declare
  src text;
  fixed text := ' or coalesce((cart->>''subtotal'')::numeric, 0) >= 250 then';
begin
  src := pg_get_functiondef('public.quote_storefront(text, text, text, jsonb, text, text, text)'::regprocedure);
  if position(fixed in src) = 0 then
    raise exception 'quote_storefront free shipping check moved';
  end if;
  execute replace(src, fixed, ' then');

  src := pg_get_functiondef('private.mcp_commerce(uuid, text, jsonb)'::regprocedure);
  if position('''freeShippingSubtotal'', 250,' in src) = 0 or position('''סף המשלוח החינם קבוע על 250 ולא השתנה''' in src) = 0 then
    raise exception 'mcp_commerce free shipping fields moved';
  end if;
  src := replace(src, '''freeShippingSubtotal'', 250,', '''freeShippingSubtotal'', null,');
  src := replace(src, '''freeShippingEditable'', false,', '''freeShippingFrom'', ''discounts'',');
  src := replace(src, '''סף המשלוח החינם קבוע על 250 ולא השתנה''', '''משלוח חינם מוגדר כהנחת משלוח חינם עם מינימום הזמנה, לא כאן''');
  execute src;
end
$patch$;
