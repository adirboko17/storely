-- The order confirmation can point customers at a public address,
-- while the message itself still leaves from the connected sending address.

alter table private.store_messaging
  add column if not exists order_reply_email text not null default '';

update private.store_messaging
set order_reply_email = 'info@olisafecare.com'
where store_id = '27027a78-4e5b-43c8-b064-a43e8603e172'
  and order_reply_email = '';

do $patch$
declare
  src text;
begin
  src := pg_get_functiondef('private.customer_order_letter(uuid,uuid)'::regprocedure);
  src := replace(src, chr(13), '');
  if position('order_reply_email' in src) > 0 then
    return;
  end if;
  if position('select lower(btrim(coalesce(saved.resend_from_email, ''''))) into contact_email' in src) = 0 then
    raise exception 'customer_order_letter contact address moved';
  end if;
  src := replace(
    src,
    'select lower(btrim(coalesce(saved.resend_from_email, ''''))) into contact_email',
    'select lower(btrim(coalesce(nullif(saved.order_reply_email, ''''), saved.resend_from_email, ''''))) into contact_email'
  );
  execute src;
end
$patch$;
