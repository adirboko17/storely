-- Meta Pixel and Conversions API.
-- The pixel id, events, and consent flag stay in store_settings.marketing.connected.meta.
-- The access token is a vault secret. No function returns it, and the storefront never sees it.
-- Storefront events are queued here and sent to Meta from the database every minute.

create table private.store_meta_pixels (
  store_id uuid primary key references public.stores (id) on delete cascade,
  token_secret_id uuid,
  updated_at timestamptz not null default now()
);

alter table private.store_meta_pixels enable row level security;
alter table private.store_meta_pixels force row level security;
revoke all on table private.store_meta_pixels from public, anon, authenticated;

create table private.meta_capi_events (
  id bigint generated always as identity primary key,
  store_id uuid not null references public.stores (id) on delete cascade,
  pixel_id text not null,
  event_name text not null,
  event_id text not null,
  payload jsonb not null,
  status text not null default 'pending',
  attempts integer not null default 0,
  last_error text,
  created_at timestamptz not null default now(),
  sent_at timestamptz,
  constraint meta_capi_events_status_check check (status in ('pending', 'sent', 'failed')),
  constraint meta_capi_events_unique unique (store_id, event_name, event_id)
);

create index meta_capi_events_pending_idx on private.meta_capi_events (store_id, id) where status = 'pending';
create index meta_capi_events_created_idx on private.meta_capi_events (store_id, created_at);

alter table private.meta_capi_events enable row level security;
alter table private.meta_capi_events force row level security;
revoke all on table private.meta_capi_events from public, anon, authenticated;

create or replace function private.forget_store_meta_secret()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from vault.secrets where id = old.token_secret_id;
  return old;
end;
$$;

revoke all on function private.forget_store_meta_secret() from public, anon, authenticated;

drop trigger if exists store_meta_pixels_forget_secret on private.store_meta_pixels;
create trigger store_meta_pixels_forget_secret
  before delete on private.store_meta_pixels
  for each row
  execute function private.forget_store_meta_secret();

-- Admin event checkboxes are stored as indexes 0..4 in this order.
create or replace function private.store_meta_config(target_store uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when meta->>'id' ~ '^[0-9]{15,16}$' then jsonb_build_object(
      'pixelId', meta->>'id',
      'events', coalesce((
        select jsonb_agg(names.name order by names.ord)
        from unnest(array['PageView', 'ViewContent', 'AddToCart', 'InitiateCheckout', 'Purchase']) with ordinality as names(name, ord)
        where jsonb_typeof(meta->'events') <> 'array'
           or exists (
             select 1
             from jsonb_array_elements_text(meta->'events') as picked(value)
             where picked.value = (names.ord - 1)::text
           )
      ), '[]'::jsonb),
      'consent', coalesce(meta->>'consent', 'true') <> 'false',
      'currency', coalesce(settings.currency, 'ILS')
    )
    else null
  end
  from public.store_settings as settings
  cross join lateral (select settings.marketing->'connected'->'meta' as meta) as connected
  where settings.store_id = target_store;
$$;

revoke all on function private.store_meta_config(uuid) from public, anon, authenticated;

create or replace function private.meta_hash(value text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when btrim(coalesce(value, '')) = '' then null
    else encode(extensions.digest(btrim(value), 'sha256'), 'hex')
  end;
$$;

revoke all on function private.meta_hash(text) from public, anon, authenticated;

create or replace function private.store_meta_status(target_store uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'tokenSaved', exists (
      select 1 from private.store_meta_pixels as pixel
      where pixel.store_id = target_store and pixel.token_secret_id is not null
    ),
    'updatedAt', (select pixel.updated_at from private.store_meta_pixels as pixel where pixel.store_id = target_store),
    'sent24h', (
      select count(*) from private.meta_capi_events as event
      where event.store_id = target_store and event.status = 'sent' and event.sent_at > now() - interval '24 hours'
    ),
    'pending', (
      select count(*) from private.meta_capi_events as event
      where event.store_id = target_store and event.status = 'pending'
    ),
    'failed24h', (
      select count(*) from private.meta_capi_events as event
      where event.store_id = target_store and event.status = 'failed' and event.created_at > now() - interval '24 hours'
    ),
    'lastError', (
      select event.last_error from private.meta_capi_events as event
      where event.store_id = target_store and event.last_error is not null
      order by event.id desc
      limit 1
    )
  );
$$;

revoke all on function private.store_meta_status(uuid) from public, anon, authenticated;

create or replace function public.store_meta_capi(target_store uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not private.can_read_marketing(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  return private.store_meta_status(target_store);
end;
$$;

revoke all on function public.store_meta_capi(uuid) from public, anon;
grant execute on function public.store_meta_capi(uuid) to authenticated;

create or replace function public.save_store_meta_token(target_store uuid, access_token text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean_token text := btrim(coalesce(access_token, ''));
  secret_id uuid;
  secret_name text := 'meta:' || target_store::text || ':capi';
begin
  if not private.can_write_marketing(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if clean_token !~ '^[A-Za-z0-9_|.-]{20,1000}$' then
    raise exception 'אסימון הגישה לא תקין' using errcode = '22023';
  end if;

  insert into private.store_meta_pixels (store_id)
  values (target_store)
  on conflict (store_id) do nothing;

  select pixel.token_secret_id into secret_id
  from private.store_meta_pixels as pixel
  where pixel.store_id = target_store
  for update;

  begin
    if secret_id is null then
      secret_id := vault.create_secret(clean_token, secret_name, 'Meta Conversions API token');
    else
      begin
        perform vault.update_secret(secret_id, clean_token, secret_name, 'Meta Conversions API token');
      exception
        when others then
          secret_id := vault.create_secret(clean_token, secret_name, 'Meta Conversions API token');
      end;
    end if;
  exception
    when others then
      raise exception 'שמירת אסימון הגישה נכשלה' using errcode = 'P0001';
  end;

  update private.store_meta_pixels
  set token_secret_id = secret_id,
      updated_at = now()
  where store_id = target_store;

  update private.meta_capi_events
  set status = 'pending', attempts = 0, last_error = null
  where store_id = target_store
    and status = 'failed'
    and created_at > now() - interval '6 days';

  return private.store_meta_status(target_store);
end;
$$;

revoke all on function public.save_store_meta_token(uuid, text) from public, anon;
grant execute on function public.save_store_meta_token(uuid, text) to authenticated;

create or replace function public.clear_store_meta_token(target_store uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not private.can_write_marketing(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  delete from private.store_meta_pixels where store_id = target_store;
  delete from private.meta_capi_events where store_id = target_store and status = 'pending';
  return private.store_meta_status(target_store);
end;
$$;

revoke all on function public.clear_store_meta_token(uuid) from public, anon;
grant execute on function public.clear_store_meta_token(uuid) to authenticated;

-- Called by the storefront server. The storefront passes the visitor's IP and browser, never the token.
create or replace function public.record_meta_event(
  tracking_key text,
  hostname text,
  event_name text,
  event_id text,
  event_source_url text,
  client_ip text,
  user_agent text,
  fbp text default '',
  fbc text default '',
  external_id text default '',
  value numeric default null,
  currency text default '',
  content_ids jsonb default '[]'::jsonb,
  email text default '',
  phone text default '',
  first_name text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  found_store uuid;
  config jsonb;
  clean_ip text;
  clean_url text := left(btrim(coalesce(event_source_url, '')), 500);
  clean_agent text := left(btrim(coalesce(user_agent, '')), 500);
  clean_currency text := upper(btrim(coalesce(currency, '')));
  clean_phone text := regexp_replace(coalesce(phone, ''), '\D', '', 'g');
  ids jsonb;
  user_data jsonb;
  custom_data jsonb;
  recent integer;
begin
  found_store := private.resolve_storefront(tracking_key, hostname);
  if found_store is null then
    return jsonb_build_object('ok', false, 'reason', 'store');
  end if;

  config := private.store_meta_config(found_store);
  if config is null or not (config->'events') ? event_name then
    return jsonb_build_object('ok', false, 'reason', 'disabled');
  end if;
  if not exists (
    select 1 from private.store_meta_pixels as pixel
    where pixel.store_id = found_store and pixel.token_secret_id is not null
  ) then
    return jsonb_build_object('ok', false, 'reason', 'token');
  end if;

  if coalesce(event_id, '') !~ '^[A-Za-z0-9_.:-]{8,100}$'
     or clean_url !~ '^https://'
     or clean_agent = '' then
    return jsonb_build_object('ok', false, 'reason', 'invalid');
  end if;
  if event_name = 'Purchase' and (value is null or value < 0 or value > 1000000) then
    return jsonb_build_object('ok', false, 'reason', 'invalid');
  end if;

  select count(*) into recent
  from private.meta_capi_events as event
  where event.store_id = found_store
    and event.created_at > now() - interval '1 minute';
  if recent >= 600 then
    return jsonb_build_object('ok', false, 'reason', 'busy');
  end if;

  begin
    clean_ip := host(btrim(coalesce(client_ip, ''))::inet);
  exception
    when others then
      clean_ip := null;
  end;

  if clean_phone ~ '^0[0-9]{8,9}$' then
    clean_phone := '972' || substr(clean_phone, 2);
  end if;
  if clean_currency !~ '^[A-Z]{3}$' then
    clean_currency := config->>'currency';
  end if;

  select coalesce(jsonb_agg(left(item.value, 80)), '[]'::jsonb) into ids
  from (
    select item.value
    from jsonb_array_elements_text(case when jsonb_typeof(content_ids) = 'array' then content_ids else '[]'::jsonb end) as item(value)
    where btrim(item.value) <> ''
    limit 50
  ) as item;

  user_data := jsonb_strip_nulls(jsonb_build_object(
    'client_ip_address', clean_ip,
    'client_user_agent', clean_agent,
    'fbp', nullif(left(btrim(coalesce(fbp, '')), 200), ''),
    'fbc', nullif(left(btrim(coalesce(fbc, '')), 300), ''),
    'external_id', case when btrim(coalesce(external_id, '')) <> '' then jsonb_build_array(private.meta_hash(external_id)) end,
    'em', case when btrim(coalesce(email, '')) ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then jsonb_build_array(private.meta_hash(lower(email))) end,
    'ph', case when clean_phone ~ '^[0-9]{8,15}$' then jsonb_build_array(private.meta_hash(clean_phone)) end,
    'fn', case when btrim(coalesce(first_name, '')) <> '' then jsonb_build_array(private.meta_hash(lower(split_part(btrim(first_name), ' ', 1)))) end
  ));

  custom_data := jsonb_strip_nulls(jsonb_build_object(
    'currency', case when value is not null then clean_currency end,
    'value', case when value is not null and value >= 0 and value <= 1000000 then round(value, 2) end,
    'content_ids', case when jsonb_array_length(ids) > 0 then ids end,
    'content_type', case when jsonb_array_length(ids) > 0 then 'product' end
  ));

  insert into private.meta_capi_events (store_id, pixel_id, event_name, event_id, payload)
  values (
    found_store,
    config->>'pixelId',
    event_name,
    event_id,
    jsonb_strip_nulls(jsonb_build_object(
      'event_name', event_name,
      'event_time', floor(extract(epoch from now()))::bigint,
      'event_id', event_id,
      'action_source', 'website',
      'event_source_url', clean_url,
      'user_data', user_data,
      'custom_data', case when custom_data <> '{}'::jsonb then custom_data end
    ))
  )
  on conflict on constraint meta_capi_events_unique do nothing;

  return jsonb_build_object('ok', true);
end;
$$;

revoke all on function public.record_meta_event(text, text, text, text, text, text, text, text, text, text, numeric, text, jsonb, text, text, text) from public;
grant execute on function public.record_meta_event(text, text, text, text, text, text, text, text, text, text, numeric, text, jsonb, text, text, text) to anon, authenticated;

create or replace function private.meta_error(content text, status integer)
returns text
language plpgsql
immutable
set search_path = ''
as $$
begin
  return left(coalesce((content::jsonb)->'error'->>'message', 'HTTP ' || status::text), 300);
exception
  when others then
    return 'HTTP ' || status::text;
end;
$$;

revoke all on function private.meta_error(text, integer) from public, anon, authenticated;

create or replace function private.flush_meta_events()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  target record;
  batch_ids bigint[];
  batch jsonb;
  token text;
  response extensions.http_response;
  problem text;
begin
  update private.meta_capi_events
  set status = 'failed', last_error = 'האירוע ישן מדי לשליחה'
  where status = 'pending'
    and created_at < now() - interval '6 days';

  for target in
    select distinct event.store_id, event.pixel_id
    from private.meta_capi_events as event
    where event.status = 'pending'
  loop
    select array_agg(picked.id order by picked.id), jsonb_agg(picked.payload order by picked.id)
    into batch_ids, batch
    from (
      select event.id, event.payload
      from private.meta_capi_events as event
      where event.store_id = target.store_id
        and event.pixel_id = target.pixel_id
        and event.status = 'pending'
      order by event.id
      limit 500
      for update skip locked
    ) as picked;

    continue when batch_ids is null;

    token := null;
    select secret.decrypted_secret into token
    from private.store_meta_pixels as pixel
    join vault.decrypted_secrets as secret on secret.id = pixel.token_secret_id
    where pixel.store_id = target.store_id;

    if coalesce(token, '') = '' then
      update private.meta_capi_events
      set status = 'failed', last_error = 'חסר אסימון גישה'
      where id = any(batch_ids);
      continue;
    end if;

    problem := null;
    begin
      perform extensions.http_set_curlopt('CURLOPT_TIMEOUT', '15');
      response := extensions.http((
        'POST',
        'https://graph.facebook.com/v27.0/' || target.pixel_id || '/events',
        array[extensions.http_header('Content-Type', 'application/json')],
        'application/json',
        jsonb_build_object('data', batch, 'access_token', token)::text
      )::extensions.http_request);
      if response.status <> 200 then
        problem := private.meta_error(response.content, response.status);
      end if;
    exception
      when others then
        problem := 'הבקשה ל-Meta נכשלה';
    end;

    if problem is null then
      update private.meta_capi_events
      set status = 'sent', sent_at = now(), attempts = attempts + 1, last_error = null
      where id = any(batch_ids);
    else
      update private.meta_capi_events
      set attempts = attempts + 1,
          status = case when attempts + 1 >= 5 then 'failed' else 'pending' end,
          last_error = problem
      where id = any(batch_ids);
    end if;
  end loop;

  delete from private.meta_capi_events
  where created_at < now() - interval '14 days';
end;
$$;

revoke all on function private.flush_meta_events() from public, anon, authenticated;

select cron.unschedule(job.jobid)
from cron.job as job
where job.jobname = 'storely-flush-meta-events';

select cron.schedule('storely-flush-meta-events', '* * * * *', 'select private.flush_meta_events()');

create or replace function public.storefront_shop(tracking_key text, hostname text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  found_store uuid;
begin
  found_store := private.resolve_storefront(tracking_key, hostname);
  if found_store is null then
    return jsonb_build_object('ok', false);
  end if;

  return coalesce(public.store_public_catalog(found_store), '{}'::jsonb) || jsonb_build_object(
    'ok', true,
    'currency', coalesce((select settings.currency from public.store_settings as settings where settings.store_id = found_store), 'ILS'),
    'policies', coalesce((select settings.policies from public.store_settings as settings where settings.store_id = found_store), '{}'::jsonb),
    'shipping', private.shipping_rates(found_store),
    'collections', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', collection.id,
        'title', collection.title,
        'handle', collection.handle,
        'description', collection.description,
        'productIds', coalesce((
          select jsonb_agg(picked.product_id order by picked.ord)
            from (
              select link.product_id, link.position::bigint as ord
              from public.collection_products as link
              where link.store_id = collection.store_id
                and link.collection_id = collection.id
              union all
              select listed.id, 1000000 + listed.ord
              from (
                select product.id, row_number() over (order by product.created_at, product.id) as ord
                from public.products as product
                where product.store_id = collection.store_id
                  and product.status = 'active'
                  and btrim(product.category) <> ''
                  and btrim(product.category) = btrim(collection.title)
                  and not exists (
                    select 1
                    from public.collection_products as linked
                    where linked.store_id = product.store_id
                      and linked.collection_id = collection.id
                      and linked.product_id = product.id
                  )
              ) as listed
            ) as picked
        ), '[]'::jsonb)
      ) order by collection.position, collection.title)
      from public.collections as collection
      where collection.store_id = found_store
        and collection.hidden = false
    ), '[]'::jsonb),
    'posts', coalesce((
      select jsonb_agg(post.post)
      from public.store_settings as settings
      cross join lateral jsonb_array_elements(coalesce(settings.posts, '[]'::jsonb)) as post(post)
      where settings.store_id = found_store
        and coalesce(post.post->>'visible', 'true') <> 'false'
    ), '[]'::jsonb),
    'popups', coalesce((
      select jsonb_agg(item.popup order by item.updated_at desc)
      from (
        select popup.updated_at,
          jsonb_build_object(
            'id', popup.id,
            'design', popup.design,
            'targeting', popup.targeting || jsonb_strip_nulls(jsonb_build_object(
              'startsAt', popup.starts_at,
              'endsAt', popup.ends_at
            ))
          ) as popup
        from public.store_popups as popup
        where popup.store_id = found_store
          and popup.status = 'active'
          and (popup.starts_at is null or popup.starts_at <= now())
          and (popup.ends_at is null or popup.ends_at > now())
        order by popup.updated_at desc
        limit 20
      ) as item
    ), '[]'::jsonb),
    'quiz', (
      select quiz.flow
      from public.store_quizzes as quiz
      where quiz.store_id = found_store
        and quiz.status = 'active'
    ),
    'tracking', jsonb_build_object('meta', private.store_meta_config(found_store))
  );
end;
$$;
