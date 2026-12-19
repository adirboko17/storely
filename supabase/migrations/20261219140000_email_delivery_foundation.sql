create table if not exists private.platform_settings (
  key text primary key,
  value text not null default '',
  updated_at timestamptz not null default now()
);

alter table private.platform_settings enable row level security;
alter table private.platform_settings force row level security;
revoke all on table private.platform_settings from public, anon, authenticated;

insert into private.platform_settings (key, value)
values ('app_url', 'https://www.ecomstorely.app')
on conflict (key) do nothing;

create or replace function private.platform_url()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((select rtrim(setting.value, '/') from private.platform_settings as setting where setting.key = 'app_url'), '');
$$;

revoke all on function private.platform_url() from public, anon, authenticated;

do $vault$
begin
  if not exists (select 1 from vault.secrets where name = 'storely:unsubscribe-key') then
    perform vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'storely:unsubscribe-key', 'Signs Storely unsubscribe links');
  end if;
end
$vault$;

alter table private.store_messaging add column if not exists resend_key_secret uuid;

create or replace function private.resend_key_mask(raw text)
returns text
language sql
immutable
set search_path = ''
as $$
  select 're_vaulted_xxxxxxxxxxxx' || right(raw, 4);
$$;

revoke all on function private.resend_key_mask(text) from public, anon, authenticated;

create or replace function private.vault_resend_key()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean text := btrim(coalesce(new.resend_api_key, ''));
  secret_name text := 'resend:' || new.store_id::text;
  secret_id uuid;
begin
  select secret.id into secret_id from vault.secrets as secret where secret.name = secret_name;
  if clean = '' then
    if tg_op = 'UPDATE' and coalesce(old.resend_api_key, '') <> '' and secret_id is not null then
      delete from vault.secrets where id = secret_id;
    end if;
    if tg_op = 'UPDATE' then
      new.resend_key_secret := null;
    end if;
    new.resend_api_key := '';
    return new;
  end if;
  if clean ~ '^re_vaulted_x{12}[A-Za-z0-9_-]{4}$' then
    new.resend_key_secret := case when tg_op = 'UPDATE' then coalesce(old.resend_key_secret, secret_id) else secret_id end;
    return new;
  end if;
  if secret_id is null then
    secret_id := vault.create_secret(clean, secret_name, 'Resend API key');
  else
    perform vault.update_secret(secret_id, clean, secret_name, 'Resend API key');
  end if;
  new.resend_key_secret := secret_id;
  new.resend_api_key := private.resend_key_mask(clean);
  return new;
end;
$$;

revoke all on function private.vault_resend_key() from public, anon, authenticated;

drop trigger if exists store_messaging_vault_resend_key on private.store_messaging;
create trigger store_messaging_vault_resend_key
before insert or update of resend_api_key on private.store_messaging
for each row execute function private.vault_resend_key();

update private.store_messaging
set resend_api_key = resend_api_key
where resend_api_key <> ''
  and resend_api_key !~ '^re_vaulted_x{12}[A-Za-z0-9_-]{4}$';

create or replace function private.store_resend_key(target_store uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when saved.resend_api_key ~ '^re_vaulted_x{12}[A-Za-z0-9_-]{4}$' then (
      select secret.decrypted_secret from vault.decrypted_secrets as secret where secret.id = saved.resend_key_secret
    )
    else nullif(saved.resend_api_key, '')
  end
  from private.store_messaging as saved
  where saved.store_id = target_store;
$$;

revoke all on function private.store_resend_key(uuid) from public, anon, authenticated;

create or replace function public.platform_messaging_secrets(target_store uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  saved private.store_messaging%rowtype;
begin
  if not private.is_platform_operator('platform.stores.create') then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  select * into saved from private.store_messaging where store_id = target_store;
  if not found then
    return jsonb_build_object('resendApiKey', '', 'resendFromEmail', '');
  end if;
  return jsonb_build_object(
    'resendApiKey', coalesce(private.store_resend_key(target_store), ''),
    'resendFromEmail', saved.resend_from_email
  );
end;
$$;

revoke all on function public.platform_messaging_secrets(uuid) from public, anon;
grant execute on function public.platform_messaging_secrets(uuid) to authenticated;

create table if not exists private.store_email_delivery (
  store_id uuid primary key references public.stores (id) on delete cascade,
  key_scope text not null default 'unknown',
  domain_id text not null default '',
  domain_name text not null default '',
  domain_status text not null default 'unknown',
  tracking boolean not null default false,
  webhook_id text not null default '',
  webhook_secret_id uuid,
  last_error text not null default '',
  checked_at timestamptz,
  constraint store_email_delivery_scope_check check (key_scope in ('unknown', 'full', 'sending', 'invalid'))
);

alter table private.store_email_delivery enable row level security;
alter table private.store_email_delivery force row level security;
revoke all on table private.store_email_delivery from public, anon, authenticated;

create or replace function private.forget_store_email_secret()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if old.webhook_secret_id is not null then
    delete from vault.secrets where id = old.webhook_secret_id;
  end if;
  return old;
end;
$$;

revoke all on function private.forget_store_email_secret() from public, anon, authenticated;

drop trigger if exists store_email_delivery_forget_secret on private.store_email_delivery;
create trigger store_email_delivery_forget_secret
after delete on private.store_email_delivery
for each row execute function private.forget_store_email_secret();

alter table private.marketing_jobs
  add column if not exists flow_id text not null default '',
  add column if not exists step_key text not null default '',
  add column if not exists campaign_id uuid,
  add column if not exists resend_id text,
  add column if not exists sent_at timestamptz,
  add column if not exists delivered_at timestamptz,
  add column if not exists opened_at timestamptz,
  add column if not exists clicked_at timestamptz,
  add column if not exists bounced_at timestamptz,
  add column if not exists complained_at timestamptz,
  add column if not exists unsubscribed_at timestamptz,
  add column if not exists open_count integer not null default 0,
  add column if not exists click_count integer not null default 0,
  add column if not exists error text not null default '';

update private.marketing_jobs
set flow_id = split_part(dedupe, ':', 2),
    step_key = split_part(dedupe, ':', 3)
where flow_id = '' and event not in ('test');

update private.marketing_jobs
set sent_at = created_at
where status = 'sent' and sent_at is null;

create index if not exists marketing_jobs_resend_id_idx on private.marketing_jobs (store_id, resend_id) where resend_id is not null;
create index if not exists marketing_jobs_recipient_idx on private.marketing_jobs (store_id, recipient, sent_at desc);
create index if not exists marketing_jobs_flow_idx on private.marketing_jobs (store_id, flow_id, sent_at desc);
create index if not exists marketing_jobs_pending_idx on private.marketing_jobs (send_at) where status = 'pending';

create table if not exists private.marketing_mail_events (
  id bigint generated always as identity primary key,
  store_id uuid not null references public.stores (id) on delete cascade,
  svix_id text not null,
  resend_id text not null default '',
  kind text not null,
  link text not null default '',
  occurred_at timestamptz not null default now(),
  received_at timestamptz not null default now(),
  constraint marketing_mail_events_once unique (store_id, svix_id)
);

create index if not exists marketing_mail_events_resend_idx on private.marketing_mail_events (store_id, resend_id);

alter table private.marketing_mail_events enable row level security;
alter table private.marketing_mail_events force row level security;
revoke all on table private.marketing_mail_events from public, anon, authenticated;

create table if not exists private.marketing_attributions (
  order_id uuid primary key references public.orders (id) on delete cascade,
  store_id uuid not null references public.stores (id) on delete cascade,
  job_id uuid references private.marketing_jobs (id) on delete set null,
  flow_id text not null default '',
  step_key text not null default '',
  campaign_id uuid,
  touch text not null,
  revenue numeric(12, 2) not null default 0,
  attributed_at timestamptz not null default now(),
  constraint marketing_attributions_touch_check check (touch in ('click', 'open'))
);

create index if not exists marketing_attributions_store_idx on private.marketing_attributions (store_id, attributed_at desc);

alter table private.marketing_attributions enable row level security;
alter table private.marketing_attributions force row level security;
revoke all on table private.marketing_attributions from public, anon, authenticated;

create or replace function private.mail_attr(raw text)
returns text
language sql
immutable
set search_path = ''
as $$
  select replace(private.mail_escape(raw), '"', '&quot;');
$$;

revoke all on function private.mail_attr(text) from public, anon, authenticated;

create or replace function private.unsubscribe_token(target_store uuid, address text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select encode(convert_to(target_store::text || ':' || lower(btrim(address)), 'UTF8'), 'hex')
    || '.'
    || left(encode(extensions.hmac(
      convert_to(target_store::text || ':' || lower(btrim(address)), 'UTF8'),
      decode(secret.decrypted_secret, 'hex'),
      'sha256'
    ), 'hex'), 32)
  from vault.decrypted_secrets as secret
  where secret.name = 'storely:unsubscribe-key'
  limit 1;
$$;

revoke all on function private.unsubscribe_token(uuid, text) from public, anon, authenticated;

create or replace function private.unsubscribe_url(target_store uuid, address text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select private.platform_url() || '/u/' || private.unsubscribe_token(target_store, address);
$$;

revoke all on function private.unsubscribe_url(uuid, text) from public, anon, authenticated;

create or replace function private.read_unsubscribe_token(token text)
returns table (found_store uuid, found_address text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  raw text;
  store_part text;
  address_part text;
begin
  if coalesce(token, '') !~ '^[0-9a-f]{40,620}\.[0-9a-f]{32}$' then
    return;
  end if;
  begin
    raw := convert_from(decode(split_part(token, '.', 1), 'hex'), 'UTF8');
  exception
    when others then
      return;
  end;
  if raw !~ '^[0-9a-f-]{36}:[^@[:space:]]+@[^@[:space:]]+$' then
    return;
  end if;
  store_part := left(raw, 36);
  address_part := substr(raw, 38);
  if private.unsubscribe_token(store_part::uuid, address_part) is distinct from token then
    return;
  end if;
  found_store := store_part::uuid;
  found_address := address_part;
  return next;
end;
$$;

revoke all on function private.read_unsubscribe_token(text) from public, anon, authenticated;

create or replace function private.store_display_name(target_store uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(nullif(btrim(settings.display_name), ''), store.name, 'החנות')
  from public.stores as store
  left join public.store_settings as settings on settings.store_id = store.id
  where store.id = target_store;
$$;

revoke all on function private.store_display_name(uuid) from public, anon, authenticated;

create or replace function public.unsubscribe_status(token text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  found record;
begin
  select * into found from private.read_unsubscribe_token(token);
  if found.found_store is null then
    return jsonb_build_object('ok', false);
  end if;
  return jsonb_build_object(
    'ok', true,
    'storeName', private.store_display_name(found.found_store),
    'email', regexp_replace(found.found_address, '^(.)[^@]*(@.*)$', '\1•••\2'),
    'unsubscribed', exists (
      select 1 from public.marketing_suppressions as blocked
      where blocked.store_id = found.found_store
        and blocked.channel = 'email'
        and blocked.address = found.found_address
    )
  );
end;
$$;

revoke all on function public.unsubscribe_status(text) from public;
grant execute on function public.unsubscribe_status(text) to anon, authenticated;

create or replace function public.unsubscribe_email(token text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  found record;
begin
  select * into found from private.read_unsubscribe_token(token);
  if found.found_store is null then
    return jsonb_build_object('ok', false);
  end if;
  update public.customers as customer
  set email_consent_status = 'unsubscribed',
      email_consent_source = 'unsubscribe_link',
      email_consent_at = now()
  where customer.store_id = found.found_store
    and lower(btrim(customer.email)) = found.found_address
    and customer.email_consent_status <> 'unsubscribed';
  insert into public.marketing_suppressions (store_id, channel, address, reason, source)
  values (found.found_store, 'email', found.found_address, 'unsubscribe', 'unsubscribe_link')
  on conflict (store_id, channel, address) do nothing;
  update private.marketing_jobs as job
  set unsubscribed_at = now()
  where job.id = (
    select latest.id from private.marketing_jobs as latest
    where latest.store_id = found.found_store
      and latest.recipient = found.found_address
      and latest.status = 'sent'
    order by latest.sent_at desc nulls last
    limit 1
  )
    and job.unsubscribed_at is null;
  update private.marketing_jobs as job
  set status = 'cancelled', error = 'unsubscribed'
  where job.store_id = found.found_store
    and job.recipient = found.found_address
    and job.status = 'pending';
  return jsonb_build_object('ok', true, 'storeName', private.store_display_name(found.found_store));
end;
$$;

revoke all on function public.unsubscribe_email(text) from public;
grant execute on function public.unsubscribe_email(text) to anon, authenticated;

create or replace function private.marketing_mail_allowed(target_store uuid, address text, event_name text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.marketing_send_allowed(target_store, 'email', address, 'marketing')
    and not exists (
      select 1 from public.customers as customer
      where customer.store_id = target_store
        and lower(btrim(customer.email)) = lower(btrim(address))
        and customer.email_consent_status = 'unsubscribed'
    )
    and (
      event_name in ('cart', 'checkout', 'paid', 'fulfilled')
      or exists (
        select 1 from public.customers as customer
        where customer.store_id = target_store
          and lower(btrim(customer.email)) = lower(btrim(address))
          and customer.email_consent_status = 'subscribed'
      )
    );
$$;

revoke all on function private.marketing_mail_allowed(uuid, text, text) from public, anon, authenticated;

comment on function private.marketing_mail_allowed(uuid, text, text) is
  'Order and cart follow-ups go to anyone who has not opted out. Every other marketing mail needs an explicit opt-in.';

create or replace function private.resend_deliver(
  target_store uuid,
  recipient text,
  subject text,
  html text,
  plain text,
  extra_headers jsonb default '{}'::jsonb,
  tags jsonb default '[]'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  api_key text;
  from_email text;
  from_name text;
  sender text;
  payload jsonb;
  response extensions.http_response;
  body jsonb;
begin
  if recipient !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    return jsonb_build_object('id', null, 'error', 'recipient');
  end if;
  if btrim(coalesce(subject, '')) = '' then
    return jsonb_build_object('id', null, 'error', 'subject');
  end if;
  select saved.resend_from_email, saved.resend_from_name
  into from_email, from_name
  from private.store_messaging as saved
  where saved.store_id = target_store;
  api_key := private.store_resend_key(target_store);
  if coalesce(api_key, '') = '' or coalesce(from_email, '') = '' then
    return jsonb_build_object('id', null, 'error', 'not_connected');
  end if;
  sender := case
    when btrim(coalesce(from_name, '')) = '' then from_email
    else replace(replace(replace(from_name, '<', ''), '>', ''), '"', '') || ' <' || from_email || '>'
  end;
  payload := jsonb_build_object(
    'from', sender,
    'to', jsonb_build_array(recipient),
    'subject', left(subject, 180),
    'html', left(coalesce(html, ''), 200000),
    'text', left(coalesce(plain, ''), 40000)
  );
  if extra_headers is not null and extra_headers <> '{}'::jsonb then
    payload := payload || jsonb_build_object('headers', extra_headers);
  end if;
  if tags is not null and jsonb_array_length(tags) > 0 then
    payload := payload || jsonb_build_object('tags', tags);
  end if;
  perform extensions.http_set_curlopt('CURLOPT_TIMEOUT', '15');
  response := extensions.http((
    'POST',
    'https://api.resend.com/emails',
    array[
      extensions.http_header('Authorization', 'Bearer ' || api_key),
      extensions.http_header('User-Agent', 'Storely')
    ],
    'application/json',
    payload::text
  )::extensions.http_request);
  begin
    body := response.content::jsonb;
  exception
    when others then
      body := null;
  end;
  if response.status between 200 and 299 and coalesce(body->>'id', '') <> '' then
    return jsonb_build_object('id', body->>'id', 'error', null);
  end if;
  return jsonb_build_object('id', null, 'error', left(coalesce(body->>'message', body->>'name', 'HTTP ' || response.status::text), 300));
exception
  when others then
    return jsonb_build_object('id', null, 'error', left(sqlerrm, 300));
end;
$$;

revoke all on function private.resend_deliver(uuid, text, text, text, text, jsonb, jsonb) from public, anon, authenticated;

create or replace function private.resend_send(
  target_store uuid,
  recipient text,
  subject text,
  html text,
  plain text
)
returns boolean
language sql
security definer
set search_path = ''
as $$
  select (private.resend_deliver(target_store, recipient, subject, html, plain)->>'id') is not null;
$$;

revoke all on function private.resend_send(uuid, text, text, text, text) from public, anon, authenticated;

create or replace function private.fill_mail_tokens(raw text, context jsonb)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  result text := coalesce(raw, '');
  store_url text := coalesce(context->>'storeUrl', '');
begin
  result := replace(result, '{first_name}', split_part(btrim(coalesce(context->>'name', '')), ' ', 1));
  result := replace(result, '{full_name}', coalesce(context->>'name', ''));
  result := replace(result, '{email}', coalesce(context->>'email', ''));
  result := replace(result, '{store_name}', coalesce(context->>'storeName', ''));
  result := replace(result, '{store_url}', store_url);
  result := replace(result, '{checkout_url}', coalesce(context->>'checkoutUrl', ''));
  result := replace(result, '{account_url}', case when store_url = '' then '' else store_url || '/account' end);
  result := replace(result, '{cart_items}', coalesce(context->>'items', ''));
  result := replace(result, '{cart_total}', coalesce(context->>'total', ''));
  result := replace(result, '{unsubscribe_url}', coalesce(context->>'unsubscribeUrl', ''));
  result := replace(result, '{logo_url}', coalesce(context->>'logoUrl', ''));
  return result;
end;
$$;

revoke all on function private.fill_mail_tokens(text, jsonb) from public, anon, authenticated;

create or replace function private.fill_mail_html(raw text, context jsonb)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  result text := coalesce(raw, '');
  store_url text := coalesce(context->>'storeUrl', '');
begin
  if coalesce(context->>'logoUrl', '') = '' then
    result := regexp_replace(result, '<!--logo-->.*?<!--/logo-->', '', 'g');
  end if;
  result := replace(result, '{first_name}', private.mail_attr(split_part(btrim(coalesce(context->>'name', '')), ' ', 1)));
  result := replace(result, '{full_name}', private.mail_attr(coalesce(context->>'name', '')));
  result := replace(result, '{email}', private.mail_attr(coalesce(context->>'email', '')));
  result := replace(result, '{store_name}', private.mail_attr(coalesce(context->>'storeName', '')));
  result := replace(result, '{store_url}', private.mail_attr(store_url));
  result := replace(result, '{checkout_url}', private.mail_attr(coalesce(context->>'checkoutUrl', '')));
  result := replace(result, '{account_url}', private.mail_attr(case when store_url = '' then '' else store_url || '/account' end));
  result := replace(result, '{cart_items}', replace(private.mail_attr(coalesce(context->>'items', '')), E'\n', '<br>'));
  result := replace(result, '{cart_total}', private.mail_attr(coalesce(context->>'total', '')));
  result := replace(result, '{unsubscribe_url}', private.mail_attr(coalesce(context->>'unsubscribeUrl', '')));
  result := replace(result, '{logo_url}', private.mail_attr(coalesce(context->>'logoUrl', '')));
  return result;
end;
$$;

revoke all on function private.fill_mail_html(text, jsonb) from public, anon, authenticated;

create or replace function private.marketing_letter(target_store uuid, email_id text, step jsonb, context jsonb)
returns table (subject text, html text, plain text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  message jsonb;
  block jsonb;
  body text := '';
  html_body text := '';
  chosen_subject text;
  filled text;
  footer_html text;
  footer_text text;
begin
  select item into message
  from public.store_settings as settings
  cross join lateral jsonb_array_elements(coalesce(settings.marketing->'emails', '[]'::jsonb)) as item
  where settings.store_id = target_store and item->>'id' = coalesce(email_id, '')
  limit 1;
  chosen_subject := btrim(private.fill_mail_tokens(coalesce(message->>'subject', step->>'subject', ''), context));
  if chosen_subject = '' then
    return;
  end if;

  if message is not null and coalesce(message->>'html', '') like '%{unsubscribe_url}%' then
    subject := chosen_subject;
    html := private.fill_mail_html(message->>'html', context);
    plain := private.fill_mail_tokens(coalesce(message->>'text', ''), context);
    return next;
    return;
  end if;

  if message is not null then
    for block in select value from jsonb_array_elements(coalesce(message->'blocks', '[]'::jsonb)) as value loop
      if block->>'type' in ('heading', 'text') and btrim(coalesce(block->>'text', '')) <> '' then
        filled := private.fill_mail_tokens(block->>'text', context);
        body := body || case when body = '' then '' else E'\n\n' end || filled;
        html_body := html_body || '<p style="margin:0 0 12px;">' || replace(private.mail_escape(filled), E'\n', '<br>') || '</p>';
      elsif block->>'type' = 'button' and btrim(coalesce(block->>'label', '')) <> '' then
        filled := private.fill_mail_tokens(block->>'label', context);
        body := body || case when body = '' then '' else E'\n' end || filled || ' ' || private.fill_mail_tokens(coalesce(block->>'href', ''), context);
        html_body := html_body || '<p style="margin:16px 0;"><a href="' || private.mail_attr(private.fill_mail_tokens(coalesce(block->>'href', ''), context)) || '" style="color:#1a1a1a;">' || private.mail_escape(filled) || '</a></p>';
      end if;
    end loop;
  end if;
  if body = '' then
    body := private.fill_mail_tokens(coalesce(step->>'body', ''), context);
    html_body := '<p style="margin:0;">' || replace(private.mail_escape(body), E'\n', '<br>') || '</p>';
  end if;
  if btrim(body) = '' then
    return;
  end if;
  footer_text := E'\n\n—\nלהסרה מרשימת התפוצה: ' || coalesce(context->>'unsubscribeUrl', '');
  footer_html := '<p style="margin:24px 0 0;color:#8a8a8a;font-size:12px;">'
    || private.mail_escape(coalesce(context->>'storeName', ''))
    || ' · <a href="' || private.mail_attr(coalesce(context->>'unsubscribeUrl', '')) || '" style="color:#8a8a8a;">להסרה מרשימת התפוצה</a></p>';
  subject := chosen_subject;
  plain := body || footer_text;
  html := '<div dir="rtl" style="font-family:Arial,sans-serif;color:#1a1a1a;line-height:1.6;">' || html_body || footer_html || '</div>';
  return next;
end;
$$;

revoke all on function private.marketing_letter(uuid, text, jsonb, jsonb) from public, anon, authenticated;

create or replace function private.queue_flow_mail(
  target_store uuid,
  event_name text,
  flow_id text,
  step_key text,
  delay interval,
  recipient text,
  context jsonb,
  step jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  letter record;
  address text := lower(btrim(recipient));
begin
  select * into letter
  from private.marketing_letter(
    target_store,
    step->>'emailId',
    step,
    context || jsonb_build_object('unsubscribeUrl', private.unsubscribe_url(target_store, address))
  );
  if letter.subject is null then
    return;
  end if;
  insert into private.marketing_jobs (store_id, event, dedupe, recipient, subject, html, plain, send_at, flow_id, step_key)
  values (
    target_store,
    event_name,
    target_store::text || ':' || flow_id || ':' || step_key || ':' || address || ':' || coalesce(context->>'ref', ''),
    address,
    letter.subject,
    letter.html,
    letter.plain,
    now() + delay,
    flow_id,
    step_key
  )
  on conflict (dedupe) do nothing;
end;
$$;

revoke all on function private.queue_flow_mail(uuid, text, text, text, interval, text, jsonb, jsonb) from public, anon, authenticated;

create or replace function private.dispatch_marketing(target_store uuid, event_name text, context jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  flow jsonb;
  recipient text := lower(btrim(coalesce(context->>'email', '')));
  wanted text;
  store_name text;
  store_host text;
  logo text;
  ready jsonb;
begin
  if recipient !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    return;
  end if;
  if not exists (
    select 1 from private.store_messaging as saved
    where saved.store_id = target_store
      and saved.email_marketing
      and saved.resend_api_key <> ''
      and saved.resend_from_email <> ''
  ) then
    return;
  end if;
  if not private.marketing_mail_allowed(target_store, recipient, event_name) then
    return;
  end if;
  wanted := case event_name
    when 'paid' then 'הזמנה שולמה'
    when 'checkout' then 'התחיל תשלום ולא סיים'
    when 'cart' then 'הלקוח נטש עגלה'
    when 'fulfilled' then 'הזמנה סופקה'
    when 'subscribed' then 'לקוח נרשם לדיוור'
    when 'created' then 'לקוח חדש נוצר'
    else ''
  end;
  if wanted = '' then
    return;
  end if;
  select coalesce(settings.display_name, ''),
         coalesce((
           select domain.hostname from public.store_domains as domain
           where domain.store_id = target_store and domain.verified_at is not null
           order by domain.hostname = coalesce(context->>'host', '') desc, domain.kind = 'primary' desc
           limit 1
         ), ''),
         case when coalesce(settings.logo_url, '') ~ '^https://[^[:space:]<>"]+$' then settings.logo_url else '' end
  into store_name, store_host, logo
  from public.store_settings as settings
  where settings.store_id = target_store;
  ready := context || jsonb_build_object(
    'storeName', coalesce(store_name, ''),
    'storeUrl', case when coalesce(store_host, '') = '' then '' else 'https://' || store_host end,
    'logoUrl', coalesce(logo, '')
  );
  if coalesce(ready->>'checkoutUrl', '') = '' and coalesce(store_host, '') <> '' then
    ready := ready || jsonb_build_object('checkoutUrl', 'https://' || store_host || '/checkout');
  end if;
  for flow in
    select value
    from public.store_settings as settings
    cross join lateral jsonb_array_elements(coalesce(settings.marketing->'flows', '[]'::jsonb)) as value
    where settings.store_id = target_store
      and coalesce(value->>'on', 'false') = 'true'
      and value->>'trigger' = wanted
  loop
    perform private.walk_flow_steps(target_store, event_name, coalesce(flow->>'id', wanted), flow->'steps', interval '0', recipient, ready, '');
  end loop;
end;
$$;

revoke all on function private.dispatch_marketing(uuid, text, jsonb) from public, anon, authenticated;

create or replace function private.flush_marketing_mail()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  job private.marketing_jobs%rowtype;
  result jsonb;
  token text;
begin
  for job in
    select * from private.marketing_jobs as queued
    where queued.status = 'pending' and queued.send_at <= now()
    order by queued.send_at
    limit 25
    for update skip locked
  loop
    if not private.marketing_mail_allowed(job.store_id, job.recipient, job.event) then
      update private.marketing_jobs set status = 'cancelled', error = 'no_consent' where id = job.id;
      continue;
    end if;
    token := private.unsubscribe_token(job.store_id, job.recipient);
    result := private.resend_deliver(
      job.store_id,
      job.recipient,
      job.subject,
      job.html,
      job.plain,
      jsonb_build_object(
        'List-Unsubscribe', '<' || private.platform_url() || '/api/unsubscribe/' || token || '>',
        'List-Unsubscribe-Post', 'List-Unsubscribe=One-Click'
      ),
      jsonb_build_array(jsonb_build_object('name', 'storely_job', 'value', job.id::text))
    );
    update private.marketing_jobs
    set status = case when result->>'id' is not null then 'sent' else 'failed' end,
        resend_id = result->>'id',
        sent_at = case when result->>'id' is not null then now() else null end,
        error = coalesce(result->>'error', '')
    where id = job.id;
  end loop;
end;
$$;

revoke all on function private.flush_marketing_mail() from public, anon, authenticated;

create or replace function private.resend_call(target_store uuid, method text, path text, body jsonb)
returns table (status integer, content jsonb)
language plpgsql
security definer
set search_path = ''
as $$
declare
  api_key text := private.store_resend_key(target_store);
  response extensions.http_response;
begin
  if coalesce(api_key, '') = '' then
    status := 0;
    content := null;
    return next;
    return;
  end if;
  perform extensions.http_set_curlopt('CURLOPT_TIMEOUT', '12');
  response := extensions.http((
    method,
    'https://api.resend.com' || path,
    array[
      extensions.http_header('Authorization', 'Bearer ' || api_key),
      extensions.http_header('User-Agent', 'Storely')
    ],
    case when body is null then null else 'application/json' end,
    case when body is null then null else body::text end
  )::extensions.http_request);
  status := response.status;
  begin
    content := response.content::jsonb;
  exception
    when others then
      content := null;
  end;
  return next;
exception
  when others then
    status := 0;
    content := jsonb_build_object('message', left(sqlerrm, 200));
    return next;
end;
$$;

revoke all on function private.resend_call(uuid, text, text, jsonb) from public, anon, authenticated;

create or replace function private.sync_store_email(target_store uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  saved private.store_messaging%rowtype;
  state private.store_email_delivery%rowtype;
  reply record;
  match jsonb;
  wanted text;
  endpoint text := private.platform_url() || '/api/webhooks/resend/' || target_store::text;
  next_scope text := 'unknown';
  next_domain_id text := '';
  next_domain_status text := 'unknown';
  next_tracking boolean := false;
  next_webhook text;
  next_secret uuid;
  signing text;
  problem text := '';
begin
  insert into private.store_email_delivery (store_id) values (target_store) on conflict (store_id) do nothing;
  select * into state from private.store_email_delivery where store_id = target_store for update;
  select * into saved from private.store_messaging where store_id = target_store;
  next_webhook := state.webhook_id;
  next_secret := state.webhook_secret_id;
  wanted := lower(split_part(coalesce(saved.resend_from_email, ''), '@', 2));

  if saved.store_id is null or saved.resend_api_key = '' or wanted = '' then
    update private.store_email_delivery
    set key_scope = 'unknown', domain_id = '', domain_name = '', domain_status = 'unknown', tracking = false,
        last_error = '', checked_at = now()
    where store_id = target_store;
    return;
  end if;

  select * into reply from private.resend_call(target_store, 'GET', '/domains', null);
  if reply.status between 200 and 299 then
    next_scope := 'full';
    select item into match
    from jsonb_array_elements(coalesce(reply.content->'data', '[]'::jsonb)) as item
    where lower(item->>'name') = wanted
    limit 1;
    if match is null then
      problem := 'הדומיין ' || wanted || ' לא מופיע בחשבון ה-Resend. מוסיפים אותו ב-Resend ומאמתים את רשומות ה-DNS.';
    else
      next_domain_id := coalesce(match->>'id', '');
      next_domain_status := coalesce(match->>'status', 'unknown');
      if next_domain_status <> 'verified' then
        problem := 'הדומיין ' || wanted || ' עדיין לא מאומת ב-Resend. בודקים את רשומות ה-DNS שם.';
      end if;
    end if;
  elsif coalesce(reply.content->>'name', '') = 'restricted_api_key' then
    next_scope := 'sending';
    problem := 'המפתח מוגבל לשליחה בלבד. כדי לבדוק את הדומיין ולמדוד פתיחות והקלקות צריך מפתח Full access.';
  elsif reply.status in (401, 403) then
    next_scope := 'invalid';
    problem := 'Resend דחה את המפתח.';
  else
    problem := 'לא הצלחנו להגיע ל-Resend. נסו שוב בעוד דקה.';
  end if;

  if next_scope = 'full' and next_domain_id <> '' and next_domain_status = 'verified' then
    select * into reply from private.resend_call(
      target_store, 'PATCH', '/domains/' || next_domain_id,
      jsonb_build_object('open_tracking', true, 'click_tracking', true)
    );
    next_tracking := reply.status between 200 and 299;
  end if;

  if next_scope = 'full' and endpoint like 'https://%' then
    if next_webhook <> '' then
      select * into reply from private.resend_call(target_store, 'GET', '/webhooks/' || next_webhook, null);
      if not (reply.status between 200 and 299) or coalesce(reply.content->>'endpoint', endpoint) <> endpoint then
        next_webhook := '';
      else
        signing := reply.content->>'signing_secret';
      end if;
    end if;
    if next_webhook = '' then
      select * into reply from private.resend_call(
        target_store, 'POST', '/webhooks',
        jsonb_build_object(
          'endpoint', endpoint,
          'events', jsonb_build_array(
            'email.sent', 'email.delivered', 'email.opened', 'email.clicked',
            'email.bounced', 'email.complained', 'email.failed', 'email.suppressed'
          )
        )
      );
      if reply.status between 200 and 299 and coalesce(reply.content->>'id', '') <> '' then
        next_webhook := reply.content->>'id';
        signing := reply.content->>'signing_secret';
      elsif problem = '' then
        problem := 'לא הצלחנו לחבר את מדידת הפתיחות וההקלקות ב-Resend.';
      end if;
    end if;
    if coalesce(signing, '') like 'whsec_%' then
      if next_secret is not null and exists (select 1 from vault.secrets where id = next_secret) then
        perform vault.update_secret(next_secret, signing, 'resend-webhook:' || target_store::text, 'Resend webhook signing secret');
      else
        next_secret := vault.create_secret(signing, 'resend-webhook:' || target_store::text || ':' || gen_random_uuid()::text, 'Resend webhook signing secret');
      end if;
    end if;
  end if;

  update private.store_email_delivery
  set key_scope = next_scope,
      domain_id = next_domain_id,
      domain_name = wanted,
      domain_status = next_domain_status,
      tracking = next_tracking,
      webhook_id = coalesce(next_webhook, ''),
      webhook_secret_id = next_secret,
      last_error = problem,
      checked_at = now()
  where store_id = target_store;
end;
$$;

revoke all on function private.sync_store_email(uuid) from public, anon, authenticated;

create or replace function private.can_manage_email(target_store uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.can_write_marketing(target_store) or private.is_platform_operator('platform.stores.create');
$$;

revoke all on function private.can_manage_email(uuid) from public, anon, authenticated;

create or replace function public.store_email_status(target_store uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  saved private.store_messaging%rowtype;
  state private.store_email_delivery%rowtype;
begin
  if not (private.can_read_marketing(target_store) or private.is_platform_operator('platform.stores.read')) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  select * into saved from private.store_messaging where store_id = target_store;
  select * into state from private.store_email_delivery where store_id = target_store;
  return jsonb_build_object(
    'connected', coalesce(saved.resend_api_key, '') <> '' and coalesce(saved.resend_from_email, '') <> '',
    'marketing', coalesce(saved.email_marketing, false),
    'fromEmail', coalesce(saved.resend_from_email, ''),
    'fromName', coalesce(saved.resend_from_name, ''),
    'hint', case when coalesce(saved.resend_api_key, '') = '' then '' else right(saved.resend_api_key, 4) end,
    'keyScope', coalesce(state.key_scope, 'unknown'),
    'domain', coalesce(state.domain_name, ''),
    'domainStatus', coalesce(state.domain_status, 'unknown'),
    'tracking', coalesce(state.tracking, false),
    'webhook', coalesce(state.webhook_id, '') <> '' and state.webhook_secret_id is not null,
    'lastError', coalesce(state.last_error, ''),
    'checkedAt', state.checked_at
  );
end;
$$;

revoke all on function public.store_email_status(uuid) from public, anon;
grant execute on function public.store_email_status(uuid) to authenticated;

create or replace function public.connect_store_email(target_store uuid, api_key text, from_email text, from_name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean_key text := btrim(coalesce(api_key, ''));
  clean_email text := lower(btrim(coalesce(from_email, '')));
  clean_name text := left(btrim(replace(replace(coalesce(from_name, ''), '<', ''), '>', '')), 80);
  existing private.store_messaging%rowtype;
begin
  if not private.can_manage_email(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  select * into existing from private.store_messaging where store_id = target_store;
  if clean_key = '' then
    clean_key := coalesce(existing.resend_api_key, '');
  end if;
  if clean_key = '' then
    raise exception 'הדביקו את מפתח ה-API של Resend' using errcode = '22023';
  end if;
  if clean_key !~ '^re_[A-Za-z0-9_-]{20,200}$' then
    raise exception 'מפתח Resend לא תקין' using errcode = '22023';
  end if;
  if clean_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'כתובת השולח לא תקינה' using errcode = '22023';
  end if;

  insert into private.store_messaging as saved (
    store_id, resend_api_key, resend_from_email, resend_from_name, email_marketing, email_login,
    pulseem_user, pulseem_password, pulseem_from, sms_marketing, sms_login, updated_at
  )
  values (
    target_store, clean_key, clean_email, clean_name, true, coalesce(existing.email_login, false),
    coalesce(existing.pulseem_user, ''), coalesce(existing.pulseem_password, ''), coalesce(existing.pulseem_from, ''),
    coalesce(existing.sms_marketing, false), coalesce(existing.sms_login, false), now()
  )
  on conflict (store_id) do update
  set resend_api_key = excluded.resend_api_key,
      resend_from_email = excluded.resend_from_email,
      resend_from_name = excluded.resend_from_name,
      email_marketing = true,
      updated_at = now();

  perform private.sync_store_email(target_store);
  return public.store_email_status(target_store);
end;
$$;

revoke all on function public.connect_store_email(uuid, text, text, text) from public, anon;
grant execute on function public.connect_store_email(uuid, text, text, text) to authenticated;

create or replace function public.refresh_store_email(target_store uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not private.can_manage_email(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  perform private.sync_store_email(target_store);
  return public.store_email_status(target_store);
end;
$$;

revoke all on function public.refresh_store_email(uuid) from public, anon;
grant execute on function public.refresh_store_email(uuid) to authenticated;

create or replace function public.disconnect_store_email(target_store uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  state private.store_email_delivery%rowtype;
begin
  if not private.can_manage_email(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  select * into state from private.store_email_delivery where store_id = target_store;
  if coalesce(state.webhook_id, '') <> '' then
    perform private.resend_call(target_store, 'DELETE', '/webhooks/' || state.webhook_id, null);
  end if;
  delete from private.store_email_delivery where store_id = target_store;
  update private.store_messaging
  set resend_api_key = '',
      resend_from_email = '',
      resend_from_name = '',
      email_marketing = false,
      email_login = false,
      updated_at = now()
  where store_id = target_store;
  update private.marketing_jobs
  set status = 'cancelled', error = 'disconnected'
  where store_id = target_store and status = 'pending';
  return public.store_email_status(target_store);
end;
$$;

revoke all on function public.disconnect_store_email(uuid) from public, anon;
grant execute on function public.disconnect_store_email(uuid) to authenticated;

create or replace function public.record_resend_event(
  target_store uuid,
  message_id text,
  message_timestamp text,
  message_signature text,
  payload text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  secret text;
  expected text;
  part text;
  valid boolean := false;
  body jsonb;
  kind text;
  email_id text;
  happened timestamptz;
  inserted_id bigint;
  address text;
begin
  if coalesce(message_id, '') !~ '^[A-Za-z0-9_-]{1,120}$'
     or coalesce(message_timestamp, '') !~ '^[0-9]{9,11}$'
     or length(coalesce(payload, '')) not between 2 and 200000 then
    return jsonb_build_object('ok', false, 'reason', 'invalid');
  end if;
  if abs(extract(epoch from now()) - message_timestamp::bigint) > 300 then
    return jsonb_build_object('ok', false, 'reason', 'stale');
  end if;
  select vaulted.decrypted_secret into secret
  from private.store_email_delivery as state
  join vault.decrypted_secrets as vaulted on vaulted.id = state.webhook_secret_id
  where state.store_id = target_store;
  if secret is null then
    return jsonb_build_object('ok', false, 'reason', 'unknown');
  end if;
  expected := encode(extensions.hmac(
    convert_to(message_id || '.' || message_timestamp || '.' || payload, 'UTF8'),
    decode(regexp_replace(secret, '^whsec_', ''), 'base64'),
    'sha256'
  ), 'base64');
  foreach part in array regexp_split_to_array(btrim(coalesce(message_signature, '')), '[[:space:]]+') loop
    if split_part(part, ',', 1) = 'v1' and split_part(part, ',', 2) = expected then
      valid := true;
    end if;
  end loop;
  if not valid then
    return jsonb_build_object('ok', false, 'reason', 'signature');
  end if;

  body := payload::jsonb;
  kind := coalesce(body->>'type', '');
  email_id := coalesce(body->'data'->>'email_id', '');
  begin
    happened := coalesce((body->>'created_at')::timestamptz, now());
  exception
    when others then
      happened := now();
  end;
  insert into private.marketing_mail_events (store_id, svix_id, resend_id, kind, link, occurred_at)
  values (
    target_store, message_id, email_id, left(kind, 60),
    left(coalesce(body->'data'->'click'->>'link', ''), 1000), happened
  )
  on conflict (store_id, svix_id) do nothing
  returning id into inserted_id;
  if inserted_id is null or email_id = '' then
    return jsonb_build_object('ok', true);
  end if;

  update private.marketing_jobs as job
  set delivered_at = case when kind = 'email.delivered' then coalesce(job.delivered_at, happened) else job.delivered_at end,
      opened_at = case when kind = 'email.opened' then coalesce(job.opened_at, happened) else job.opened_at end,
      open_count = job.open_count + case when kind = 'email.opened' then 1 else 0 end,
      clicked_at = case when kind = 'email.clicked' then coalesce(job.clicked_at, happened) else job.clicked_at end,
      click_count = job.click_count + case when kind = 'email.clicked' then 1 else 0 end,
      bounced_at = case when kind = 'email.bounced' then coalesce(job.bounced_at, happened) else job.bounced_at end,
      complained_at = case when kind = 'email.complained' then coalesce(job.complained_at, happened) else job.complained_at end,
      status = case when kind in ('email.failed', 'email.suppressed') then 'failed' else job.status end,
      error = case when kind in ('email.failed', 'email.suppressed', 'email.bounced') then kind else job.error end
  where job.store_id = target_store and job.resend_id = email_id
  returning job.recipient into address;

  if address is not null and kind = 'email.bounced'
     and coalesce(body->'data'->'bounce'->>'type', 'Permanent') <> 'Transient' then
    insert into public.marketing_suppressions (store_id, channel, address, reason, source)
    values (target_store, 'email', address, 'bounce', 'resend')
    on conflict (store_id, channel, address) do nothing;
  elsif address is not null and kind = 'email.complained' then
    update public.customers as customer
    set email_consent_status = 'unsubscribed',
        email_consent_source = 'spam_complaint',
        email_consent_at = now()
    where customer.store_id = target_store
      and lower(btrim(customer.email)) = address
      and customer.email_consent_status <> 'unsubscribed';
    insert into public.marketing_suppressions (store_id, channel, address, reason, source)
    values (target_store, 'email', address, 'complaint', 'resend')
    on conflict (store_id, channel, address) do update set reason = 'complaint';
  end if;
  return jsonb_build_object('ok', true);
exception
  when invalid_text_representation then
    return jsonb_build_object('ok', false, 'reason', 'invalid');
end;
$$;

revoke all on function public.record_resend_event(uuid, text, text, text, text) from public;
grant execute on function public.record_resend_event(uuid, text, text, text, text) to anon, authenticated;

create or replace function private.attribute_marketing_order(target_store uuid, target_order uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  order_total numeric;
  address text;
  touched private.marketing_jobs%rowtype;
  touch_kind text := 'click';
begin
  if exists (select 1 from private.marketing_attributions where order_id = target_order) then
    return;
  end if;
  select sale.total, lower(btrim(coalesce(customer.email, '')))
  into order_total, address
  from public.orders as sale
  left join public.customers as customer on customer.store_id = sale.store_id and customer.id = sale.customer_id
  where sale.store_id = target_store and sale.id = target_order;
  if coalesce(address, '') = '' then
    return;
  end if;
  select * into touched
  from private.marketing_jobs as job
  where job.store_id = target_store
    and job.recipient = address
    and job.clicked_at >= now() - interval '5 days'
  order by job.clicked_at desc
  limit 1;
  if touched.id is null then
    touch_kind := 'open';
    select * into touched
    from private.marketing_jobs as job
    where job.store_id = target_store
      and job.recipient = address
      and job.opened_at >= now() - interval '1 day'
    order by job.opened_at desc
    limit 1;
  end if;
  if touched.id is null then
    return;
  end if;
  insert into private.marketing_attributions (order_id, store_id, job_id, flow_id, step_key, campaign_id, touch, revenue)
  values (target_order, target_store, touched.id, touched.flow_id, touched.step_key, touched.campaign_id, touch_kind, coalesce(order_total, 0))
  on conflict (order_id) do nothing;
end;
$$;

revoke all on function private.attribute_marketing_order(uuid, uuid) from public, anon, authenticated;

create or replace function private.after_paid_attribution()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.status = 'paid' and new.order_id is not null then
    perform private.attribute_marketing_order(new.store_id, new.order_id);
  end if;
  return new;
exception
  when others then
    return new;
end;
$$;

revoke all on function private.after_paid_attribution() from public, anon, authenticated;

drop trigger if exists payments_attribute_marketing on public.payments;
create trigger payments_attribute_marketing
after insert or update of status on public.payments
for each row execute function private.after_paid_attribution();

create or replace function public.store_mail_stats(target_store uuid, period_days integer default 30)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  window_days integer := greatest(1, least(coalesce(period_days, 30), 365));
  since timestamptz := now() - make_interval(days => window_days);
  flows jsonb;
  totals jsonb;
begin
  if not private.can_read_marketing(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;

  with sent as (
    select job.flow_id, job.step_key, job.delivered_at, job.opened_at, job.clicked_at, job.bounced_at, job.complained_at, job.unsubscribed_at
    from private.marketing_jobs as job
    where job.store_id = target_store and job.status = 'sent' and job.sent_at >= since and job.flow_id <> ''
  ),
  money as (
    select attribution.flow_id, attribution.step_key, count(*) as orders, sum(attribution.revenue) as revenue
    from private.marketing_attributions as attribution
    where attribution.store_id = target_store and attribution.attributed_at >= since and attribution.flow_id <> ''
    group by attribution.flow_id, attribution.step_key
  ),
  waiting as (
    select job.flow_id, count(*) as pending
    from private.marketing_jobs as job
    where job.store_id = target_store and job.status = 'pending' and job.flow_id <> ''
    group by job.flow_id
  ),
  steps as (
    select coalesce(sent.flow_id, money.flow_id) as flow_id,
           coalesce(sent.step_key, money.step_key) as step_key,
           coalesce(sent.sent, 0) as sent,
           coalesce(sent.delivered, 0) as delivered,
           coalesce(sent.opened, 0) as opened,
           coalesce(sent.clicked, 0) as clicked,
           coalesce(sent.bounced, 0) as bounced,
           coalesce(sent.complained, 0) as complained,
           coalesce(sent.unsubscribed, 0) as unsubscribed,
           coalesce(money.orders, 0) as orders,
           coalesce(money.revenue, 0) as revenue
    from (
      select flow_id, step_key, count(*) as sent, count(delivered_at) as delivered, count(opened_at) as opened,
             count(clicked_at) as clicked, count(bounced_at) as bounced, count(complained_at) as complained,
             count(unsubscribed_at) as unsubscribed
      from sent
      group by flow_id, step_key
    ) as sent
    full join money on money.flow_id = sent.flow_id and money.step_key = sent.step_key
  ),
  per_flow as (
    select steps.flow_id,
           sum(steps.sent) as sent, sum(steps.delivered) as delivered, sum(steps.opened) as opened,
           sum(steps.clicked) as clicked, sum(steps.bounced) as bounced, sum(steps.complained) as complained,
           sum(steps.unsubscribed) as unsubscribed, sum(steps.orders) as orders, sum(steps.revenue) as revenue,
           jsonb_agg(jsonb_build_object(
             'stepKey', steps.step_key, 'sent', steps.sent, 'opened', steps.opened, 'clicked', steps.clicked,
             'unsubscribed', steps.unsubscribed, 'orders', steps.orders, 'revenue', steps.revenue
           ) order by steps.step_key) as steps
    from steps
    group by steps.flow_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'flowId', per_flow.flow_id, 'sent', per_flow.sent, 'delivered', per_flow.delivered,
           'opened', per_flow.opened, 'clicked', per_flow.clicked, 'bounced', per_flow.bounced,
           'complained', per_flow.complained, 'unsubscribed', per_flow.unsubscribed,
           'orders', per_flow.orders, 'revenue', per_flow.revenue,
           'pending', coalesce(waiting.pending, 0), 'steps', per_flow.steps
         )), '[]'::jsonb),
         jsonb_build_object(
           'sent', coalesce(sum(per_flow.sent), 0), 'opened', coalesce(sum(per_flow.opened), 0),
           'clicked', coalesce(sum(per_flow.clicked), 0), 'orders', coalesce(sum(per_flow.orders), 0),
           'revenue', coalesce(sum(per_flow.revenue), 0)
         )
  into flows, totals
  from per_flow
  left join waiting on waiting.flow_id = per_flow.flow_id;

  return jsonb_build_object('days', window_days, 'flows', flows, 'totals', totals);
end;
$$;

revoke all on function public.store_mail_stats(uuid, integer) from public, anon;
grant execute on function public.store_mail_stats(uuid, integer) to authenticated;
