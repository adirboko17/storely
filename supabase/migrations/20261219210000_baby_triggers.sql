-- "Reached pregnancy week X" and "X days after the birth", from what customers told the checkout, the quiz and event signups.

-- One baby date per customer: the birth date when known, otherwise the due date estimated from the pregnancy week.
-- The most recent thing the customer told us wins.
create or replace function private.customer_baby_dates(target_store uuid)
returns table (email text, baby_date date, born boolean, noted_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  with facts as (
    select lower(btrim(customer.email)) as email, sale.baby_birth_date as baby_date, true as born, sale.created_at as noted_at
    from public.orders as sale
    join public.customers as customer on customer.store_id = sale.store_id and customer.id = sale.customer_id
    where sale.store_id = target_store
      and sale.baby_birth_date is not null
      and btrim(coalesce(customer.email, '')) <> ''
    union all
    select lower(btrim(customer.email)),
           (sale.created_at at time zone 'Asia/Jerusalem')::date + (40 - sale.pregnancy_week) * 7,
           false,
           sale.created_at
    from public.orders as sale
    join public.customers as customer on customer.store_id = sale.store_id and customer.id = sale.customer_id
    where sale.store_id = target_store
      and sale.pregnancy_week between 1 and 42
      and btrim(coalesce(customer.email, '')) <> ''
    union all
    select response.email,
           (response.updated_at at time zone 'Asia/Jerusalem')::date + (40 - (response.details->>'pregnancyWeek')::integer) * 7,
           false,
           response.updated_at
    from public.store_quiz_responses as response
    where response.store_id = target_store
      and coalesce(response.details->>'pregnancyWeek', '') ~ '^[0-9]{1,2}$'
      and (response.details->>'pregnancyWeek')::integer between 1 and 42
    union all
    select lower(btrim(signup.email)),
           coalesce(
             signup.baby_birth_date,
             signup.due_date,
             (signup.created_at at time zone 'Asia/Jerusalem')::date + (40 - signup.pregnancy_week) * 7
           ),
           signup.baby_birth_date is not null,
           signup.created_at
    from public.store_event_registrations as signup
    where signup.store_id = target_store
      and btrim(coalesce(signup.email, '')) <> ''
      and (signup.baby_birth_date is not null or signup.due_date is not null or signup.pregnancy_week between 1 and 42)
  )
  select distinct on (facts.email) facts.email, facts.baby_date, facts.born, facts.noted_at
  from facts
  order by facts.email, facts.noted_at desc;
$$;

revoke all on function private.customer_baby_dates(uuid) from public, anon, authenticated;

create or replace function private.baby_context(target_store uuid, address text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select jsonb_build_object('babyDate', known.baby_date, 'babyBorn', known.born)
    from private.customer_baby_dates(target_store) as known
    where known.email = lower(btrim(coalesce(address, '')))
  ), '{}'::jsonb);
$$;

revoke all on function private.baby_context(uuid, text) from public, anon, authenticated;

-- The week and the age are worked out on the day the message goes out, not the day the flow started.
create or replace function private.baby_tokens(context jsonb)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  baby date;
  today date := (now() at time zone 'Asia/Jerusalem')::date;
  days integer;
  week text := '';
  age text := '';
begin
  if coalesce(context->>'babyDate', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
    return jsonb_build_object('week', '', 'age', '');
  end if;
  baby := (context->>'babyDate')::date;
  days := today - baby;
  if days < 0 then
    week := greatest(1, least(42, 40 - ceil((-days)::numeric / 7)::integer))::text;
  else
    age := case
      when days = 0 then 'יום'
      when days = 1 then 'יום אחד'
      when days < 14 then days || ' ימים'
      when days < 21 then 'שבועיים'
      when days < 60 then (days / 7) || ' שבועות'
      when days < 90 then 'חודשיים'
      when days < 365 then (days / 30) || ' חודשים'
      when days < 730 then 'שנה'
      when days < 1095 then 'שנתיים'
      else (days / 365) || ' שנים'
    end;
  end if;
  return jsonb_build_object('week', week, 'age', age);
end;
$$;

revoke all on function private.baby_tokens(jsonb) from public, anon, authenticated;

create or replace function private.quiz_context(target_store uuid, address text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select private.baby_context(target_store, address) || coalesce((
    select jsonb_build_object(
      'quizProduct', coalesce(response.details->'products'->0->>'title', ''),
      'quizProductPath', coalesce(response.details->'products'->0->>'path', ''),
      'quizProducts', coalesce((
        select string_agg(product->>'title', ', ' order by position)
        from jsonb_array_elements(coalesce(response.details->'products', '[]'::jsonb)) with ordinality as listed (product, position)
      ), ''),
      'quizAnswers', coalesce((
        select string_agg((row_item->>'question') || ': ' || (row_item->>'answer'), E'\n' order by position)
        from jsonb_array_elements(coalesce(response.details->'answers', '[]'::jsonb)) with ordinality as listed (row_item, position)
      ), '')
    )
    from public.store_quiz_responses as response
    where response.store_id = target_store
      and response.email = lower(btrim(coalesce(address, '')))
    limit 1
  ), '{}'::jsonb);
$$;

revoke all on function private.quiz_context(uuid, text) from public, anon, authenticated;

create or replace function private.fill_mail_tokens(raw text, context jsonb)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare
  result text := coalesce(raw, '');
  store_url text := coalesce(context->>'storeUrl', '');
  product_path text := coalesce(context->>'quizProductPath', '');
  baby jsonb := private.baby_tokens(context);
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
  result := replace(result, '{quiz_product}', coalesce(context->>'quizProduct', ''));
  result := replace(result, '{quiz_product_url}', case when store_url <> '' and product_path <> '' then store_url || product_path else store_url end);
  result := replace(result, '{quiz_products}', coalesce(context->>'quizProducts', ''));
  result := replace(result, '{quiz_answers}', coalesce(context->>'quizAnswers', ''));
  result := replace(result, '{pregnancy_week}', baby->>'week');
  result := replace(result, '{baby_age}', baby->>'age');
  result := replace(result, '{unsubscribe_url}', coalesce(context->>'unsubscribeUrl', ''));
  result := replace(result, '{logo_url}', coalesce(context->>'logoUrl', ''));
  return result;
end;
$$;

revoke all on function private.fill_mail_tokens(text, jsonb) from public, anon, authenticated;

create or replace function private.fill_mail_html(raw text, context jsonb)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare
  result text := coalesce(raw, '');
  store_url text := coalesce(context->>'storeUrl', '');
  product_path text := coalesce(context->>'quizProductPath', '');
  baby jsonb := private.baby_tokens(context);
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
  result := replace(result, '{quiz_product}', private.mail_attr(coalesce(context->>'quizProduct', '')));
  result := replace(result, '{quiz_product_url}', private.mail_attr(case when store_url <> '' and product_path <> '' then store_url || product_path else store_url end));
  result := replace(result, '{quiz_products}', private.mail_attr(coalesce(context->>'quizProducts', '')));
  result := replace(result, '{quiz_answers}', replace(private.mail_attr(coalesce(context->>'quizAnswers', '')), E'\n', '<br>'));
  result := replace(result, '{pregnancy_week}', private.mail_attr(baby->>'week'));
  result := replace(result, '{baby_age}', private.mail_attr(baby->>'age'));
  result := replace(result, '{unsubscribe_url}', private.mail_attr(coalesce(context->>'unsubscribeUrl', '')));
  result := replace(result, '{logo_url}', private.mail_attr(coalesce(context->>'logoUrl', '')));
  return result;
end;
$$;

revoke all on function private.fill_mail_html(text, jsonb) from public, anon, authenticated;

-- Starting flows: same as before, plus the two baby events. Each one picks only the flows set to that week or age.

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
  wanted text[];
  quiet_days integer := case when coalesce(context->>'lookback', '') ~ '^[0-9]{1,4}$' then (context->>'lookback')::integer else 0 end;
  timed boolean := event_name in ('winback', 'pregnancy', 'born');
  email_ok boolean;
  sms_ok boolean;
  ready jsonb;
  run private.marketing_runs%rowtype;
begin
  if recipient !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    return;
  end if;
  wanted := case event_name
    when 'paid' then array['הזמנה שולמה']
    when 'checkout' then array['התחיל תשלום ולא סיים']
    when 'cart' then array['הלקוח נטש עגלה']
    when 'fulfilled' then array['הזמנה סופקה']
    when 'subscribed' then array['לקוח נרשם לדיוור']
    when 'created' then array['לקוח חדש נוצר']
    when 'winback' then array['לא קנה X ימים', 'לא קנה 30 יום']
    when 'pregnancy' then array['הגיעה לשבוע הריון']
    when 'born' then array['אחרי הלידה']
    else array[]::text[]
  end;
  if cardinality(wanted) = 0 or not exists (
    select 1
    from public.store_settings as settings
    cross join lateral jsonb_array_elements(coalesce(settings.marketing->'flows', '[]'::jsonb)) as value
    where settings.store_id = target_store
      and coalesce(value->>'on', 'false') = 'true'
      and value->>'trigger' = any (wanted)
      and (not timed or private.flow_quiet_days(value) = quiet_days)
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

  ready := private.marketing_store_context(target_store, coalesce(context->>'host', ''))
    || private.quiz_context(target_store, recipient)
    || context;
  for flow in
    select value
    from public.store_settings as settings
    cross join lateral jsonb_array_elements(coalesce(settings.marketing->'flows', '[]'::jsonb)) as value
    where settings.store_id = target_store
      and coalesce(value->>'on', 'false') = 'true'
      and value->>'trigger' = any (wanted)
      and (not timed or private.flow_quiet_days(value) = quiet_days)
  loop
    insert into private.marketing_runs (store_id, flow_id, event, ref, contact, mobile, recipient, phone, context)
    values (
      target_store,
      coalesce(flow->>'id', wanted[1]),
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

-- Once a day. A due date can move a few days when a customer reports a new week,
-- so a flow never starts twice for the same pregnancy or the same baby.
create or replace function private.dispatch_baby_flows()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  wanted record;
  person record;
  today date := (now() at time zone 'Asia/Jerusalem')::date;
  event_name text;
  target date;
begin
  for wanted in
    select distinct settings.store_id, value->>'trigger' as trigger, private.flow_quiet_days(value) as amount
    from public.store_settings as settings
    cross join lateral jsonb_array_elements(coalesce(settings.marketing->'flows', '[]'::jsonb)) as value
    where coalesce(value->>'on', 'false') = 'true'
      and value->>'trigger' in ('הגיעה לשבוע הריון', 'אחרי הלידה')
  loop
    if wanted.trigger = 'הגיעה לשבוע הריון' then
      if wanted.amount not between 1 and 42 then
        continue;
      end if;
      event_name := 'pregnancy';
      target := today + (40 - wanted.amount) * 7;
    else
      if wanted.amount not between 1 and 1095 then
        continue;
      end if;
      event_name := 'born';
      target := today - wanted.amount;
    end if;
    for person in
      select known.email, known.baby_date, customer.name, customer.phone
      from private.customer_baby_dates(wanted.store_id) as known
      left join lateral (
        select item.name, item.phone from public.customers as item
        where item.store_id = wanted.store_id and lower(btrim(item.email)) = known.email
        order by item.created_at desc
        limit 1
      ) as customer on true
      where known.baby_date = target
        and (event_name = 'born' or not known.born)
        and not exists (
          select 1 from private.marketing_runs as run
          where run.store_id = wanted.store_id
            and run.event = event_name
            and run.contact = known.email
            and run.ref like event_name || ':' || wanted.amount || ':%'
            and run.started_at > now() - interval '300 days'
        )
      limit 2000
    loop
      begin
        perform private.dispatch_marketing(wanted.store_id, event_name, jsonb_build_object(
          'email', person.email,
          'name', coalesce(person.name, ''),
          'phone', coalesce(person.phone, ''),
          'lookback', wanted.amount,
          'ref', event_name || ':' || wanted.amount || ':' || person.baby_date::text
        ));
      exception
        when others then
          raise warning 'baby flow for % failed: %', wanted.store_id, sqlerrm;
      end;
    end loop;
  end loop;
end;
$$;

revoke all on function private.dispatch_baby_flows() from public, anon, authenticated;

do $cron$
begin
  perform cron.unschedule(job.jobid) from cron.job as job where job.jobname = 'storely-baby-flows';
  perform cron.schedule('storely-baby-flows', '30 6 * * *', 'select private.dispatch_baby_flows()');
end
$cron$;

-- How many customers the editor can promise: per day from today, how many reach that day of the pregnancy or of the baby's age.
create or replace function public.store_baby_audience(target_store uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  today date := (now() at time zone 'Asia/Jerusalem')::date;
  result jsonb;
begin
  if not private.can_read_marketing(target_store) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  with known as (
    select * from private.customer_baby_dates(target_store)
  ),
  grouped as (
    select known.baby_date - today as delta, known.born, count(*) as people
    from known
    where known.baby_date - today between -1125 and 300
    group by 1, 2
  )
  select jsonb_build_object(
    'pregnant', (select count(*) from known where not known.born and known.baby_date >= today),
    'born', (select count(*) from known where known.baby_date < today and known.baby_date >= today - 1095),
    'days', coalesce((select jsonb_agg(jsonb_build_object('delta', grouped.delta, 'born', grouped.born, 'count', grouped.people)) from grouped), '[]'::jsonb)
  )
  into result;
  return result;
end;
$$;

revoke all on function public.store_baby_audience(uuid) from public, anon;
grant execute on function public.store_baby_audience(uuid) to authenticated;
