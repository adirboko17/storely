-- SMS through each store's own Pulseem account, campaigns that really send, and SMS measurement.
-- Pulseem has no webhooks: delivery comes from polling GetSMSReport, clicks from Storely short links.

-- Phone numbers

create or replace function private.il_mobile(raw text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  digits text := regexp_replace(coalesce(raw, ''), '[^0-9]', '', 'g');
begin
  if digits like '00972%' then
    digits := substr(digits, 3);
  end if;
  if digits ~ '^9725[0-9]{8}$' then
    return digits;
  end if;
  if digits ~ '^05[0-9]{8}$' then
    return '972' || substr(digits, 2);
  end if;
  if digits ~ '^5[0-9]{8}$' then
    return '972' || digits;
  end if;
  return '';
end;
$$;

revoke all on function private.il_mobile(text) from public, anon, authenticated;

comment on function private.il_mobile(text) is
  'Israeli mobile number as 9725XXXXXXXX, or empty when the number is not a mobile.';

create index if not exists customers_mobile_idx
  on public.customers (store_id, private.il_mobile(phone))
  where btrim(coalesce(phone, '')) <> '';

-- Pulseem connection

create table if not exists private.store_sms_delivery (
  store_id uuid primary key references public.stores (id) on delete cascade,
  api_key_secret uuid,
  key_hint text not null default '',
  sender text not null default '',
  key_status text not null default 'unknown',
  credits integer,
  last_error text not null default '',
  checked_at timestamptz,
  updated_at timestamptz not null default now(),
  constraint store_sms_delivery_key_status_check check (key_status in ('unknown', 'ok', 'invalid'))
);

alter table private.store_sms_delivery enable row level security;
alter table private.store_sms_delivery force row level security;
revoke all on table private.store_sms_delivery from public, anon, authenticated;

create or replace function private.drop_sms_delivery_secret()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if old.api_key_secret is not null then
    delete from vault.secrets where id = old.api_key_secret;
  end if;
  return old;
end;
$$;

revoke all on function private.drop_sms_delivery_secret() from public, anon, authenticated;

drop trigger if exists store_sms_delivery_drop_secret on private.store_sms_delivery;
create trigger store_sms_delivery_drop_secret
after delete on private.store_sms_delivery
for each row execute function private.drop_sms_delivery_secret();

create or replace function private.store_pulseem_key(target_store uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select secret.decrypted_secret
  from private.store_sms_delivery as state
  join vault.decrypted_secrets as secret on secret.id = state.api_key_secret
  where state.store_id = target_store;
$$;

revoke all on function private.store_pulseem_key(uuid) from public, anon, authenticated;

create or replace function private.sms_connected(target_store uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from private.store_sms_delivery as state
    where state.store_id = target_store
      and state.api_key_secret is not null
      and state.sender <> ''
      and state.key_status <> 'invalid'
  );
$$;

revoke all on function private.sms_connected(uuid) from public, anon, authenticated;

create or replace function private.pulseem_call(target_store uuid, path text, body jsonb)
returns table (status integer, content jsonb)
language plpgsql
security definer
set search_path = ''
as $$
declare
  api_key text := private.store_pulseem_key(target_store);
  response extensions.http_response;
begin
  if coalesce(api_key, '') = '' then
    status := 0;
    content := null;
    return next;
    return;
  end if;
  perform extensions.http_set_curlopt('CURLOPT_TIMEOUT', '20');
  response := extensions.http((
    'POST',
    'https://api.pulseem.com' || path,
    array[
      extensions.http_header('APIKEY', api_key),
      extensions.http_header('Accept', 'application/json'),
      extensions.http_header('User-Agent', 'Storely')
    ],
    'application/json',
    coalesce(body, '{}'::jsonb)::text
  )::extensions.http_request);
  status := response.status;
  begin
    content := response.content::jsonb;
  exception
    when others then
      content := jsonb_build_object('error', left(coalesce(response.content, ''), 200));
  end;
  return next;
exception
  when others then
    status := 0;
    content := jsonb_build_object('error', left(sqlerrm, 200));
    return next;
end;
$$;

revoke all on function private.pulseem_call(uuid, text, jsonb) from public, anon, authenticated;

create or replace function private.pulseem_error(reply_status integer, reply jsonb)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when reply_status = 200
      and coalesce(lower(reply->>'status'), '') not in ('error', 'failed', 'fail')
      and coalesce(nullif(reply->>'error', ''), nullif(reply->>'errorMessage', '')) is null
      then ''
    when reply_status = 0 and coalesce(reply->>'error', '') = '' then 'not_connected'
    else left(coalesce(nullif(reply->>'error', ''), nullif(reply->>'errorMessage', ''), 'HTTP ' || reply_status::text), 300)
  end;
$$;

revoke all on function private.pulseem_error(integer, jsonb) from public, anon, authenticated;

create or replace function private.sync_store_sms(target_store uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  reply record;
  problem text;
  balance integer;
begin
  select * into reply
  from private.pulseem_call(target_store, '/api/v1/AccountsApi/GetCreditBalance', jsonb_build_object('isSMSIncludeVoice', false));
  problem := private.pulseem_error(reply.status, reply.content);
  begin
    balance := floor(coalesce(nullif(reply.content->>'smsCredits', ''), '0')::numeric)::integer
      + floor(coalesce(nullif(reply.content->>'directSmsCredits', ''), '0')::numeric)::integer;
  exception
    when others then
      balance := null;
  end;
  update private.store_sms_delivery
  set key_status = case
        when problem = '' then 'ok'
        when reply.status = 401 or problem ilike '%api%key%' then 'invalid'
        else key_status
      end,
      credits = case when problem = '' then balance else credits end,
      last_error = case
        when problem = '' and coalesce(balance, 0) <= 0 then 'אין יתרת SMS בחשבון Pulseem. צריך לטעון יתרה כדי לשלוח.'
        when problem = '' then ''
        when reply.status = 401 or problem ilike '%api%key%' then 'Pulseem דחה את מפתח ה-API. בדקו שהעתקתם את המפתח המלא.'
        when reply.status = 0 then 'לא הצלחנו להתחבר ל-Pulseem. נסו שוב בעוד רגע.'
        else 'Pulseem החזיר שגיאה: ' || problem
      end,
      checked_at = now(),
      updated_at = now()
  where store_id = target_store;
end;
$$;

revoke all on function private.sync_store_sms(uuid) from public, anon, authenticated;

create or replace function public.store_sms_status(target_store uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  state private.store_sms_delivery%rowtype;
begin
  if not (private.can_read_marketing(target_store) or private.is_platform_operator('platform.stores.read')) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  select * into state from private.store_sms_delivery where store_id = target_store;
  return jsonb_build_object(
    'connected', state.api_key_secret is not null and coalesce(state.sender, '') <> '',
    'sender', coalesce(state.sender, ''),
    'hint', coalesce(state.key_hint, ''),
    'keyStatus', coalesce(state.key_status, 'unknown'),
    'credits', state.credits,
    'lastError', coalesce(state.last_error, ''),
    'checkedAt', state.checked_at
  );
end;
$$;

revoke all on function public.store_sms_status(uuid) from public, anon;
grant execute on function public.store_sms_status(uuid) to authenticated;

create or replace function public.connect_store_sms(target_store uuid, api_key text, sender text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean_key text := btrim(coalesce(api_key, ''));
  clean_sender text := regexp_replace(btrim(coalesce(sender, '')), '[[:space:]-]', '', 'g');
  state private.store_sms_delivery%rowtype;
  secret_name text := 'pulseem:' || target_store::text;
  secret_id uuid;
begin
  if not private.can_manage_email(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  select * into state from private.store_sms_delivery where store_id = target_store;
  if clean_key = '' and state.api_key_secret is null then
    raise exception 'הדביקו את מפתח ה-API של Pulseem' using errcode = '22023';
  end if;
  if clean_key <> '' and (length(clean_key) not between 10 and 400 or clean_key !~ '^[[:graph:]]+$') then
    raise exception 'מפתח ה-API של Pulseem לא תקין' using errcode = '22023';
  end if;
  if length(clean_sender) not between 3 and 11 or clean_sender !~ '^[A-Za-z0-9]+$' then
    raise exception 'שם השולח צריך להיות 3 עד 11 אותיות באנגלית או ספרות, למשל OliSafe או מספר טלפון' using errcode = '22023';
  end if;

  insert into private.store_sms_delivery (store_id) values (target_store) on conflict (store_id) do nothing;
  if clean_key <> '' then
    select secret.id into secret_id from vault.secrets as secret where secret.name = secret_name;
    if secret_id is null then
      secret_id := vault.create_secret(clean_key, secret_name, 'Pulseem API key');
    else
      perform vault.update_secret(secret_id, clean_key, secret_name, 'Pulseem API key');
    end if;
    update private.store_sms_delivery
    set api_key_secret = secret_id, key_hint = right(clean_key, 4), key_status = 'unknown'
    where store_id = target_store;
  end if;
  update private.store_sms_delivery
  set sender = clean_sender, updated_at = now()
  where store_id = target_store;

  perform private.sync_store_sms(target_store);
  return public.store_sms_status(target_store);
end;
$$;

revoke all on function public.connect_store_sms(uuid, text, text) from public, anon;
grant execute on function public.connect_store_sms(uuid, text, text) to authenticated;

create or replace function public.refresh_store_sms(target_store uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not private.can_manage_email(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  perform private.sync_store_sms(target_store);
  return public.store_sms_status(target_store);
end;
$$;

revoke all on function public.refresh_store_sms(uuid) from public, anon;
grant execute on function public.refresh_store_sms(uuid) to authenticated;

-- Jobs carry both channels. Links make SMS clicks and SMS unsubscribes measurable.

alter table private.marketing_jobs
  add column if not exists channel text not null default 'email',
  add column if not exists contact text not null default '',
  add column if not exists sms_send_id text not null default '',
  add column if not exists sms_status text not null default '',
  add column if not exists sms_checked_at timestamptz;

alter table private.marketing_jobs drop constraint if exists marketing_jobs_channel_check;
alter table private.marketing_jobs
  add constraint marketing_jobs_channel_check check (channel in ('email', 'sms'));

create index if not exists marketing_jobs_due_channel_idx
  on private.marketing_jobs (channel, send_at)
  where status = 'pending';

create index if not exists marketing_jobs_sms_send_idx
  on private.marketing_jobs (store_id, sms_send_id)
  where sms_send_id <> '';

create index if not exists marketing_jobs_campaign_stats_idx
  on private.marketing_jobs (store_id, campaign_id)
  where campaign_id is not null;

create or replace function public.disconnect_store_sms(target_store uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not private.can_manage_email(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  delete from private.store_sms_delivery where store_id = target_store;
  update private.marketing_jobs
  set status = 'cancelled', error = 'disconnected'
  where store_id = target_store and status = 'pending' and channel = 'sms';
  return public.store_sms_status(target_store);
end;
$$;

revoke all on function public.disconnect_store_sms(uuid) from public, anon;
grant execute on function public.disconnect_store_sms(uuid) to authenticated;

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
  where store_id = target_store and status = 'pending' and channel = 'email';
  return public.store_email_status(target_store);
end;
$$;

revoke all on function public.disconnect_store_email(uuid) from public, anon;
grant execute on function public.disconnect_store_email(uuid) to authenticated;

create table if not exists private.marketing_links (
  code text primary key,
  store_id uuid not null references public.stores (id) on delete cascade,
  job_id uuid references private.marketing_jobs (id) on delete cascade,
  kind text not null,
  target text not null default '',
  address text not null default '',
  clicks integer not null default 0,
  first_clicked_at timestamptz,
  created_at timestamptz not null default now(),
  constraint marketing_links_kind_check check (kind in ('click', 'unsubscribe')),
  constraint marketing_links_code_check check (code ~ '^[A-Za-z0-9]+$' and length(code) between 6 and 16)
);

create index if not exists marketing_links_job_idx on private.marketing_links (job_id);

alter table private.marketing_links enable row level security;
alter table private.marketing_links force row level security;
revoke all on table private.marketing_links from public, anon, authenticated;

create or replace function private.make_marketing_link(target_store uuid, target_job uuid, link_kind text, link_target text, link_address text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  alphabet constant text := 'abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  noise bytea;
  candidate text;
  saved text;
  attempt integer;
  position_index integer;
begin
  for attempt in 1..6 loop
    noise := extensions.gen_random_bytes(8);
    candidate := '';
    for position_index in 0..7 loop
      candidate := candidate || substr(alphabet, (get_byte(noise, position_index) % length(alphabet)) + 1, 1);
    end loop;
    insert into private.marketing_links (code, store_id, job_id, kind, target, address)
    values (candidate, target_store, target_job, link_kind, left(coalesce(link_target, ''), 2000), coalesce(link_address, ''))
    on conflict (code) do nothing
    returning code into saved;
    if saved is not null then
      return saved;
    end if;
  end loop;
  raise exception 'could not create a short link';
end;
$$;

revoke all on function private.make_marketing_link(uuid, uuid, text, text, text) from public, anon, authenticated;

create or replace function private.sms_with_links(target_store uuid, target_job uuid, address text, body text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  result text := coalesce(body, '');
  found_url text;
  clean_url text;
  code text;
begin
  for found_url in
    select distinct matched[1]
    from regexp_matches(coalesce(body, ''), '(https?://[^[:space:]]+)', 'g') as matched
    order by 1 desc
  loop
    clean_url := regexp_replace(found_url, '[.,!?:;)"''״]+$', '');
    if clean_url ~ '^https?://[^[:space:]]+\.[^[:space:]]+' then
      code := private.make_marketing_link(target_store, target_job, 'click', clean_url, address);
      result := replace(result, clean_url, private.platform_url() || '/r/' || code);
    end if;
  end loop;
  code := private.make_marketing_link(target_store, target_job, 'unsubscribe', '', address);
  return result || E'\n' || 'להסרה: ' || private.platform_url() || '/s/' || code;
end;
$$;

revoke all on function private.sms_with_links(uuid, uuid, text, text) from public, anon, authenticated;

-- SMS consent: every marketing SMS needs an explicit opt-in, and nothing goes out at night or on Shabbat.

create or replace function private.marketing_sms_allowed(target_store uuid, phone text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(phone, '') <> ''
    and private.marketing_send_allowed(target_store, 'sms', phone, 'marketing')
    and exists (
      select 1 from public.customers as customer
      where customer.store_id = target_store
        and btrim(coalesce(customer.phone, '')) <> ''
        and private.il_mobile(customer.phone) = phone
        and customer.sms_consent_status = 'subscribed'
    )
    and not exists (
      select 1 from public.customers as customer
      where customer.store_id = target_store
        and btrim(coalesce(customer.phone, '')) <> ''
        and private.il_mobile(customer.phone) = phone
        and customer.sms_consent_status = 'unsubscribed'
    );
$$;

revoke all on function private.marketing_sms_allowed(uuid, text) from public, anon, authenticated;

create or replace function private.sms_send_time(wanted timestamptz)
returns timestamptz
language plpgsql
stable
set search_path = ''
as $$
declare
  local_time timestamp := wanted at time zone 'Asia/Jerusalem';
  weekday integer := extract(dow from local_time)::integer;
begin
  if (weekday = 5 and local_time::time >= time '14:00') or (weekday = 6 and local_time::time < time '20:00') then
    return ((local_time::date + case when weekday = 5 then 1 else 0 end) + time '20:00') at time zone 'Asia/Jerusalem';
  end if;
  if local_time::time >= time '21:00' then
    return ((local_time::date + 1) + time '09:00') at time zone 'Asia/Jerusalem';
  end if;
  if local_time::time < time '09:00' then
    return (local_time::date + time '09:00') at time zone 'Asia/Jerusalem';
  end if;
  return wanted;
end;
$$;

revoke all on function private.sms_send_time(timestamptz) from public, anon, authenticated;

comment on function private.sms_send_time(timestamptz) is
  'Marketing SMS waits for 09:00-21:00 Israel time, and from Friday 14:00 until Saturday 20:00.';

create or replace function private.paid_since(target_store uuid, address text, since timestamptz)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(address, '') <> '' and exists (
    select 1
    from public.orders as sale
    join public.customers as customer on customer.store_id = sale.store_id and customer.id = sale.customer_id
    join public.payments as payment on payment.store_id = sale.store_id and payment.order_id = sale.id
    where sale.store_id = target_store
      and lower(btrim(customer.email)) = address
      and payment.status = 'paid'
      and sale.created_at >= since
  );
$$;

revoke all on function private.paid_since(uuid, text, timestamptz) from public, anon, authenticated;

create or replace function private.marketing_store_context(target_store uuid, preferred_host text default '')
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'storeName', coalesce(settings.display_name, ''),
    'storeUrl', case when host.hostname is null then '' else 'https://' || host.hostname end,
    'checkoutUrl', case when host.hostname is null then '' else 'https://' || host.hostname || '/checkout' end,
    'logoUrl', case when coalesce(settings.logo_url, '') ~ '^https://[^[:space:]<>"]+$' then settings.logo_url else '' end
  )
  from (select 1) as anchor
  left join public.store_settings as settings on settings.store_id = target_store
  left join lateral (
    select domain.hostname
    from public.store_domains as domain
    where domain.store_id = target_store and domain.verified_at is not null
    order by domain.hostname = coalesce(preferred_host, '') desc, domain.kind = 'primary' desc
    limit 1
  ) as host on true;
$$;

revoke all on function private.marketing_store_context(uuid, text) from public, anon, authenticated;

-- Automations: SMS steps and the SMS lane of a "both" step now queue real messages.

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
  address text := lower(btrim(coalesce(recipient, '')));
begin
  if address = '' then
    return;
  end if;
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
  insert into private.marketing_jobs (store_id, event, dedupe, recipient, subject, html, plain, send_at, flow_id, step_key, channel, contact)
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
    step_key,
    'email',
    address
  )
  on conflict (dedupe) do nothing;
end;
$$;

revoke all on function private.queue_flow_mail(uuid, text, text, text, interval, text, jsonb, jsonb) from public, anon, authenticated;

create or replace function private.store_sms_text(target_store uuid, sms_id text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select item->>'text'
  from public.store_settings as settings
  cross join lateral jsonb_array_elements(coalesce(settings.marketing->'sms', '[]'::jsonb)) as item
  where settings.store_id = target_store and item->>'id' = coalesce(sms_id, '')
  limit 1;
$$;

revoke all on function private.store_sms_text(uuid, text) from public, anon, authenticated;

create or replace function private.queue_flow_sms(
  target_store uuid,
  event_name text,
  flow_id text,
  step_key text,
  delay interval,
  phone text,
  context jsonb,
  step jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  body text;
begin
  if coalesce(phone, '') = '' then
    return;
  end if;
  body := btrim(private.fill_mail_tokens(coalesce(private.store_sms_text(target_store, step->>'smsId'), step->>'text', ''), context));
  if body = '' then
    return;
  end if;
  insert into private.marketing_jobs (store_id, event, dedupe, recipient, subject, html, plain, send_at, flow_id, step_key, channel, contact)
  values (
    target_store,
    event_name,
    'sms:' || target_store::text || ':' || flow_id || ':' || step_key || ':' || phone || ':' || coalesce(context->>'ref', ''),
    phone,
    '',
    '',
    left(body, 600),
    private.sms_send_time(now() + delay),
    flow_id,
    step_key,
    'sms',
    lower(btrim(coalesce(context->>'email', '')))
  )
  on conflict (dedupe) do nothing;
end;
$$;

revoke all on function private.queue_flow_sms(uuid, text, text, text, interval, text, jsonb, jsonb) from public, anon, authenticated;

create or replace function private.walk_flow_steps(
  target_store uuid,
  event_name text,
  flow_id text,
  steps jsonb,
  delay interval,
  recipient text,
  phone text,
  context jsonb,
  path text
)
returns interval
language plpgsql
security definer
set search_path = ''
as $$
declare
  step jsonb;
  index integer := 0;
  amount numeric;
  next_delay interval := delay;
  mail_delay interval;
  phone_delay interval;
begin
  for step in select value from jsonb_array_elements(coalesce(steps, '[]'::jsonb)) as value
  loop
    index := index + 1;
    if step->>'type' = 'wait' then
      amount := least(coalesce(nullif(step->>'value', '')::numeric, 0), 90);
      next_delay := next_delay + case step->>'unit'
        when 'דקות' then make_interval(mins => amount::integer)
        when 'ימים' then make_interval(days => amount::integer)
        else make_interval(hours => amount::integer)
      end;
    elsif step->>'type' = 'email' then
      perform private.queue_flow_mail(target_store, event_name, flow_id, path || index::text, next_delay, recipient, context, step);
    elsif step->>'type' = 'sms' then
      perform private.queue_flow_sms(target_store, event_name, flow_id, path || index::text, next_delay, phone, context, step);
    elsif step->>'type' = 'both' then
      mail_delay := private.walk_flow_steps(target_store, event_name, flow_id, step->'mail', next_delay, recipient, phone, context, path || index::text || 'm');
      phone_delay := private.walk_flow_steps(target_store, event_name, flow_id, step->'phone', next_delay, recipient, phone, context, path || index::text || 'p');
      next_delay := greatest(mail_delay, phone_delay);
    elsif step->>'type' = 'cond' then
      next_delay := private.walk_flow_steps(target_store, event_name, flow_id, step->'yes', next_delay, recipient, phone, context, path || index::text || 'y');
    elsif step->>'type' = 'ab' then
      next_delay := private.walk_flow_steps(target_store, event_name, flow_id, step->'a', next_delay, recipient, phone, context, path || index::text || 'a');
    elsif step->>'type' = 'end' then
      exit;
    end if;
  end loop;
  return next_delay;
end;
$$;

revoke all on function private.walk_flow_steps(uuid, text, text, jsonb, interval, text, text, jsonb, text) from public, anon, authenticated;

create or replace function private.dispatch_marketing(target_store uuid, event_name text, context jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  flow jsonb;
  recipient text := lower(btrim(coalesce(context->>'email', '')));
  mobile text;
  wanted text;
  email_ok boolean;
  sms_ok boolean;
  ready jsonb;
begin
  if recipient !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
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
  if wanted = '' or not exists (
    select 1
    from public.store_settings as settings
    cross join lateral jsonb_array_elements(coalesce(settings.marketing->'flows', '[]'::jsonb)) as value
    where settings.store_id = target_store
      and coalesce(value->>'on', 'false') = 'true'
      and value->>'trigger' = wanted
  ) then
    return;
  end if;

  email_ok := exists (
      select 1 from private.store_messaging as saved
      where saved.store_id = target_store
        and saved.email_marketing
        and saved.resend_api_key <> ''
        and saved.resend_from_email <> ''
    )
    and private.marketing_mail_allowed(target_store, recipient, event_name);
  mobile := private.il_mobile(coalesce(
    nullif(context->>'phone', ''),
    (
      select customer.phone from public.customers as customer
      where customer.store_id = target_store
        and lower(btrim(customer.email)) = recipient
        and private.il_mobile(customer.phone) <> ''
      order by customer.created_at desc
      limit 1
    )
  ));
  sms_ok := mobile <> '' and private.sms_connected(target_store) and private.marketing_sms_allowed(target_store, mobile);
  if not email_ok and not sms_ok then
    return;
  end if;

  ready := private.marketing_store_context(target_store, coalesce(context->>'host', '')) || context;
  for flow in
    select value
    from public.store_settings as settings
    cross join lateral jsonb_array_elements(coalesce(settings.marketing->'flows', '[]'::jsonb)) as value
    where settings.store_id = target_store
      and coalesce(value->>'on', 'false') = 'true'
      and value->>'trigger' = wanted
  loop
    perform private.walk_flow_steps(
      target_store, event_name, coalesce(flow->>'id', wanted), flow->'steps', interval '0',
      case when email_ok then recipient else '' end,
      case when sms_ok then mobile else '' end,
      ready, ''
    );
  end loop;
end;
$$;

revoke all on function private.dispatch_marketing(uuid, text, jsonb) from public, anon, authenticated;

drop function if exists private.walk_flow_steps(uuid, text, text, jsonb, interval, text, jsonb, text);

-- Sending

create or replace function private.flush_marketing_mail()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  inline boolean := coalesce(current_setting('request.jwt.claims', true), '') <> '';
  batch_size integer := case when inline then 20 else 100 end;
  batch_limit integer := case when inline then 1 else 6 end;
  batches integer := 0;
  store_row record;
  job private.marketing_jobs%rowtype;
  api_key text;
  from_email text;
  from_name text;
  sender text;
  payload jsonb;
  ids uuid[];
  token text;
  response extensions.http_response;
  body jsonb;
  item integer;
begin
  for store_row in
    select distinct queued.store_id
    from private.marketing_jobs as queued
    where queued.status = 'pending' and queued.channel = 'email' and queued.send_at <= now()
      and (not inline or queued.campaign_id is null)
  loop
    exit when batches >= batch_limit;
    select saved.resend_from_email, saved.resend_from_name into from_email, from_name
    from private.store_messaging as saved where saved.store_id = store_row.store_id;
    api_key := private.store_resend_key(store_row.store_id);
    if coalesce(api_key, '') = '' or coalesce(from_email, '') = '' then
      update private.marketing_jobs
      set status = 'failed', error = 'not_connected'
      where store_id = store_row.store_id and status = 'pending' and channel = 'email' and send_at <= now();
      continue;
    end if;
    sender := case
      when btrim(coalesce(from_name, '')) = '' then from_email
      else replace(replace(replace(from_name, '<', ''), '>', ''), '"', '') || ' <' || from_email || '>'
    end;

    loop
      exit when batches >= batch_limit;
      payload := '[]'::jsonb;
      ids := '{}';
      for job in
        select * from private.marketing_jobs as queued
        where queued.store_id = store_row.store_id
          and queued.status = 'pending' and queued.channel = 'email' and queued.send_at <= now()
          and (not inline or queued.campaign_id is null)
        order by queued.send_at
        limit batch_size
        for update skip locked
      loop
        if job.recipient !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' or btrim(job.subject) = '' then
          update private.marketing_jobs set status = 'failed', error = 'invalid' where id = job.id;
          continue;
        end if;
        if not private.marketing_mail_allowed(job.store_id, job.recipient, job.event) then
          update private.marketing_jobs set status = 'cancelled', error = 'no_consent' where id = job.id;
          continue;
        end if;
        token := private.unsubscribe_token(job.store_id, job.recipient);
        payload := payload || jsonb_build_array(jsonb_build_object(
          'from', sender,
          'to', jsonb_build_array(job.recipient),
          'subject', left(job.subject, 180),
          'html', left(coalesce(job.html, ''), 200000),
          'text', left(coalesce(job.plain, ''), 40000),
          'headers', jsonb_build_object(
            'List-Unsubscribe', '<' || private.platform_url() || '/api/unsubscribe/' || token || '>',
            'List-Unsubscribe-Post', 'List-Unsubscribe=One-Click'
          ),
          'tags', jsonb_build_array(jsonb_build_object('name', 'storely_job', 'value', job.id::text))
        ));
        ids := ids || job.id;
      end loop;
      exit when coalesce(array_length(ids, 1), 0) = 0;

      begin
        perform extensions.http_set_curlopt('CURLOPT_TIMEOUT', '30');
        response := extensions.http((
          'POST',
          'https://api.resend.com/emails/batch',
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
      exception
        when others then
          response := null;
          body := jsonb_build_object('message', left(sqlerrm, 200));
      end;

      if response.status between 200 and 299 and jsonb_typeof(body->'data') = 'array' then
        for item in 1..array_length(ids, 1) loop
          update private.marketing_jobs
          set status = case when coalesce(body->'data'->(item - 1)->>'id', '') <> '' then 'sent' else 'failed' end,
              resend_id = nullif(body->'data'->(item - 1)->>'id', ''),
              sent_at = case when coalesce(body->'data'->(item - 1)->>'id', '') <> '' then now() else null end,
              error = case when coalesce(body->'data'->(item - 1)->>'id', '') <> '' then '' else 'no_id' end
          where id = ids[item];
        end loop;
      else
        update private.marketing_jobs
        set status = 'failed',
            error = left(coalesce(body->>'message', body->>'name', 'HTTP ' || coalesce(response.status, 0)::text), 300)
        where id = any(ids);
      end if;
      batches := batches + 1;
      exit when array_length(ids, 1) < batch_size;
    end loop;
  end loop;
end;
$$;

revoke all on function private.flush_marketing_mail() from public, anon, authenticated;

create or replace function private.pulseem_send(target_store uuid, send_id text, numbers text[], texts text[], refs text[])
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  from_number text;
  reply record;
  problem text;
begin
  select state.sender into from_number from private.store_sms_delivery as state where state.store_id = target_store;
  if coalesce(from_number, '') = '' then
    return jsonb_build_object('ok', false, 'error', 'not_connected');
  end if;
  select * into reply
  from private.pulseem_call(target_store, '/api/v1/SmsApi/SendSms', jsonb_build_object(
    'sendId', send_id,
    'smsSendData', jsonb_build_object(
      'fromNumber', from_number,
      'toNumberList', to_jsonb(numbers),
      'textList', to_jsonb(texts),
      'referenceList', to_jsonb(refs)
    )
  ));
  problem := private.pulseem_error(reply.status, reply.content);
  if problem = '' and coalesce(nullif(reply.content->>'successCount', ''), '1') = '0' then
    problem := 'Pulseem לא קיבל אף מספר';
  end if;
  return jsonb_build_object(
    'ok', problem = '',
    'error', nullif(problem, ''),
    'successCount', reply.content->'successCount',
    'failCount', reply.content->'failCount'
  );
end;
$$;

revoke all on function private.pulseem_send(uuid, text, text[], text[], text[]) from public, anon, authenticated;

create or replace function private.flush_marketing_sms()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  opens_at timestamptz := private.sms_send_time(now());
  batches integer := 0;
  store_row record;
  job private.marketing_jobs%rowtype;
  send_id text;
  numbers text[];
  texts text[];
  refs text[];
  ids uuid[];
  body text;
  result jsonb;
begin
  if opens_at > now() then
    update private.marketing_jobs
    set send_at = opens_at
    where status = 'pending' and channel = 'sms' and send_at <= now();
    return;
  end if;
  for store_row in
    select distinct queued.store_id
    from private.marketing_jobs as queued
    where queued.status = 'pending' and queued.channel = 'sms' and queued.send_at <= now()
  loop
    exit when batches >= 6;
    if not private.sms_connected(store_row.store_id) then
      update private.marketing_jobs
      set status = 'failed', error = 'not_connected'
      where store_id = store_row.store_id and status = 'pending' and channel = 'sms' and send_at <= now();
      continue;
    end if;
    loop
      exit when batches >= 6;
      numbers := '{}';
      texts := '{}';
      refs := '{}';
      ids := '{}';
      send_id := 'st' || left(replace(gen_random_uuid()::text, '-', ''), 18);
      for job in
        select * from private.marketing_jobs as queued
        where queued.store_id = store_row.store_id
          and queued.status = 'pending' and queued.channel = 'sms' and queued.send_at <= now()
        order by queued.send_at
        limit 100
        for update skip locked
      loop
        if not private.marketing_sms_allowed(job.store_id, job.recipient) then
          update private.marketing_jobs set status = 'cancelled', error = 'no_consent' where id = job.id;
          continue;
        end if;
        if job.event in ('cart', 'checkout') and private.paid_since(job.store_id, job.contact, job.created_at) then
          update private.marketing_jobs set status = 'cancelled', error = 'ordered' where id = job.id;
          continue;
        end if;
        body := private.sms_with_links(job.store_id, job.id, job.recipient, job.plain);
        update private.marketing_jobs set plain = body where id = job.id;
        numbers := numbers || job.recipient;
        texts := texts || body;
        refs := refs || job.id::text;
        ids := ids || job.id;
      end loop;
      exit when coalesce(array_length(ids, 1), 0) = 0;
      result := private.pulseem_send(store_row.store_id, send_id, numbers, texts, refs);
      update private.marketing_jobs
      set status = case when (result->>'ok')::boolean then 'sent' else 'failed' end,
          sent_at = case when (result->>'ok')::boolean then now() else null end,
          sms_send_id = send_id,
          error = coalesce(result->>'error', '')
      where id = any(ids);
      batches := batches + 1;
      exit when array_length(ids, 1) < 100;
    end loop;
  end loop;
end;
$$;

revoke all on function private.flush_marketing_sms() from public, anon, authenticated;

create or replace function private.poll_sms_reports()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  batch record;
  reply record;
  entry jsonb;
  phone text;
  state text;
begin
  for batch in
    select queued.store_id, queued.sms_send_id
    from private.marketing_jobs as queued
    where queued.channel = 'sms'
      and queued.status = 'sent'
      and queued.sms_send_id <> ''
      and queued.delivered_at is null
      and queued.bounced_at is null
      and queued.sent_at between now() - interval '3 days' and now() - interval '2 minutes'
      and (queued.sms_checked_at is null or queued.sms_checked_at < now() - interval '9 minutes')
    group by queued.store_id, queued.sms_send_id
    limit 12
  loop
    select * into reply
    from private.pulseem_call(batch.store_id, '/api/v1/SmsApi/GetSMSReport', jsonb_build_object(
      'sendId', batch.sms_send_id, 'isPagination', true, 'pageNo', 1, 'pageSize', 500
    ));
    if reply.status = 200 and jsonb_typeof(coalesce(reply.content->'items', reply.content->'Items')) = 'array' then
      for entry in select value from jsonb_array_elements(coalesce(reply.content->'items', reply.content->'Items')) as value loop
        phone := private.il_mobile(coalesce(entry->>'toNumber', entry->>'ToNumber', ''));
        state := lower(coalesce(entry->>'status', entry->>'Status', ''));
        continue when phone = '' or state = '';
        update private.marketing_jobs as job
        set delivered_at = case when state = 'delivered' then coalesce(job.delivered_at, now()) else job.delivered_at end,
            bounced_at = case when state in ('failed', 'takenbysender') then coalesce(job.bounced_at, now()) else job.bounced_at end,
            sms_status = left(state, 40),
            error = case
              when state in ('failed', 'takenbysender') then left('sms_' || state || coalesce(':' || nullif(coalesce(entry->>'errorCode', entry->>'ErrorCode'), ''), ''), 120)
              else job.error
            end
        where job.store_id = batch.store_id and job.sms_send_id = batch.sms_send_id and job.recipient = phone;
        if state = 'takenbysender' then
          insert into public.marketing_suppressions (store_id, channel, address, reason, source)
          values (batch.store_id, 'sms', phone, 'unsubscribe', 'pulseem')
          on conflict (store_id, channel, address) do nothing;
        end if;
      end loop;
    end if;
    update private.marketing_jobs
    set sms_checked_at = now()
    where store_id = batch.store_id and sms_send_id = batch.sms_send_id;
  end loop;
end;
$$;

revoke all on function private.poll_sms_reports() from public, anon, authenticated;

-- Short links for SMS: tracked clicks and the unsubscribe page

create or replace function public.follow_marketing_link(link_code text, counted boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  link private.marketing_links%rowtype;
begin
  if coalesce(link_code, '') !~ '^[A-Za-z0-9]+$' or length(link_code) not between 6 and 16 then
    return jsonb_build_object('ok', false);
  end if;
  select * into link from private.marketing_links where code = link_code;
  if not found then
    return jsonb_build_object('ok', false);
  end if;
  if link.kind <> 'click' or link.target !~ '^https?://' then
    return jsonb_build_object('ok', true, 'kind', link.kind);
  end if;
  if coalesce(counted, false) then
    update private.marketing_links
    set clicks = clicks + 1, first_clicked_at = coalesce(first_clicked_at, now())
    where code = link.code;
    update private.marketing_jobs as job
    set clicked_at = coalesce(job.clicked_at, now()), click_count = job.click_count + 1
    where job.id = link.job_id;
  end if;
  return jsonb_build_object('ok', true, 'kind', 'click', 'target', link.target);
end;
$$;

revoke all on function public.follow_marketing_link(text, boolean) from public;
grant execute on function public.follow_marketing_link(text, boolean) to anon, authenticated;

create or replace function private.masked_phone(phone text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when coalesce(phone, '') ~ '^9725[0-9]{8}$' then '•••-•••' || right(phone, 4)
    else ''
  end;
$$;

revoke all on function private.masked_phone(text) from public, anon, authenticated;

create or replace function public.sms_unsubscribe_status(link_code text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  link private.marketing_links%rowtype;
begin
  if coalesce(link_code, '') !~ '^[A-Za-z0-9]+$' or length(link_code) not between 6 and 16 then
    return jsonb_build_object('ok', false);
  end if;
  select * into link from private.marketing_links where code = link_code and kind = 'unsubscribe';
  if not found or link.address = '' then
    return jsonb_build_object('ok', false);
  end if;
  return jsonb_build_object(
    'ok', true,
    'storeName', private.store_display_name(link.store_id),
    'phone', private.masked_phone(link.address),
    'unsubscribed', not private.marketing_send_allowed(link.store_id, 'sms', link.address, 'marketing')
  );
end;
$$;

revoke all on function public.sms_unsubscribe_status(text) from public;
grant execute on function public.sms_unsubscribe_status(text) to anon, authenticated;

create or replace function public.unsubscribe_sms(link_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  link private.marketing_links%rowtype;
begin
  if coalesce(link_code, '') !~ '^[A-Za-z0-9]+$' or length(link_code) not between 6 and 16 then
    return jsonb_build_object('ok', false);
  end if;
  select * into link from private.marketing_links where code = link_code and kind = 'unsubscribe';
  if not found or link.address = '' then
    return jsonb_build_object('ok', false);
  end if;
  update public.customers as customer
  set sms_consent_status = 'unsubscribed',
      sms_consent_source = 'unsubscribe_link',
      sms_consent_at = now(),
      sms = false
  where customer.store_id = link.store_id
    and btrim(coalesce(customer.phone, '')) <> ''
    and private.il_mobile(customer.phone) = link.address
    and customer.sms_consent_status <> 'unsubscribed';
  insert into public.marketing_suppressions (store_id, channel, address, reason, source)
  values (link.store_id, 'sms', link.address, 'unsubscribe', 'sms_link')
  on conflict (store_id, channel, address) do update set reason = 'unsubscribe';
  update private.marketing_jobs
  set unsubscribed_at = coalesce(unsubscribed_at, now())
  where id = link.job_id;
  update private.marketing_jobs
  set status = 'cancelled', error = 'unsubscribed'
  where store_id = link.store_id and channel = 'sms' and recipient = link.address and status = 'pending';
  return jsonb_build_object('ok', true, 'storeName', private.store_display_name(link.store_id));
end;
$$;

revoke all on function public.unsubscribe_sms(text) from public;
grant execute on function public.unsubscribe_sms(text) to anon, authenticated;

-- Audiences know both channels. Sending needs consent, so "allowed" now means "will receive it".

create or replace function private.audience_members(target_store uuid, definition jsonb)
returns table (
  customer_id uuid,
  name text,
  email text,
  phone text,
  email_status text,
  sms_status text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  by_sms boolean := coalesce(definition->>'channel', '') = 'sms';
  audience_key text := coalesce(definition->>'key', 'subscribed');
  source text := coalesce(definition->>'source', '');
  lookback integer := case
    when coalesce(definition->>'lookbackDays', '') ~ '^[0-9]+$' then least((definition->>'lookbackDays')::bigint, 36500)::integer
    else 0
  end;
  min_orders integer := case
    when coalesce(definition->>'minOrders', '') ~ '^[0-9]+$' then least((definition->>'minOrders')::bigint, 100000)::integer
    else 0
  end;
  min_spent numeric := case
    when coalesce(definition->>'minSpent', '') ~ '^[0-9]+(\.[0-9]+)?$' then (definition->>'minSpent')::numeric
    else 0
  end;
  subscribed_only boolean := coalesce(definition->>'subscribedOnly', '') in ('true', 't', '1');
  quiz_answers jsonb := case
    when jsonb_typeof(definition->'answers') = 'array' then definition->'answers'
    else '[]'::jsonb
  end;
begin
  return query
  with chosen as (
    select
      customer.id as member_id,
      customer.name as member_name,
      lower(btrim(coalesce(customer.email, ''))) as email_address,
      private.il_mobile(customer.phone) as mobile,
      customer.email_consent_status as email_consent,
      customer.sms_consent_status as sms_consent,
      customer.subscribed as legacy_subscribed,
      customer.created_at as joined_at,
      (
        select count(*)
        from public.orders as placed
        where placed.store_id = customer.store_id
          and placed.customer_id = customer.id
      ) as order_count,
      (
        select coalesce(sum(placed.total), 0)
        from public.orders as placed
        where placed.store_id = customer.store_id
          and placed.customer_id = customer.id
      ) as spent
    from public.customers as customer
    where customer.store_id = target_store
      and case
        when by_sms then btrim(coalesce(customer.phone, '')) <> '' and private.il_mobile(customer.phone) <> ''
        else btrim(coalesce(customer.email, '')) <> ''
      end
  )
  select chosen.member_id, chosen.member_name, chosen.email_address, chosen.mobile, chosen.email_consent, chosen.sms_consent
  from chosen
  where case
    when source = 'quiz' then
      jsonb_array_length(quiz_answers) > 0
      and exists (
        select 1
        from public.store_quiz_responses as response
        where response.store_id = target_store
          and response.email = chosen.email_address
          and response.marketing_consent
          and exists (
            select 1
            from jsonb_array_elements(coalesce(response.answers, '[]'::jsonb)) as given
            where given->>'questionId' = quiz_answers->0->>'questionId'
              and exists (
                select 1
                from jsonb_array_elements(quiz_answers) as wanted
                where wanted->>'questionId' = given->>'questionId'
                  and wanted->>'choiceId' = given->>'choiceId'
              )
          )
          and not exists (
            select 1
            from jsonb_array_elements(coalesce(response.answers, '[]'::jsonb)) as given
            where exists (
              select 1
              from jsonb_array_elements(quiz_answers) as ruled
              where ruled->>'questionId' = given->>'questionId'
            )
            and not exists (
              select 1
              from jsonb_array_elements(quiz_answers) as wanted
              where wanted->>'questionId' = given->>'questionId'
                and wanted->>'choiceId' = given->>'choiceId'
            )
          )
      )
    when source = 'customers' then
      chosen.order_count >= min_orders
      and chosen.spent >= min_spent
      and (not subscribed_only or chosen.legacy_subscribed)
    when audience_key = 'all' then true
    when audience_key = 'fresh' then lookback = 0 or chosen.joined_at >= now() - make_interval(days => lookback)
    when audience_key = 'repeat' then chosen.order_count > 2
    when by_sms then chosen.sms_consent = 'subscribed'
    else chosen.email_consent = 'subscribed'
  end;
end;
$$;

revoke all on function private.audience_members(uuid, jsonb) from public, anon, authenticated;

create or replace function private.campaign_block_reason(target_store uuid, wanted_channel text, wanted_address text, consent_status text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when coalesce(wanted_address, '') = '' then 'no_address'
    when not private.marketing_send_allowed(target_store, wanted_channel, wanted_address, 'marketing') then coalesce((
      select blocked.reason
      from public.marketing_suppressions as blocked
      where blocked.store_id = target_store
        and blocked.channel = wanted_channel
        and blocked.address = wanted_address
      limit 1
    ), 'suppressed')
    when consent_status = 'unsubscribed' then 'unsubscribe'
    when coalesce(consent_status, '') <> 'subscribed' then 'no_consent'
    else ''
  end;
$$;

revoke all on function private.campaign_block_reason(uuid, text, text, text) from public, anon, authenticated;

create or replace function public.marketing_audience(target_store uuid, definition jsonb)
returns table (
  customer_id uuid,
  name text,
  email text,
  consent text,
  allowed boolean,
  reason text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  by_sms boolean := coalesce(definition->>'channel', '') = 'sms';
begin
  if not private.can_read_marketing(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  return query
  select
    member.customer_id,
    member.name,
    case when by_sms then member.phone else member.email end,
    case when by_sms then member.sms_status else member.email_status end,
    verdict.reason = '',
    case when verdict.reason = '' then 'allowed' else verdict.reason end
  from private.audience_members(target_store, definition) as member
  cross join lateral (
    select private.campaign_block_reason(
      target_store,
      case when by_sms then 'sms' else 'email' end,
      case when by_sms then member.phone else member.email end,
      case when by_sms then member.sms_status else member.email_status end
    ) as reason
  ) as verdict;
end;
$$;

revoke all on function public.marketing_audience(uuid, jsonb) from public, anon;
grant execute on function public.marketing_audience(uuid, jsonb) to authenticated;

create or replace function public.campaign_audience_summary(target_store uuid, definition jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  by_sms boolean := coalesce(definition->>'channel', '') = 'sms';
  result jsonb;
begin
  if not private.can_read_marketing(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  with verdicts as (
    select private.campaign_block_reason(
      target_store,
      case when by_sms then 'sms' else 'email' end,
      case when by_sms then member.phone else member.email end,
      case when by_sms then member.sms_status else member.email_status end
    ) as reason
    from private.audience_members(target_store, definition) as member
  )
  select jsonb_build_object(
    'total', count(*),
    'allowed', count(*) filter (where verdicts.reason = ''),
    'reasons', coalesce((
      select jsonb_object_agg(grouped.reason, grouped.amount)
      from (select inner_rows.reason, count(*) as amount from verdicts as inner_rows where inner_rows.reason <> '' group by inner_rows.reason) as grouped
    ), '{}'::jsonb)
  )
  into result
  from verdicts;
  return result;
end;
$$;

revoke all on function public.campaign_audience_summary(uuid, jsonb) from public, anon;
grant execute on function public.campaign_audience_summary(uuid, jsonb) to authenticated;

-- Campaigns

alter table public.marketing_campaigns
  add column if not exists channel text not null default 'email',
  add column if not exists sms_id text not null default '',
  add column if not exists queued_count integer not null default 0,
  add column if not exists last_error text not null default '';

alter table public.marketing_campaigns drop constraint if exists marketing_campaigns_channel_check;
alter table public.marketing_campaigns
  add constraint marketing_campaigns_channel_check check (channel in ('email', 'sms'));

create or replace function private.guard_campaign_status()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if coalesce(current_setting('storely.campaign_runner', true), '') = 'on' or pg_trigger_depth() > 1 then
    return new;
  end if;
  if tg_op = 'INSERT' then
    if new.status in ('scheduled', 'sending', 'sent') and not exists (
      select 1 from public.marketing_campaigns as saved
      where saved.id = new.id and saved.status = new.status
    ) then
      raise exception 'קמפיין חדש נשמר כטיוטה. שליחה ותזמון נעשים מכפתורי השליחה' using errcode = '42501';
    end if;
    return new;
  end if;
  if old.status in ('scheduled', 'sending', 'sent') then
    raise exception 'הקמפיין כבר מתוזמן או נשלח. כדי לשנות אותו מבטלים קודם את התזמון' using errcode = '42501';
  end if;
  if new.status in ('scheduled', 'sending', 'sent') then
    raise exception 'שליחה ותזמון נעשים מכפתורי השליחה' using errcode = '42501';
  end if;
  return new;
end;
$$;

revoke all on function private.guard_campaign_status() from public, anon, authenticated;

drop trigger if exists marketing_campaigns_guard_status on public.marketing_campaigns;
create trigger marketing_campaigns_guard_status
before insert or update on public.marketing_campaigns
for each row execute function private.guard_campaign_status();

create or replace function private.campaign_email_ref(target_store uuid, message uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select item->>'id'
  from public.store_settings as settings
  cross join lateral jsonb_array_elements(coalesce(settings.marketing->'emails', '[]'::jsonb)) as item
  where settings.store_id = target_store
    and message is not null
    and item->>'id' in (
      message::text,
      coalesce((select saved.legacy_key from public.marketing_messages as saved where saved.store_id = target_store and saved.id = message), '')
    )
  limit 1;
$$;

revoke all on function private.campaign_email_ref(uuid, uuid) from public, anon, authenticated;

create or replace function private.campaign_definition(target_store uuid, campaign public.marketing_campaigns)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select segment.definition
    from public.marketing_segments as segment
    where segment.store_id = target_store and segment.id = campaign.segment_id
  ), jsonb_build_object('key', 'subscribed')) || jsonb_build_object('channel', campaign.channel);
$$;

revoke all on function private.campaign_definition(uuid, public.marketing_campaigns) from public, anon, authenticated;

create or replace function private.campaign_problem(target_store uuid, campaign public.marketing_campaigns)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  email_ref text;
  letter record;
begin
  if campaign.channel = 'sms' then
    if not private.sms_connected(target_store) then
      return 'Pulseem עוד לא מחובר. מחברים אותו בשיווק ← אינטגרציות';
    end if;
    if btrim(coalesce(private.store_sms_text(target_store, campaign.sms_id), '')) = '' then
      return 'בחרו הודעת SMS עם טקסט';
    end if;
    return '';
  end if;
  if not exists (
    select 1 from private.store_messaging as saved
    where saved.store_id = target_store and saved.resend_api_key <> '' and saved.resend_from_email <> ''
  ) then
    return 'Resend עוד לא מחובר. מחברים אותו בשיווק ← אינטגרציות';
  end if;
  email_ref := private.campaign_email_ref(target_store, campaign.message_id);
  if email_ref is null then
    return 'בחרו מייל מהספרייה. אם המייל נמחק, בחרו מייל אחר';
  end if;
  select * into letter from private.marketing_letter(target_store, email_ref, '{}'::jsonb, private.marketing_store_context(target_store, ''));
  if letter.subject is null then
    return 'למייל חסר נושא או תוכן';
  end if;
  return '';
end;
$$;

revoke all on function private.campaign_problem(uuid, public.marketing_campaigns) from public, anon, authenticated;

create or replace function public.schedule_campaign(target_store uuid, target_campaign uuid, send_at timestamptz)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  campaign public.marketing_campaigns%rowtype;
  problem text;
  reach jsonb;
  chosen_time timestamptz := coalesce(send_at, now());
begin
  if not private.can_write_marketing(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  select * into campaign from public.marketing_campaigns
  where store_id = target_store and id = target_campaign
  for update;
  if not found then
    raise exception 'הקמפיין לא נמצא' using errcode = '22023';
  end if;
  if campaign.status not in ('draft', 'scheduled') then
    raise exception 'הקמפיין כבר נשלח' using errcode = '22023';
  end if;
  if chosen_time > now() + interval '366 days' then
    raise exception 'אפשר לתזמן עד שנה קדימה' using errcode = '22023';
  end if;
  problem := private.campaign_problem(target_store, campaign);
  if problem <> '' then
    raise exception '%', problem using errcode = '22023';
  end if;
  reach := public.campaign_audience_summary(target_store, private.campaign_definition(target_store, campaign));
  if coalesce((reach->>'allowed')::integer, 0) = 0 then
    raise exception 'אין בקהל הזה אף לקוח שאישר לקבל %', case when campaign.channel = 'sms' then 'SMS' else 'דיוור' end using errcode = '22023';
  end if;
  perform set_config('storely.campaign_runner', 'on', true);
  update public.marketing_campaigns
  set status = 'scheduled',
      scheduled_at = greatest(chosen_time, now()),
      last_error = '',
      provider = case when campaign.channel = 'sms' then 'pulseem' else 'resend' end,
      updated_at = now()
  where id = campaign.id;
  perform set_config('storely.campaign_runner', '', true);
  return jsonb_build_object('ok', true, 'scheduledAt', greatest(chosen_time, now()), 'recipients', (reach->>'allowed')::integer);
end;
$$;

revoke all on function public.schedule_campaign(uuid, uuid, timestamptz) from public, anon;
grant execute on function public.schedule_campaign(uuid, uuid, timestamptz) to authenticated;

create or replace function public.unschedule_campaign(target_store uuid, target_campaign uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not private.can_write_marketing(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  perform set_config('storely.campaign_runner', 'on', true);
  update public.marketing_campaigns
  set status = 'draft', scheduled_at = null, updated_at = now()
  where store_id = target_store and id = target_campaign and status = 'scheduled';
  if not found then
    perform set_config('storely.campaign_runner', '', true);
    raise exception 'הקמפיין כבר יצא לדרך ואי אפשר לבטל אותו' using errcode = '22023';
  end if;
  perform set_config('storely.campaign_runner', '', true);
  return jsonb_build_object('ok', true);
end;
$$;

revoke all on function public.unschedule_campaign(uuid, uuid) from public, anon;
grant execute on function public.unschedule_campaign(uuid, uuid) to authenticated;

create or replace function private.run_campaign(target_campaign uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  campaign public.marketing_campaigns%rowtype;
  problem text;
  base jsonb;
  email_ref text;
  sms_text text;
  member record;
  letter record;
  queued integer := 0;
  added integer;
  body text;
  sms_time timestamptz := private.sms_send_time(now());
begin
  select * into campaign from public.marketing_campaigns where id = target_campaign for update;
  if not found or campaign.status <> 'scheduled' then
    return;
  end if;
  perform set_config('storely.campaign_runner', 'on', true);
  update public.marketing_campaigns
  set status = 'sending',
      provider = case when campaign.channel = 'sms' then 'pulseem' else 'resend' end,
      started_at = now(),
      updated_at = now()
  where id = campaign.id;
  begin
    problem := private.campaign_problem(campaign.store_id, campaign);
    if problem <> '' then
      raise exception '%', problem;
    end if;
    base := private.marketing_store_context(campaign.store_id, '');
    if campaign.channel = 'email' then
      email_ref := private.campaign_email_ref(campaign.store_id, campaign.message_id);
    else
      sms_text := private.store_sms_text(campaign.store_id, campaign.sms_id);
    end if;
    for member in
      select * from private.audience_members(campaign.store_id, private.campaign_definition(campaign.store_id, campaign))
    loop
      if campaign.channel = 'email' then
        continue when private.campaign_block_reason(campaign.store_id, 'email', member.email, member.email_status) <> '';
        select * into letter from private.marketing_letter(
          campaign.store_id, email_ref, '{}'::jsonb,
          base || jsonb_build_object(
            'name', coalesce(member.name, ''),
            'email', member.email,
            'unsubscribeUrl', private.unsubscribe_url(campaign.store_id, member.email)
          )
        );
        continue when letter.subject is null;
        insert into private.marketing_jobs (store_id, event, dedupe, recipient, subject, html, plain, send_at, flow_id, step_key, campaign_id, channel, contact)
        values (
          campaign.store_id, 'campaign', 'campaign:' || campaign.id::text || ':' || member.email,
          member.email, letter.subject, letter.html, letter.plain, now(), '', '', campaign.id, 'email', member.email
        )
        on conflict (dedupe) do nothing;
      else
        continue when private.campaign_block_reason(campaign.store_id, 'sms', member.phone, member.sms_status) <> '';
        body := btrim(private.fill_mail_tokens(sms_text, base || jsonb_build_object('name', coalesce(member.name, ''), 'email', member.email)));
        continue when body = '';
        insert into private.marketing_jobs (store_id, event, dedupe, recipient, subject, html, plain, send_at, flow_id, step_key, campaign_id, channel, contact)
        values (
          campaign.store_id, 'campaign', 'campaign:' || campaign.id::text || ':' || member.phone,
          member.phone, '', '', left(body, 600), sms_time, '', '', campaign.id, 'sms', member.email
        )
        on conflict (dedupe) do nothing;
      end if;
      get diagnostics added = row_count;
      queued := queued + added;
    end loop;
    update public.marketing_campaigns
    set status = 'sent', completed_at = now(), queued_count = queued, last_error = '', updated_at = now()
    where id = campaign.id;
  exception
    when others then
      update public.marketing_campaigns
      set status = 'draft', scheduled_at = null, last_error = left(sqlerrm, 300), updated_at = now()
      where id = campaign.id;
  end;
  perform set_config('storely.campaign_runner', '', true);
end;
$$;

revoke all on function private.run_campaign(uuid) from public, anon, authenticated;

create or replace function private.run_due_campaigns()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  picked uuid;
begin
  for picked in
    select campaign.id from public.marketing_campaigns as campaign
    where campaign.status = 'scheduled' and campaign.scheduled_at <= now()
    order by campaign.scheduled_at
    limit 3
  loop
    perform private.run_campaign(picked);
  end loop;
end;
$$;

revoke all on function private.run_due_campaigns() from public, anon, authenticated;

create or replace function public.send_campaign_test(target_store uuid, target_campaign uuid, address text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  campaign public.marketing_campaigns%rowtype;
  problem text;
  base jsonb;
  clean text;
  person text;
  letter record;
  result jsonb;
  body text;
begin
  if not private.can_write_marketing(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  select * into campaign from public.marketing_campaigns where store_id = target_store and id = target_campaign;
  if not found then
    raise exception 'הקמפיין לא נמצא' using errcode = '22023';
  end if;
  problem := private.campaign_problem(target_store, campaign);
  if problem <> '' then
    raise exception '%', problem using errcode = '22023';
  end if;
  base := private.marketing_store_context(target_store, '');
  if campaign.channel = 'email' then
    clean := lower(btrim(coalesce(address, '')));
    if clean !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
      raise exception 'כתבו כתובת מייל תקינה' using errcode = '22023';
    end if;
    select customer.name into person from public.customers as customer
    where customer.store_id = target_store and lower(btrim(customer.email)) = clean
    order by customer.created_at limit 1;
    select * into letter from private.marketing_letter(
      target_store, private.campaign_email_ref(target_store, campaign.message_id), '{}'::jsonb,
      base || jsonb_build_object('name', coalesce(person, ''), 'email', clean, 'unsubscribeUrl', private.unsubscribe_url(target_store, clean))
    );
    result := private.resend_deliver(target_store, clean, '[בדיקה] ' || letter.subject, letter.html, letter.plain);
    if result->>'id' is null then
      raise exception 'Resend לא שלח את המייל: %', coalesce(result->>'error', 'שגיאה לא ידועה') using errcode = '22023';
    end if;
    return jsonb_build_object('ok', true);
  end if;
  clean := private.il_mobile(address);
  if clean = '' then
    raise exception 'כתבו מספר נייד ישראלי, למשל 0501234567' using errcode = '22023';
  end if;
  select customer.name into person from public.customers as customer
  where customer.store_id = target_store and btrim(coalesce(customer.phone, '')) <> '' and private.il_mobile(customer.phone) = clean
  order by customer.created_at limit 1;
  body := btrim(private.fill_mail_tokens(private.store_sms_text(target_store, campaign.sms_id), base || jsonb_build_object('name', coalesce(person, ''))))
    || E'\n' || 'להסרה: ' || private.platform_url() || '/s/test0000';
  result := private.pulseem_send(target_store, 'sttest' || left(replace(gen_random_uuid()::text, '-', ''), 14), array[clean], array[body], array['test']);
  if not (result->>'ok')::boolean then
    raise exception 'Pulseem לא שלח את ההודעה: %', coalesce(result->>'error', 'שגיאה לא ידועה') using errcode = '22023';
  end if;
  return jsonb_build_object('ok', true);
end;
$$;

revoke all on function public.send_campaign_test(uuid, uuid, text) from public, anon;
grant execute on function public.send_campaign_test(uuid, uuid, text) to authenticated;

-- Attribution looks at SMS clicks too

create or replace function private.attribute_marketing_order(target_store uuid, target_order uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  order_total numeric;
  address text;
  mobile text;
  touched private.marketing_jobs%rowtype;
  touch_kind text := 'click';
begin
  if exists (select 1 from private.marketing_attributions where order_id = target_order) then
    return;
  end if;
  select sale.total, lower(btrim(coalesce(customer.email, ''))), private.il_mobile(customer.phone)
  into order_total, address, mobile
  from public.orders as sale
  left join public.customers as customer on customer.store_id = sale.store_id and customer.id = sale.customer_id
  where sale.store_id = target_store and sale.id = target_order;
  address := coalesce(address, '');
  mobile := coalesce(mobile, '');
  if address = '' and mobile = '' then
    return;
  end if;
  select * into touched
  from private.marketing_jobs as job
  where job.store_id = target_store
    and ((address <> '' and job.recipient = address) or (mobile <> '' and job.recipient = mobile))
    and job.clicked_at >= now() - interval '5 days'
  order by job.clicked_at desc
  limit 1;
  if touched.id is null and address <> '' then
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

-- Stats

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
    select job.flow_id, job.step_key, job.channel, job.delivered_at, job.opened_at, job.clicked_at, job.bounced_at, job.complained_at, job.unsubscribed_at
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
    select coalesce(grouped.flow_id, money.flow_id) as flow_id,
           coalesce(grouped.step_key, money.step_key) as step_key,
           coalesce(grouped.sent, 0) as sent,
           coalesce(grouped.sms_sent, 0) as sms_sent,
           coalesce(grouped.delivered, 0) as delivered,
           coalesce(grouped.opened, 0) as opened,
           coalesce(grouped.clicked, 0) as clicked,
           coalesce(grouped.bounced, 0) as bounced,
           coalesce(grouped.complained, 0) as complained,
           coalesce(grouped.unsubscribed, 0) as unsubscribed,
           coalesce(money.orders, 0) as orders,
           coalesce(money.revenue, 0) as revenue
    from (
      select sent.flow_id, sent.step_key, count(*) as sent, count(*) filter (where sent.channel = 'sms') as sms_sent,
             count(sent.delivered_at) as delivered, count(sent.opened_at) as opened,
             count(sent.clicked_at) as clicked, count(sent.bounced_at) as bounced, count(sent.complained_at) as complained,
             count(sent.unsubscribed_at) as unsubscribed
      from sent
      group by sent.flow_id, sent.step_key
    ) as grouped
    full join money on money.flow_id = grouped.flow_id and money.step_key = grouped.step_key
  ),
  per_flow as (
    select steps.flow_id,
           sum(steps.sent) as sent, sum(steps.sms_sent) as sms_sent, sum(steps.delivered) as delivered, sum(steps.opened) as opened,
           sum(steps.clicked) as clicked, sum(steps.bounced) as bounced, sum(steps.complained) as complained,
           sum(steps.unsubscribed) as unsubscribed, sum(steps.orders) as orders, sum(steps.revenue) as revenue,
           jsonb_agg(jsonb_build_object(
             'stepKey', steps.step_key, 'sent', steps.sent, 'delivered', steps.delivered, 'opened', steps.opened,
             'clicked', steps.clicked, 'bounced', steps.bounced, 'unsubscribed', steps.unsubscribed,
             'orders', steps.orders, 'revenue', steps.revenue
           ) order by steps.step_key) as steps
    from steps
    group by steps.flow_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'flowId', per_flow.flow_id, 'sent', per_flow.sent, 'smsSent', per_flow.sms_sent, 'delivered', per_flow.delivered,
           'opened', per_flow.opened, 'clicked', per_flow.clicked, 'bounced', per_flow.bounced,
           'complained', per_flow.complained, 'unsubscribed', per_flow.unsubscribed,
           'orders', per_flow.orders, 'revenue', per_flow.revenue,
           'pending', coalesce(waiting.pending, 0), 'steps', per_flow.steps
         )), '[]'::jsonb),
         jsonb_build_object(
           'sent', coalesce(sum(per_flow.sent), 0), 'smsSent', coalesce(sum(per_flow.sms_sent), 0),
           'opened', coalesce(sum(per_flow.opened), 0), 'clicked', coalesce(sum(per_flow.clicked), 0),
           'orders', coalesce(sum(per_flow.orders), 0), 'revenue', coalesce(sum(per_flow.revenue), 0)
         )
  into flows, totals
  from per_flow
  left join waiting on waiting.flow_id = per_flow.flow_id;

  return jsonb_build_object('days', window_days, 'flows', flows, 'totals', totals);
end;
$$;

revoke all on function public.store_mail_stats(uuid, integer) from public, anon;
grant execute on function public.store_mail_stats(uuid, integer) to authenticated;

create or replace function public.store_campaign_stats(target_store uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  result jsonb;
begin
  if not private.can_read_marketing(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  with jobs as (
    select job.campaign_id,
           count(*) filter (where job.status = 'sent') as sent,
           count(*) filter (where job.status = 'pending') as pending,
           count(*) filter (where job.status = 'failed') as failed,
           count(*) filter (where job.status = 'cancelled') as cancelled,
           count(job.delivered_at) as delivered,
           count(job.opened_at) as opened,
           count(job.clicked_at) as clicked,
           count(job.bounced_at) as bounced,
           count(job.unsubscribed_at) as unsubscribed,
           max(nullif(job.error, '')) filter (where job.status = 'failed') as last_failure
    from private.marketing_jobs as job
    where job.store_id = target_store and job.campaign_id is not null
    group by job.campaign_id
  ),
  money as (
    select attribution.campaign_id, count(*) as orders, sum(attribution.revenue) as revenue
    from private.marketing_attributions as attribution
    where attribution.store_id = target_store and attribution.campaign_id is not null
    group by attribution.campaign_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'campaignId', jobs.campaign_id,
    'sent', jobs.sent, 'pending', jobs.pending, 'failed', jobs.failed, 'cancelled', jobs.cancelled,
    'delivered', jobs.delivered, 'opened', jobs.opened, 'clicked', jobs.clicked,
    'bounced', jobs.bounced, 'unsubscribed', jobs.unsubscribed,
    'orders', coalesce(money.orders, 0), 'revenue', coalesce(money.revenue, 0),
    'lastFailure', jobs.last_failure
  )), '[]'::jsonb)
  into result
  from jobs
  left join money on money.campaign_id = jobs.campaign_id;
  return result;
end;
$$;

revoke all on function public.store_campaign_stats(uuid) from public, anon;
grant execute on function public.store_campaign_stats(uuid) to authenticated;

-- Schedules

do $cron$
begin
  perform cron.unschedule(job.jobid)
  from cron.job as job
  where job.jobname in ('storely-run-campaigns', 'storely-flush-marketing-sms', 'storely-poll-sms-reports');
  perform cron.schedule('storely-run-campaigns', '* * * * *', 'select private.run_due_campaigns()');
  perform cron.schedule('storely-flush-marketing-sms', '* * * * *', 'select private.flush_marketing_sms()');
  perform cron.schedule('storely-poll-sms-reports', '*/10 * * * *', 'select private.poll_sms_reports()');
end
$cron$;
