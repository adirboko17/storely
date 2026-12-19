-- Automations now start from real events: signing up, a new customer, a shipped order and a quiet customer.
-- Quiz answers and the recommended products are kept on the response and can be used in messages.

-- Quiz details

alter table public.store_quiz_responses add column if not exists details jsonb not null default '{}'::jsonb;
alter table public.store_quiz_responses drop constraint if exists store_quiz_responses_details_size;
alter table public.store_quiz_responses
  add constraint store_quiz_responses_details_size check (jsonb_typeof(details) = 'object' and octet_length(details::text) <= 8000);

create or replace function private.clean_quiz_details(raw jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  item jsonb;
  products jsonb := '[]'::jsonb;
  answers jsonb := '[]'::jsonb;
  title text;
  link text;
  question text;
  answer text;
  week text;
begin
  if raw is null or jsonb_typeof(raw) <> 'object' then
    return '{}'::jsonb;
  end if;
  if jsonb_typeof(raw->'products') = 'array' then
    for item in select value from jsonb_array_elements(raw->'products') loop
      exit when jsonb_array_length(products) >= 4;
      continue when jsonb_typeof(item) <> 'object';
      title := left(btrim(regexp_replace(coalesce(item->>'title', ''), '[[:cntrl:]]', '', 'g')), 120);
      link := btrim(coalesce(item->>'path', ''));
      continue when title = '';
      if link !~ '^/[A-Za-z0-9/_.~%-]{0,200}$' then
        link := '';
      end if;
      products := products || jsonb_build_array(jsonb_build_object('title', title, 'path', link));
    end loop;
  end if;
  if jsonb_typeof(raw->'answers') = 'array' then
    for item in select value from jsonb_array_elements(raw->'answers') loop
      exit when jsonb_array_length(answers) >= 12;
      continue when jsonb_typeof(item) <> 'object';
      question := left(btrim(regexp_replace(coalesce(item->>'question', ''), '[[:cntrl:]]', ' ', 'g')), 160);
      answer := left(btrim(regexp_replace(coalesce(item->>'answer', ''), '[[:cntrl:]]', ' ', 'g')), 120);
      continue when question = '' or answer = '';
      answers := answers || jsonb_build_array(jsonb_build_object('question', question, 'answer', answer));
    end loop;
  end if;
  week := coalesce(raw->>'pregnancyWeek', '');
  if jsonb_array_length(products) = 0 and jsonb_array_length(answers) = 0 then
    return '{}'::jsonb;
  end if;
  return jsonb_strip_nulls(jsonb_build_object(
    'products', products,
    'answers', answers,
    'pregnancyWeek', case when week ~ '^[0-9]{1,2}$' and week::integer between 1 and 42 then week::integer end
  ));
end;
$$;

revoke all on function private.clean_quiz_details(jsonb) from public, anon, authenticated;

create or replace function private.quiz_context(target_store uuid, address text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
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

-- Tokens

create or replace function private.fill_mail_tokens(raw text, context jsonb)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  result text := coalesce(raw, '');
  store_url text := coalesce(context->>'storeUrl', '');
  product_path text := coalesce(context->>'quizProductPath', '');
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
  product_path text := coalesce(context->>'quizProductPath', '');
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
  context := private.quiz_context(target_store, context->>'email') || coalesce(context, '{}'::jsonb);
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

-- Saving a quiz: the consent of this submission decides, and it is recorded as coming from the quiz.

drop function if exists public.submit_store_quiz(text, text, text, text, text, jsonb, boolean);

create or replace function public.submit_store_quiz(
  tracking_key text,
  hostname text,
  email text,
  person_name text,
  phone text,
  answers jsonb,
  marketing_consent boolean,
  sms_consent boolean default false,
  details jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  found_store uuid;
  email_key text := lower(btrim(coalesce(email, '')));
  clean_name text := left(btrim(coalesce(person_name, '')), 80);
  phone_key text := left(btrim(coalesce(phone, '')), 40);
  consent_flag boolean := coalesce(marketing_consent, false);
  mobile_key text := '';
  clean_details jsonb := private.clean_quiz_details(details);
  quiz_flow jsonb;
  clean_answers jsonb := '[]'::jsonb;
  answer_item jsonb;
  question_id text;
  choice_id text;
  question_row jsonb;
  seen_questions text := '';
  recent_count integer;
  response_id uuid;
  remembered_id uuid;
begin
  if email_key !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' or octet_length(email_key) > 200 then
    return jsonb_build_object('ok', false, 'reason', 'האימייל לא תקין');
  end if;
  if jsonb_typeof(answers) is distinct from 'array'
    or jsonb_array_length(answers) < 1
    or jsonb_array_length(answers) > 12
    or octet_length(answers::text) > 8000 then
    return jsonb_build_object('ok', false, 'reason', 'התשובות לא תקינות');
  end if;
  found_store := private.resolve_storefront(tracking_key, hostname);
  if found_store is null then
    return jsonb_build_object('ok', false, 'reason', 'החנות לא נמצאה');
  end if;
  select quiz.flow into quiz_flow
  from public.store_quizzes as quiz
  where quiz.store_id = found_store;
  for answer_item in select value from jsonb_array_elements(answers) loop
    if jsonb_typeof(answer_item) is distinct from 'object' then
      return jsonb_build_object('ok', false, 'reason', 'התשובות לא תקינות');
    end if;
    question_id := answer_item->>'questionId';
    choice_id := answer_item->>'choiceId';
    if question_id !~ '^[A-Za-z0-9_-]{1,40}$' or choice_id !~ '^[A-Za-z0-9_-]{1,40}$' then
      return jsonb_build_object('ok', false, 'reason', 'התשובות לא תקינות');
    end if;
    if position(('|' || question_id || '|') in seen_questions) > 0 then
      continue;
    end if;
    question_row := null;
    if quiz_flow is not null then
      select item into question_row
      from jsonb_array_elements(coalesce(quiz_flow->'questions', '[]'::jsonb)) as item
      where item->>'id' = question_id
      limit 1;
      if question_row is not null and not exists (
        select 1
        from jsonb_array_elements(coalesce(question_row->'choices', '[]'::jsonb)) as choice
        where choice->>'id' = choice_id
      ) then
        return jsonb_build_object('ok', false, 'reason', 'התשובות לא תקינות');
      end if;
    end if;
    seen_questions := seen_questions || '|' || question_id || '|';
    clean_answers := clean_answers || jsonb_build_array(jsonb_build_object('questionId', question_id, 'choiceId', choice_id));
    if jsonb_array_length(clean_answers) >= 12 then
      exit;
    end if;
  end loop;
  if jsonb_array_length(clean_answers) < 1 then
    return jsonb_build_object('ok', false, 'reason', 'התשובות לא תקינות');
  end if;
  select count(*) into recent_count
  from public.store_quiz_responses as response
  where response.store_id = found_store
    and response.updated_at > now() - interval '1 minute';
  if recent_count >= 40 then
    return jsonb_build_object('ok', false, 'reason', 'נסו שוב בעוד רגע');
  end if;
  insert into public.store_quiz_responses (store_id, email, name, phone, answers, marketing_consent, details)
  values (found_store, email_key, clean_name, phone_key, clean_answers, consent_flag, clean_details)
  on conflict (store_id, email) do update
  set name = excluded.name,
      phone = excluded.phone,
      answers = excluded.answers,
      details = case when excluded.details = '{}'::jsonb then public.store_quiz_responses.details else excluded.details end,
      marketing_consent = public.store_quiz_responses.marketing_consent or excluded.marketing_consent,
      updated_at = now()
  returning id into response_id;

  select customer.id into remembered_id
  from public.customers as customer
  where customer.store_id = found_store
    and lower(customer.email) = email_key
  order by customer.created_at
  limit 1;

  if consent_flag then
    if coalesce(sms_consent, false) then
      mobile_key := private.il_mobile(phone_key);
    end if;
    if remembered_id is null then
      insert into public.customers (
        store_id, name, email, phone,
        subscribed, email_consent_status, email_consent_at, email_consent_source,
        sms, sms_consent_status, sms_consent_at, sms_consent_source
      )
      values (
        found_store, left(coalesce(nullif(clean_name, ''), email_key), 80), email_key, phone_key,
        true, 'subscribed', now(), 'quiz',
        mobile_key <> '', case when mobile_key <> '' then 'subscribed' else 'unknown' end,
        case when mobile_key <> '' then now() end, case when mobile_key <> '' then 'quiz' else '' end
      )
      returning id into remembered_id;
    else
      update public.customers as customer
      set phone = case when btrim(coalesce(customer.phone, '')) = '' then phone_key else customer.phone end,
          subscribed = true,
          email_consent_status = 'subscribed',
          email_consent_at = case when customer.email_consent_status = 'subscribed' then customer.email_consent_at else now() end,
          email_consent_source = case when customer.email_consent_status = 'subscribed' then customer.email_consent_source else 'quiz' end,
          sms = case when mobile_key <> '' and private.il_mobile(case when btrim(coalesce(customer.phone, '')) = '' then phone_key else customer.phone end) = mobile_key then true else customer.sms end,
          sms_consent_status = case when mobile_key <> '' and private.il_mobile(case when btrim(coalesce(customer.phone, '')) = '' then phone_key else customer.phone end) = mobile_key then 'subscribed' else customer.sms_consent_status end,
          sms_consent_at = case when mobile_key <> '' and customer.sms_consent_status <> 'subscribed' and private.il_mobile(case when btrim(coalesce(customer.phone, '')) = '' then phone_key else customer.phone end) = mobile_key then now() else customer.sms_consent_at end,
          sms_consent_source = case when mobile_key <> '' and customer.sms_consent_status <> 'subscribed' and private.il_mobile(case when btrim(coalesce(customer.phone, '')) = '' then phone_key else customer.phone end) = mobile_key then 'quiz' else customer.sms_consent_source end
      where customer.store_id = found_store
        and customer.id = remembered_id;
    end if;
  end if;

  if remembered_id is not null then
    update public.store_quiz_responses as response
    set customer_id = remembered_id
    where response.id = response_id
      and response.store_id = found_store;
  end if;
  return jsonb_build_object('ok', true);
end;
$$;

revoke all on function public.submit_store_quiz(text, text, text, text, text, jsonb, boolean, boolean, jsonb) from public;
grant execute on function public.submit_store_quiz(text, text, text, text, text, jsonb, boolean, boolean, jsonb) to anon, authenticated;

-- Starting flows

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
    else array[]::text[]
  end;
  if cardinality(wanted) = 0 or not exists (
    select 1
    from public.store_settings as settings
    cross join lateral jsonb_array_elements(coalesce(settings.marketing->'flows', '[]'::jsonb)) as value
    where settings.store_id = target_store
      and coalesce(value->>'on', 'false') = 'true'
      and value->>'trigger' = any (wanted)
      and (event_name <> 'winback' or private.flow_quiet_days(value) = quiet_days)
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
      and (event_name <> 'winback' or private.flow_quiet_days(value) = quiet_days)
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

create or replace function private.flow_quiet_days(flow jsonb)
returns integer
language sql
immutable
set search_path = ''
as $$
  select case
    when coalesce(flow->>'lookback', '') ~ '^[0-9]{1,4}$' and (flow->>'lookback')::integer > 0 then (flow->>'lookback')::integer
    else 30
  end;
$$;

revoke all on function private.flow_quiet_days(jsonb) from public, anon, authenticated;
revoke all on function private.dispatch_marketing(uuid, text, jsonb) from public, anon, authenticated;

-- Only the storefront starts "signed up" and "new customer". Admin edits and imports never do.

create or replace function private.storefront_request()
returns boolean
language sql
stable
set search_path = ''
as $$
  select coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb->>'role', '') = 'anon';
$$;

revoke all on function private.storefront_request() from public, anon, authenticated;

create or replace function private.after_customer_marketing_event()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  person jsonb;
begin
  if not private.storefront_request() or btrim(coalesce(new.email, '')) = '' then
    return null;
  end if;
  person := jsonb_build_object('email', new.email, 'name', coalesce(new.name, ''), 'phone', coalesce(new.phone, ''));
  begin
    if tg_op = 'INSERT' then
      perform private.dispatch_marketing(new.store_id, 'created', person || jsonb_build_object('ref', 'created'));
    end if;
    if (new.email_consent_status = 'subscribed' and (tg_op = 'INSERT' or old.email_consent_status is distinct from 'subscribed'))
      or (new.sms_consent_status = 'subscribed' and (tg_op = 'INSERT' or old.sms_consent_status is distinct from 'subscribed')) then
      perform private.dispatch_marketing(new.store_id, 'subscribed', person || jsonb_build_object('ref', 'subscribed'));
    end if;
  exception
    when others then
      raise warning 'marketing event for customer % failed: %', new.id, sqlerrm;
  end;
  return null;
end;
$$;

revoke all on function private.after_customer_marketing_event() from public, anon, authenticated;

drop trigger if exists customers_marketing_event on public.customers;
create trigger customers_marketing_event
after insert or update of email_consent_status, sms_consent_status on public.customers
for each row execute function private.after_customer_marketing_event();

create or replace function private.after_order_fulfilled()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  person record;
begin
  if new.fulfillment_status is distinct from 'fulfilled' or old.fulfillment_status = 'fulfilled' then
    return null;
  end if;
  select customer.email, customer.name, customer.phone into person
  from public.customers as customer
  where customer.store_id = new.store_id and customer.id = new.customer_id;
  if btrim(coalesce(person.email, '')) = '' then
    return null;
  end if;
  begin
    perform private.dispatch_marketing(new.store_id, 'fulfilled', jsonb_build_object(
      'email', person.email,
      'name', coalesce(person.name, ''),
      'phone', coalesce(person.phone, ''),
      'items', coalesce((
        select string_agg(item.title || ' × ' || item.quantity::text, E'\n' order by item.id)
        from public.order_items as item
        where item.store_id = new.store_id and item.order_id = new.id
      ), ''),
      'total', trim(to_char(new.total, 'FM999999990.00')) || ' ₪',
      'ref', new.order_number::text
    ));
  exception
    when others then
      raise warning 'fulfilled flow for order % failed: %', new.id, sqlerrm;
  end;
  return null;
end;
$$;

revoke all on function private.after_order_fulfilled() from public, anon, authenticated;

drop trigger if exists orders_fulfilled_flow on public.orders;
create trigger orders_fulfilled_flow
after update of fulfillment_status on public.orders
for each row execute function private.after_order_fulfilled();

-- "Didn't buy in X days": once a day, everyone whose last paid order was exactly X days ago.

create or replace function private.dispatch_winbacks()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  wanted record;
  person record;
  today date := (now() at time zone 'Asia/Jerusalem')::date;
begin
  for wanted in
    select distinct settings.store_id, private.flow_quiet_days(value) as days
    from public.store_settings as settings
    cross join lateral jsonb_array_elements(coalesce(settings.marketing->'flows', '[]'::jsonb)) as value
    where coalesce(value->>'on', 'false') = 'true'
      and value->>'trigger' in ('לא קנה X ימים', 'לא קנה 30 יום')
  loop
    for person in
      select customer.email, customer.name, customer.phone, last_sale.id as order_id
      from public.customers as customer
      cross join lateral (
        select sale.id, sale.created_at
        from public.orders as sale
        where sale.store_id = customer.store_id
          and sale.customer_id = customer.id
          and sale.financial_status in ('paid', 'partially_refunded')
        order by sale.created_at desc
        limit 1
      ) as last_sale
      where customer.store_id = wanted.store_id
        and btrim(coalesce(customer.email, '')) <> ''
        and (last_sale.created_at at time zone 'Asia/Jerusalem')::date = today - wanted.days
      limit 2000
    loop
      begin
        perform private.dispatch_marketing(wanted.store_id, 'winback', jsonb_build_object(
          'email', person.email,
          'name', coalesce(person.name, ''),
          'phone', coalesce(person.phone, ''),
          'lookback', wanted.days,
          'ref', 'winback:' || person.order_id::text
        ));
      exception
        when others then
          raise warning 'winback for % failed: %', wanted.store_id, sqlerrm;
      end;
    end loop;
  end loop;
end;
$$;

revoke all on function private.dispatch_winbacks() from public, anon, authenticated;

-- A purchase also ends "didn't buy" flows.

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
    and job.event in ('cart', 'checkout', 'winback')
    and ((address <> '' and (job.contact = address or job.recipient = address)) or (mobile_number <> '' and job.recipient = mobile_number));
  with stopped as (
    update private.marketing_runs as run
    set status = 'stopped', stopped_reason = 'ordered', updated_at = now()
    where run.store_id = target_store
      and run.status = 'active'
      and run.event in ('cart', 'checkout', 'winback')
      and ((address <> '' and run.contact = address) or (mobile_number <> '' and run.mobile = mobile_number))
    returning run.id
  )
  update private.marketing_waits as wait
  set status = 'cancelled', error = 'ordered', done_at = now()
  where wait.status = 'pending' and wait.run_id in (select id from stopped);
end;
$$;

revoke all on function private.stop_recovery_flows(uuid, uuid) from public, anon, authenticated;

-- Campaign SMS can use quiz tokens too.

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

do $$
begin
  if exists (select 1 from cron.job where jobname = 'storely-winback-flows') then
    perform cron.unschedule('storely-winback-flows');
  end if;
  perform cron.schedule('storely-winback-flows', '0 7 * * *', 'select private.dispatch_winbacks()');
end;
$$;
