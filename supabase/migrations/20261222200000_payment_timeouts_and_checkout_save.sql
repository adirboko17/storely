-- The storefront calls these as anon, whose 3s limit cut off a paid order while it was being created
-- (Hyp verify, order, confirmation mail and admin push all run inside the call).
alter function public.begin_storefront_payment(text, text, text, jsonb, text, text, text, text, text, text, text, text, text, jsonb, text, integer, date, text, text, boolean)
  set statement_timeout = '15s';
alter function public.complete_storefront_payment(text, text, text)
  set statement_timeout = '15s';
alter function public.resolve_store_held_payment(uuid, uuid, text)
  set statement_timeout = '15s';

-- "on conflict (store_id, visitor_key)" clashed with the visitor_key argument, so the checkout form never saved its cart.
do $patch$
declare
  src text;
begin
  src := pg_get_functiondef('public.save_storefront_checkout(text,text,text,jsonb,text,text,text,text,text,text,text)'::regprocedure);
  src := replace(src, chr(13), '');
  if position('on conflict (store_id, visitor_key) do update' in src) > 0 then
    src := replace(src, 'on conflict (store_id, visitor_key) do update', 'on conflict on constraint checkout_drafts_store_id_visitor_key_key do update');
    execute src;
  elsif position('checkout_drafts_store_id_visitor_key_key' in src) = 0 then
    raise exception 'save_storefront_checkout conflict clause moved';
  end if;
end
$patch$;

notify pgrst, 'reload schema';
