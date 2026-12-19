-- Automations run step by step. A condition is checked when the customer reaches it,
-- after the waits before it, and an A/B split sends each customer down one random path.

create table if not exists private.marketing_runs (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores (id) on delete cascade,
  flow_id text not null,
  event text not null,
  ref text not null default '',
  contact text not null default '',
  mobile text not null default '',
  recipient text not null default '',
  phone text not null default '',
  context jsonb not null default '{}'::jsonb,
  status text not null default 'active',
  stopped_reason text not null default '',
  started_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint marketing_runs_status_check check (status in ('active', 'stopped')),
  constraint marketing_runs_once unique (store_id, flow_id, event, contact, ref)
);

create index if not exists marketing_runs_store_started_idx on private.marketing_runs (store_id, started_at desc);
create index if not exists marketing_runs_active_contact_idx on private.marketing_runs (store_id, contact) where status = 'active';

create table if not exists private.marketing_waits (
  id uuid primary key default gen_random_uuid(),
  run_id uuid not null references private.marketing_runs (id) on delete cascade,
  store_id uuid not null references public.stores (id) on delete cascade,
  resume_at timestamptz not null,
  frames jsonb not null,
  status text not null default 'pending',
  error text not null default '',
  created_at timestamptz not null default now(),
  done_at timestamptz,
  constraint marketing_waits_status_check check (status in ('pending', 'done', 'cancelled', 'failed'))
);

create index if not exists marketing_waits_due_idx on private.marketing_waits (resume_at) where status = 'pending';
create index if not exists marketing_waits_run_idx on private.marketing_waits (run_id);

create table if not exists private.marketing_decisions (
  id bigserial primary key,
  run_id uuid not null references private.marketing_runs (id) on delete cascade,
  store_id uuid not null references public.stores (id) on delete cascade,
  flow_id text not null,
  step_key text not null,
  branch text not null,
  decided_at timestamptz not null default now(),
  constraint marketing_decisions_branch_check check (branch in ('yes', 'no', 'a', 'b')),
  constraint marketing_decisions_once unique (run_id, step_key)
);

create index if not exists marketing_decisions_store_idx on private.marketing_decisions (store_id, decided_at desc);

alter table private.marketing_runs enable row level security;
alter table private.marketing_waits enable row level security;
alter table private.marketing_decisions enable row level security;
revoke all on private.marketing_runs, private.marketing_waits, private.marketing_decisions from public, anon, authenticated;

alter table private.marketing_jobs add column if not exists run_id uuid references private.marketing_runs (id) on delete set null;
create index if not exists marketing_jobs_run_idx on private.marketing_jobs (run_id) where run_id is not null;

-- Queueing a message now remembers which run it belongs to.

drop function if exists private.queue_flow_mail(uuid, text, text, text, interval, text, jsonb, jsonb);
drop function if exists private.queue_flow_sms(uuid, text, text, text, interval, text, jsonb, jsonb);

create or replace function private.queue_flow_mail(
  target_store uuid,
  event_name text,
  flow_id text,
  step_key text,
  delay interval,
  recipient text,
  context jsonb,
  step jsonb,
  run_id uuid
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
  insert into private.marketing_jobs (store_id, event, dedupe, recipient, subject, html, plain, send_at, flow_id, step_key, channel, contact, run_id)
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
    address,
    run_id
  )
  on conflict (dedupe) do nothing;
end;
$$;

revoke all on function private.queue_flow_mail(uuid, text, text, text, interval, text, jsonb, jsonb, uuid) from public, anon, authenticated;

create or replace function private.queue_flow_sms(
  target_store uuid,
  event_name text,
  flow_id text,
  step_key text,
  delay interval,
  phone text,
  context jsonb,
  step jsonb,
  run_id uuid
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
  insert into private.marketing_jobs (store_id, event, dedupe, recipient, subject, html, plain, send_at, flow_id, step_key, channel, contact, run_id)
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
    lower(btrim(coalesce(context->>'email', ''))),
    run_id
  )
  on conflict (dedupe) do nothing;
end;
$$;

revoke all on function private.queue_flow_sms(uuid, text, text, text, interval, text, jsonb, jsonb, uuid) from public, anon, authenticated;

-- Conditions

create or replace function private.ordered_since(target_store uuid, address text, since timestamptz)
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
    where sale.store_id = target_store
      and lower(btrim(customer.email)) = address
      and sale.created_at >= since
      and (
        sale.financial_status in ('paid', 'partially_refunded')
        or exists (
          select 1 from public.payments as payment
          where payment.store_id = sale.store_id and payment.order_id = sale.id and payment.status = 'paid'
        )
      )
  );
$$;

revoke all on function private.ordered_since(uuid, text, timestamptz) from public, anon, authenticated;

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
    else false
  end;
  return case when wanted = 'no' then not truth else truth end;
end;
$$;

revoke all on function private.flow_rule_holds(private.marketing_runs, jsonb) from public, anon, authenticated;

create or replace function private.flow_condition_holds(run private.marketing_runs, step jsonb)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  rule jsonb;
  any_mode boolean := coalesce(step->>'match', 'all') = 'any';
  counted integer := 0;
begin
  for rule in select value from jsonb_array_elements(case when jsonb_typeof(step->'rules') = 'array' then step->'rules' else '[]'::jsonb end) as value
  loop
    counted := counted + 1;
    if private.flow_rule_holds(run, rule) then
      if any_mode then
        return true;
      end if;
    elsif not any_mode then
      return false;
    end if;
  end loop;
  return counted = 0 or not any_mode;
end;
$$;

revoke all on function private.flow_condition_holds(private.marketing_runs, jsonb) from public, anon, authenticated;

-- The walker. frames is a stack of {steps, path, index}: the list being walked, its step-key
-- prefix and where to start. A condition that comes after a wait is saved as a wait row with
-- the frames still to walk, and picked up again when the wait is over.

create or replace function private.flow_walk(run private.marketing_runs, frames jsonb, delay interval)
returns interval
language plpgsql
security definer
set search_path = ''
as $$
declare
  frame jsonb;
  rest jsonb;
  steps jsonb;
  base text;
  cursor_at integer;
  total integer;
  step jsonb;
  key text;
  amount numeric;
  next_delay interval := delay;
  chosen text;
  percent integer;
  branched boolean;
  guard integer := 0;
begin
  frames := case when jsonb_typeof(frames) = 'array' then frames else '[]'::jsonb end;
  while jsonb_array_length(frames) > 0 loop
    guard := guard + 1;
    exit when guard > 500;
    frame := frames->0;
    rest := frames - 0;
    steps := case when jsonb_typeof(frame->'steps') = 'array' then frame->'steps' else '[]'::jsonb end;
    base := coalesce(frame->>'path', '');
    cursor_at := case when coalesce(frame->>'index', '') ~ '^[0-9]{1,4}$' then (frame->>'index')::integer else 0 end;
    total := jsonb_array_length(steps);
    branched := false;

    while cursor_at < total loop
      step := steps->cursor_at;
      key := base || (cursor_at + 1)::text;
      if step->>'type' = 'wait' then
        amount := least(greatest(coalesce(nullif(regexp_replace(coalesce(step->>'value', ''), '[^0-9]', '', 'g'), '')::numeric, 0), 0), 90);
        next_delay := next_delay + case step->>'unit'
          when 'דקות' then make_interval(mins => amount::integer)
          when 'ימים' then make_interval(days => amount::integer)
          else make_interval(hours => amount::integer)
        end;
      elsif step->>'type' = 'email' then
        perform private.queue_flow_mail(run.store_id, run.event, run.flow_id, key, next_delay, run.recipient, run.context, step, run.id);
      elsif step->>'type' = 'sms' then
        perform private.queue_flow_sms(run.store_id, run.event, run.flow_id, key, next_delay, run.phone, run.context, step, run.id);
      elsif step->>'type' = 'both' then
        next_delay := greatest(
          private.flow_walk(run, jsonb_build_array(jsonb_build_object('steps', step->'mail', 'path', key || 'm', 'index', 0)), next_delay),
          private.flow_walk(run, jsonb_build_array(jsonb_build_object('steps', step->'phone', 'path', key || 'p', 'index', 0)), next_delay)
        );
      elsif step->>'type' = 'cond' then
        if next_delay > interval '0' then
          insert into private.marketing_waits (run_id, store_id, resume_at, frames)
          values (run.id, run.store_id, now() + next_delay, jsonb_build_array(jsonb_build_object('steps', steps, 'path', base, 'index', cursor_at)) || rest);
          return next_delay;
        end if;
        chosen := case when private.flow_condition_holds(run, step) then 'yes' else 'no' end;
        branched := true;
      elsif step->>'type' = 'ab' then
        percent := case when coalesce(step->>'percent', '') ~ '^[0-9]{1,3}$' then least(greatest((step->>'percent')::integer, 1), 99) else 50 end;
        chosen := case when ((hashtext(run.id::text || ':' || key)::bigint % 100) + 100) % 100 < percent then 'a' else 'b' end;
        branched := true;
      elsif step->>'type' = 'end' then
        return next_delay;
      end if;

      if branched then
        insert into private.marketing_decisions (run_id, store_id, flow_id, step_key, branch)
        values (run.id, run.store_id, run.flow_id, key, chosen)
        on conflict (run_id, step_key) do nothing;
        frames := jsonb_build_array(
          jsonb_build_object('steps', step->chosen, 'path', key || case chosen when 'yes' then 'y' when 'no' then 'n' else chosen end, 'index', 0),
          jsonb_build_object('steps', steps, 'path', base, 'index', cursor_at + 1)
        ) || rest;
        exit;
      end if;
      cursor_at := cursor_at + 1;
    end loop;

    if not branched then
      frames := rest;
    end if;
  end loop;
  return next_delay;
end;
$$;

revoke all on function private.flow_walk(private.marketing_runs, jsonb, interval) from public, anon, authenticated;

create or replace function private.flow_is_on(target_store uuid, wanted_flow text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.store_settings as settings
    cross join lateral jsonb_array_elements(coalesce(settings.marketing->'flows', '[]'::jsonb)) as value
    where settings.store_id = target_store
      and coalesce(value->>'on', 'false') = 'true'
      and value->>'id' = wanted_flow
  );
$$;

revoke all on function private.flow_is_on(uuid, text) from public, anon, authenticated;

create or replace function private.resume_marketing_waits()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  wait private.marketing_waits%rowtype;
  run private.marketing_runs%rowtype;
begin
  for wait in
    select * from private.marketing_waits as due
    where due.status = 'pending' and due.resume_at <= now()
    order by due.resume_at
    limit 500
    for update skip locked
  loop
    select * into run from private.marketing_runs where id = wait.run_id;
    if not found or run.status <> 'active' then
      update private.marketing_waits set status = 'cancelled', error = 'stopped', done_at = now() where id = wait.id;
      continue;
    end if;
    if not private.flow_is_on(run.store_id, run.flow_id) then
      update private.marketing_waits set status = 'cancelled', error = 'flow_off', done_at = now() where id = wait.id;
      continue;
    end if;
    begin
      perform private.flow_walk(run, wait.frames, interval '0');
      update private.marketing_waits set status = 'done', done_at = now() where id = wait.id;
    exception
      when others then
        update private.marketing_waits set status = 'failed', error = left(sqlerrm, 300), done_at = now() where id = wait.id;
    end;
  end loop;
end;
$$;

revoke all on function private.resume_marketing_waits() from public, anon, authenticated;

-- Entering a flow creates one run per customer and event.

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
  run private.marketing_runs%rowtype;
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
    insert into private.marketing_runs (store_id, flow_id, event, ref, contact, mobile, recipient, phone, context)
    values (
      target_store,
      coalesce(flow->>'id', wanted),
      event_name,
      coalesce(context->>'ref', ''),
      recipient,
      coalesce(mobile, ''),
      case when email_ok then recipient else '' end,
      case when sms_ok then mobile else '' end,
      ready
    )
    on conflict on constraint marketing_runs_once do nothing
    returning * into run;
    if found then
      perform private.flow_walk(run, jsonb_build_array(jsonb_build_object('steps', flow->'steps', 'path', '', 'index', 0)), interval '0');
    end if;
  end loop;
end;
$$;

revoke all on function private.dispatch_marketing(uuid, text, jsonb) from public, anon, authenticated;

drop function if exists private.walk_flow_steps(uuid, text, text, jsonb, interval, text, text, jsonb, text);

-- A purchase stops cart and checkout reminders on every channel, including the ones still waiting.

create or replace function private.stop_recovery_flows(target_store uuid, target_order uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  address text;
  mobile_number text;
begin
  select lower(btrim(coalesce(customer.email, ''))), coalesce(private.il_mobile(customer.phone), '')
  into address, mobile_number
  from public.orders as sale
  join public.customers as customer on customer.store_id = sale.store_id and customer.id = sale.customer_id
  where sale.store_id = target_store and sale.id = target_order;
  address := coalesce(address, '');
  mobile_number := coalesce(mobile_number, '');
  if address = '' and mobile_number = '' then
    return;
  end if;
  update private.marketing_jobs as job
  set status = 'cancelled', error = 'ordered'
  where job.store_id = target_store
    and job.status = 'pending'
    and job.event in ('cart', 'checkout')
    and ((address <> '' and (job.contact = address or job.recipient = address)) or (mobile_number <> '' and job.recipient = mobile_number));
  with stopped as (
    update private.marketing_runs as run
    set status = 'stopped', stopped_reason = 'ordered', updated_at = now()
    where run.store_id = target_store
      and run.status = 'active'
      and run.event in ('cart', 'checkout')
      and ((address <> '' and run.contact = address) or (mobile_number <> '' and run.mobile = mobile_number))
    returning run.id
  )
  update private.marketing_waits as wait
  set status = 'cancelled', error = 'ordered', done_at = now()
  where wait.status = 'pending' and wait.run_id in (select id from stopped);
end;
$$;

revoke all on function private.stop_recovery_flows(uuid, uuid) from public, anon, authenticated;

create or replace function private.after_order_paid_stop_recovery()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_table_name = 'payments' then
    if new.status = 'paid' and new.order_id is not null then
      perform private.stop_recovery_flows(new.store_id, new.order_id);
    end if;
  elsif new.financial_status in ('paid', 'partially_refunded')
    and (tg_op = 'INSERT' or old.financial_status is distinct from new.financial_status) then
    perform private.stop_recovery_flows(new.store_id, new.id);
  end if;
  return new;
exception
  when others then
    return new;
end;
$$;

revoke all on function private.after_order_paid_stop_recovery() from public, anon, authenticated;

drop trigger if exists payments_stop_recovery on public.payments;
create trigger payments_stop_recovery
after insert or update of status on public.payments
for each row execute function private.after_order_paid_stop_recovery();

drop trigger if exists orders_stop_recovery on public.orders;
create trigger orders_stop_recovery
after insert or update of financial_status on public.orders
for each row execute function private.after_order_paid_stop_recovery();

-- What the admin sees: how many entered each flow, who is waiting where, and which path they took.

create or replace function public.store_flow_insights(target_store uuid, period_days integer default 30)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  since timestamptz := now() - make_interval(days => least(greatest(coalesce(period_days, 30), 1), 365));
begin
  if not private.can_read_marketing(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'flows', coalesce((
      select jsonb_agg(jsonb_build_object('flowId', grouped.flow_id, 'entered', grouped.entered, 'stopped', grouped.stopped))
      from (
        select run.flow_id, count(*) as entered, count(*) filter (where run.status = 'stopped') as stopped
        from private.marketing_runs as run
        where run.store_id = target_store and run.started_at >= since
        group by run.flow_id
      ) as grouped
    ), '[]'::jsonb),
    'waiting', coalesce((
      select jsonb_agg(jsonb_build_object('flowId', grouped.flow_id, 'stepKey', grouped.step_key, 'count', grouped.amount))
      from (
        select run.flow_id,
               coalesce(wait.frames->0->>'path', '') || ((coalesce(wait.frames->0->>'index', '0'))::integer + 1)::text as step_key,
               count(*) as amount
        from private.marketing_waits as wait
        join private.marketing_runs as run on run.id = wait.run_id
        where wait.store_id = target_store and wait.status = 'pending'
        group by 1, 2
      ) as grouped
    ), '[]'::jsonb),
    'branches', coalesce((
      select jsonb_agg(jsonb_build_object('flowId', grouped.flow_id, 'stepKey', grouped.step_key, 'branch', grouped.branch, 'count', grouped.amount))
      from (
        select decision.flow_id, decision.step_key, decision.branch, count(*) as amount
        from private.marketing_decisions as decision
        where decision.store_id = target_store and decision.decided_at >= since
        group by 1, 2, 3
      ) as grouped
    ), '[]'::jsonb)
  );
end;
$$;

revoke all on function public.store_flow_insights(uuid, integer) from public, anon;
grant execute on function public.store_flow_insights(uuid, integer) to authenticated;

do $cron$
begin
  perform cron.unschedule(job.jobid) from cron.job as job where job.jobname = 'storely-resume-flows';
  perform cron.schedule('storely-resume-flows', '* * * * *', 'select private.resume_marketing_waits()');
end
$cron$;
