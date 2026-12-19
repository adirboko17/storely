-- A condition for "answered the quiz", and one call that feeds the marketing home screen.

create or replace function private.flow_rule_holds(run private.marketing_runs, rule jsonb)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  field text := coalesce(rule->>'field', '');
  op text := coalesce(rule->>'op', 'is');
  wanted text := coalesce(rule->>'value', '');
  threshold numeric := case when coalesce(rule->>'value', '') ~ '^[0-9]{1,12}(\.[0-9]{1,4})?$' then (rule->>'value')::numeric else 0 end;
  amount numeric;
  truth boolean;
  definition jsonb;
begin
  if field in ('orders', 'spent') then
    select case when field = 'orders' then count(*)::numeric else coalesce(sum(sale.total - coalesce(sale.refunded, 0)), 0) end
    into amount
    from public.orders as sale
    join public.customers as customer on customer.store_id = sale.store_id and customer.id = sale.customer_id
    where sale.store_id = run.store_id
      and lower(btrim(customer.email)) = run.contact
      and sale.financial_status in ('paid', 'partially_refunded');
    return case when op = 'lt' then amount < threshold else amount >= threshold end;
  end if;

  if field = 'segment' then
    select segment.definition into definition
    from public.marketing_segments as segment
    where segment.store_id = run.store_id and segment.name = wanted
    order by segment.updated_at desc
    limit 1;
    truth := definition is not null and exists (
      select 1 from private.audience_members(run.store_id, definition) as member
      where member.email = run.contact
    );
    return case when op = 'is_not' then not truth else truth end;
  end if;

  truth := case field
    when 'subscribed' then exists (
        select 1 from public.customers as customer
        where customer.store_id = run.store_id
          and lower(btrim(customer.email)) = run.contact
          and customer.email_consent_status = 'subscribed'
      ) or (run.mobile <> '' and exists (
        select 1 from public.customers as customer
        where customer.store_id = run.store_id
          and btrim(coalesce(customer.phone, '')) <> ''
          and private.il_mobile(customer.phone) = run.mobile
          and customer.sms_consent_status = 'subscribed'
      ))
    when 'opened' then coalesce((
        select job.opened_at is not null
        from private.marketing_jobs as job
        where job.run_id = run.id and job.channel = 'email' and job.status = 'sent'
        order by job.sent_at desc nulls last
        limit 1
      ), false)
    when 'clicked' then exists (
        select 1 from private.marketing_jobs as job
        where job.run_id = run.id and job.clicked_at is not null
      )
    when 'paid' then private.ordered_since(run.store_id, run.contact, run.started_at)
    when 'in_cart' then not private.ordered_since(run.store_id, run.contact, run.started_at) and exists (
        select 1 from public.checkout_drafts as draft
        where draft.store_id = run.store_id
          and lower(btrim(coalesce(draft.email, ''))) = run.contact
          and not draft.recovered
          and draft.order_id is null
          and jsonb_typeof(draft.lines) = 'array'
          and jsonb_array_length(draft.lines) > 0
      )
    when 'quiz' then exists (
        select 1 from public.store_quiz_responses as response
        where response.store_id = run.store_id and response.email = run.contact
      )
    else false
  end;
  return case when wanted = 'no' then not truth else truth end;
end;
$$;

revoke all on function private.flow_rule_holds(private.marketing_runs, jsonb) from public, anon, authenticated;

create or replace function public.store_marketing_overview(target_store uuid, period_days integer default 30)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  window_days integer := greatest(1, least(coalesce(period_days, 30), 365));
  since timestamptz := now() - make_interval(days => window_days);
  today date := (now() at time zone 'Asia/Jerusalem')::date;
  result jsonb;
begin
  if not private.can_read_marketing(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;

  with money as (
    select
      coalesce(sum(attribution.revenue), 0) as total,
      coalesce(sum(attribution.revenue) filter (where attribution.flow_id <> ''), 0) as automations,
      coalesce(sum(attribution.revenue) filter (where attribution.campaign_id is not null), 0) as campaigns,
      count(*) as orders
    from private.marketing_attributions as attribution
    where attribution.store_id = target_store and attribution.attributed_at >= since
  ),
  sales as (
    select coalesce(sum(sale.total - coalesce(sale.refunded, 0)), 0) as total, count(*) as orders
    from public.orders as sale
    where sale.store_id = target_store and sale.created_at >= since
      and sale.financial_status in ('paid', 'partially_refunded')
  ),
  messages as (
    select
      count(*) filter (where job.channel = 'email') as email,
      count(*) filter (where job.channel = 'sms') as sms,
      count(job.opened_at) filter (where job.channel = 'email') as opened,
      count(job.clicked_at) as clicked,
      count(job.unsubscribed_at) as unsubscribed
    from private.marketing_jobs as job
    where job.store_id = target_store and job.status = 'sent' and job.sent_at >= since
  ),
  pending as (
    select count(*) as waiting from private.marketing_jobs as job
    where job.store_id = target_store and job.status = 'pending'
  ),
  audience as (
    select
      count(*) filter (where customer.email_consent_status = 'subscribed') as email,
      count(*) filter (where customer.sms_consent_status = 'subscribed') as sms
    from public.customers as customer
    where customer.store_id = target_store
  ),
  movement as (
    select
      count(*) filter (where event.channel = 'email' and event.status = 'subscribed') as email_joined,
      count(*) filter (where event.channel = 'email' and event.status = 'unsubscribed') as email_left,
      count(*) filter (where event.channel = 'sms' and event.status = 'subscribed') as sms_joined,
      count(*) filter (where event.channel = 'sms' and event.status = 'unsubscribed') as sms_left
    from public.marketing_consent_events as event
    where event.store_id = target_store and event.occurred_at >= since
  ),
  sources as (
    select coalesce(nullif(event.source, ''), 'other') as source, count(*) as joined
    from public.marketing_consent_events as event
    where event.store_id = target_store and event.occurred_at >= since
      and event.channel = 'email' and event.status = 'subscribed'
    group by 1
    order by 2 desc
    limit 6
  ),
  days as (
    select generate_series(today - (least(window_days, 90) - 1), today, interval '1 day')::date as day
  ),
  daily as (
    select days.day,
      coalesce((
        select sum(attribution.revenue) from private.marketing_attributions as attribution
        where attribution.store_id = target_store
          and (attribution.attributed_at at time zone 'Asia/Jerusalem')::date = days.day
      ), 0) as revenue,
      coalesce((
        select count(*) from private.marketing_jobs as job
        where job.store_id = target_store and job.status = 'sent'
          and job.sent_at >= since
          and (job.sent_at at time zone 'Asia/Jerusalem')::date = days.day
      ), 0) as sent
    from days
  )
  select jsonb_build_object(
    'days', window_days,
    'revenue', (select jsonb_build_object('total', total, 'automations', automations, 'campaigns', campaigns, 'orders', orders) from money),
    'storeRevenue', (select jsonb_build_object('total', total, 'orders', orders) from sales),
    'messages', (select jsonb_build_object('email', email, 'sms', sms, 'opened', opened, 'clicked', clicked, 'unsubscribed', unsubscribed) from messages),
    'waiting', (select waiting from pending),
    'subscribers', (select jsonb_build_object('email', email, 'sms', sms) from audience),
    'movement', (select jsonb_build_object('emailJoined', email_joined, 'emailLeft', email_left, 'smsJoined', sms_joined, 'smsLeft', sms_left) from movement),
    'sources', coalesce((select jsonb_agg(jsonb_build_object('source', source, 'joined', joined)) from sources), '[]'::jsonb),
    'daily', coalesce((select jsonb_agg(jsonb_build_object('day', day, 'revenue', revenue, 'sent', sent) order by day) from daily), '[]'::jsonb)
  ) into result;
  return result;
end;
$$;

revoke all on function public.store_marketing_overview(uuid, integer) from public, anon;
grant execute on function public.store_marketing_overview(uuid, integer) to authenticated;
