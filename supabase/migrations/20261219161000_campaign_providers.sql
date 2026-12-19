-- Campaigns can now go out through the store's own Resend or Pulseem account.
-- A campaign still marked as mock can never be marked as sent.

alter table public.marketing_campaigns drop constraint if exists marketing_campaigns_provider_check;
alter table public.marketing_campaigns
  add constraint marketing_campaigns_provider_check check (provider in ('mock', 'resend', 'pulseem'));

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
