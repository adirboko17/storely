-- Open and click tracking need a verified Resend tracking subdomain.
-- One invalid recipient must not fail the rest of a marketing batch.

alter table private.store_email_delivery
  add column if not exists tracking_host text not null default '',
  add column if not exists tracking_record text not null default '',
  add column if not exists tracking_value text not null default '',
  add column if not exists tracking_status text not null default '';

create or replace function private.clean_mail_address(raw text)
returns text
language sql
immutable
set search_path = ''
as $$
  select lower(btrim(regexp_replace(
    coalesce(raw, ''),
    '[' || chr(160) || chr(8203) || '-' || chr(8207) || chr(8234) || '-' || chr(8238) || chr(8288) || '-' || chr(8303) || chr(65279) || ']',
    '',
    'g'
  )));
$$;

revoke all on function private.clean_mail_address(text) from public, anon, authenticated;

create or replace function private.mail_address_ok(raw text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select private.clean_mail_address(raw) ~ '^[^@[:space:][:cntrl:]]+@[^@[:space:][:cntrl:]]+\.[^@[:space:][:cntrl:]]+$'
    and octet_length(private.clean_mail_address(raw)) = char_length(private.clean_mail_address(raw));
$$;

revoke all on function private.mail_address_ok(text) from public, anon, authenticated;

create or replace function private.marketing_send_allowed(target_store uuid, channel text, address text, purpose text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select
    marketing_send_allowed.target_store is not null
    and marketing_send_allowed.channel in ('email', 'sms')
    and marketing_send_allowed.purpose in ('marketing', 'transactional')
    and btrim(coalesce(marketing_send_allowed.address, '')) <> ''
    and not exists (
      select 1
      from public.marketing_suppressions as blocked
      where blocked.store_id = marketing_send_allowed.target_store
        and blocked.channel = marketing_send_allowed.channel
        and blocked.address = case
          when marketing_send_allowed.channel = 'email' then private.clean_mail_address(marketing_send_allowed.address)
          else btrim(marketing_send_allowed.address)
        end
        and (
          marketing_send_allowed.purpose = 'marketing'
          or blocked.reason in ('bounce', 'complaint')
        )
    );
$$;

revoke all on function private.marketing_send_allowed(uuid, text, text, text) from public, anon, authenticated;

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
        and private.clean_mail_address(customer.email) = private.clean_mail_address(address)
        and customer.email_consent_status = 'unsubscribed'
    )
    and (
      event_name in ('cart', 'checkout', 'paid', 'fulfilled')
      or exists (
        select 1 from public.customers as customer
        where customer.store_id = target_store
          and private.clean_mail_address(customer.email) = private.clean_mail_address(address)
          and customer.email_consent_status = 'subscribed'
      )
    );
$$;

revoke all on function private.marketing_mail_allowed(uuid, text, text) from public, anon, authenticated;

create or replace function private.campaign_block_reason(target_store uuid, wanted_channel text, wanted_address text, consent_status text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when coalesce(wanted_address, '') = '' then 'no_address'
    when wanted_channel = 'email' and not private.mail_address_ok(wanted_address) then 'invalid'
    when not private.marketing_send_allowed(target_store, wanted_channel, wanted_address, 'marketing') then coalesce((
      select blocked.reason
      from public.marketing_suppressions as blocked
      where blocked.store_id = target_store
        and blocked.channel = wanted_channel
        and blocked.address = case
          when wanted_channel = 'email' then private.clean_mail_address(wanted_address)
          else wanted_address
        end
      limit 1
    ), 'suppressed')
    when consent_status = 'unsubscribed' then 'unsubscribe'
    when coalesce(consent_status, '') <> 'subscribed' then 'no_consent'
    else ''
  end;
$$;

revoke all on function private.campaign_block_reason(uuid, text, text, text) from public, anon, authenticated;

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
  mail_to text;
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
        mail_to := private.clean_mail_address(member.email);
        select * into letter from private.marketing_letter(
          campaign.store_id, email_ref, '{}'::jsonb,
          base || jsonb_build_object(
            'name', coalesce(member.name, ''),
            'email', mail_to,
            'unsubscribeUrl', private.unsubscribe_url(campaign.store_id, mail_to)
          )
        );
        continue when letter.subject is null;
        insert into private.marketing_jobs (store_id, event, dedupe, recipient, subject, html, plain, send_at, flow_id, step_key, campaign_id, channel, contact)
        values (
          campaign.store_id, 'campaign', 'campaign:' || campaign.id::text || ':' || mail_to,
          mail_to, letter.subject, letter.html, letter.plain, now(), '', '', campaign.id, 'email', mail_to
        )
        on conflict (dedupe) do nothing;
      else
        continue when private.campaign_block_reason(campaign.store_id, 'sms', member.phone, member.sms_status) <> '';
        body := btrim(private.fill_mail_tokens(
          sms_text,
          base || private.quiz_context(campaign.store_id, member.email) || jsonb_build_object('name', coalesce(member.name, ''), 'email', member.email)
        ));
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
  mail_to text;
  failed_at integer[];
  fail_message text;
  success_ids text[];
  success_cursor integer;
  error_item jsonb;
  one jsonb;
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
        mail_to := private.clean_mail_address(job.recipient);
        if not private.mail_address_ok(mail_to) or btrim(job.subject) = '' then
          update private.marketing_jobs set status = 'failed', error = 'invalid' where id = job.id;
          continue;
        end if;
        if mail_to <> job.recipient then
          update private.marketing_jobs set recipient = mail_to, contact = mail_to where id = job.id;
          job.recipient := mail_to;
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
            extensions.http_header('User-Agent', 'Storely'),
            extensions.http_header('x-batch-validation', 'permissive')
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
        failed_at := '{}';
        if jsonb_typeof(body->'errors') = 'array' then
          for error_item in select value from jsonb_array_elements(body->'errors')
          loop
            item := coalesce((error_item->>'index')::integer, -1) + 1;
            if item between 1 and array_length(ids, 1) then
              failed_at := failed_at || item;
              update private.marketing_jobs
              set status = 'failed',
                  error = left(coalesce(error_item->>'message', 'invalid'), 300)
              where id = ids[item];
            end if;
          end loop;
        end if;
        success_ids := '{}';
        for item in 0..coalesce(jsonb_array_length(body->'data'), 1) - 1 loop
          success_ids := success_ids || coalesce(body->'data'->item->>'id', '');
        end loop;
        success_cursor := 1;
        for item in 1..array_length(ids, 1) loop
          if item = any(failed_at) then
            continue;
          end if;
          if coalesce(success_ids[success_cursor], '') <> '' then
            update private.marketing_jobs
            set status = 'sent', resend_id = success_ids[success_cursor], sent_at = now(), error = ''
            where id = ids[item];
          elsif jsonb_array_length(body->'data') = array_length(ids, 1)
                and coalesce(body->'data'->(item - 1)->>'id', '') <> '' then
            update private.marketing_jobs
            set status = 'sent', resend_id = body->'data'->(item - 1)->>'id', sent_at = now(), error = ''
            where id = ids[item];
          else
            update private.marketing_jobs
            set status = 'failed', error = 'no_id'
            where id = ids[item];
          end if;
          success_cursor := success_cursor + 1;
        end loop;
      else
        fail_message := left(coalesce(body->>'message', body->>'name', 'HTTP ' || coalesce(response.status, 0)::text), 300);
        for item in 1..array_length(ids, 1) loop
          select * into job from private.marketing_jobs where id = ids[item];
          one := private.resend_deliver(
            job.store_id,
            job.recipient,
            job.subject,
            job.html,
            job.plain,
            jsonb_build_object(
              'List-Unsubscribe', '<' || private.platform_url() || '/api/unsubscribe/' || private.unsubscribe_token(job.store_id, job.recipient) || '>',
              'List-Unsubscribe-Post', 'List-Unsubscribe=One-Click'
            ),
            jsonb_build_array(jsonb_build_object('name', 'storely_job', 'value', job.id::text))
          );
          update private.marketing_jobs
          set status = case when coalesce(one->>'id', '') <> '' then 'sent' else 'failed' end,
              resend_id = nullif(one->>'id', ''),
              sent_at = case when coalesce(one->>'id', '') <> '' then now() else null end,
              error = case when coalesce(one->>'id', '') <> '' then '' else left(coalesce(one->>'error', fail_message), 300) end
          where id = job.id;
        end loop;
      end if;
      batches := batches + 1;
      exit when array_length(ids, 1) < batch_size;
    end loop;
  end loop;
end;
$$;

revoke all on function private.flush_marketing_mail() from public, anon, authenticated;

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
  domain_info jsonb;
  tracking_row jsonb;
  wanted text;
  endpoint text := private.platform_url() || '/api/webhooks/resend/' || target_store::text;
  next_scope text := 'unknown';
  next_domain_id text := '';
  next_domain_status text := 'unknown';
  next_tracking boolean := false;
  next_tracking_host text := '';
  next_tracking_record text := '';
  next_tracking_value text := '';
  next_tracking_status text := '';
  next_webhook text;
  next_secret uuid;
  signing text;
  problem text := '';
  tracking_subdomain text;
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
        tracking_host = '', tracking_record = '', tracking_value = '', tracking_status = '',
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
    select * into reply from private.resend_call(target_store, 'GET', '/domains/' || next_domain_id, null);
    domain_info := case when reply.status between 200 and 299 then reply.content else match end;
    tracking_subdomain := coalesce(nullif(domain_info->>'tracking_subdomain', ''), 'links');
    select * into reply from private.resend_call(
      target_store, 'PATCH', '/domains/' || next_domain_id,
      jsonb_build_object(
        'open_tracking', true,
        'click_tracking', true,
        'tracking_subdomain', tracking_subdomain
      )
    );
    if reply.status between 200 and 299 then
      perform private.resend_call(target_store, 'POST', '/domains/' || next_domain_id || '/verify', '{}'::jsonb);
    end if;
    select * into reply from private.resend_call(target_store, 'GET', '/domains/' || next_domain_id, null);
    if reply.status between 200 and 299 then
      domain_info := reply.content;
      next_tracking_host := coalesce(nullif(domain_info->>'tracking_subdomain', ''), tracking_subdomain);
      select item into tracking_row
      from jsonb_array_elements(coalesce(domain_info->'records', '[]'::jsonb)) as item
      where item->>'record' = 'Tracking'
      order by case when item->>'status' = 'verified' then 0 else 1 end
      limit 1;
      next_tracking_record := coalesce(tracking_row->>'name', '');
      next_tracking_value := coalesce(tracking_row->>'value', '');
      next_tracking_status := coalesce(tracking_row->>'status', '');
      next_tracking := coalesce((domain_info->>'open_tracking')::boolean, false)
        and coalesce((domain_info->>'click_tracking')::boolean, false)
        and next_tracking_status = 'verified';
      if not next_tracking and problem = '' then
        problem := case
          when next_tracking_record <> '' then
            'כדי למדוד פתיחות והקלקות מוסיפים ב-DNS רשומת CNAME: ' || next_tracking_record || ' → ' || next_tracking_value || '. אחר כך לוחצים בדיקה.'
          else
            'Resend עדיין לא הפעיל מדידת פתיחות והקלקות. בודקים את רשומות ה-DNS של הדומיין.'
        end;
      end if;
    elsif problem = '' then
      problem := 'לא הצלחנו להפעיל את מדידת הפתיחות וההקלקות ב-Resend.';
    end if;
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
      tracking_host = next_tracking_host,
      tracking_record = next_tracking_record,
      tracking_value = next_tracking_value,
      tracking_status = next_tracking_status,
      webhook_id = coalesce(next_webhook, ''),
      webhook_secret_id = next_secret,
      last_error = problem,
      checked_at = now()
  where store_id = target_store;
end;
$$;

revoke all on function private.sync_store_email(uuid) from public, anon, authenticated;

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
    'trackingHost', coalesce(state.tracking_host, ''),
    'trackingRecord', coalesce(state.tracking_record, ''),
    'trackingValue', coalesce(state.tracking_value, ''),
    'trackingStatus', coalesce(state.tracking_status, ''),
    'webhook', coalesce(state.webhook_id, '') <> '' and state.webhook_secret_id is not null,
    'lastError', coalesce(state.last_error, ''),
    'checkedAt', state.checked_at
  );
end;
$$;

revoke all on function public.store_email_status(uuid) from public, anon;
grant execute on function public.store_email_status(uuid) to authenticated;
