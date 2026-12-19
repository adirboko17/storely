-- Checkout can save a baby birth date that is still ahead, such as a due date.
-- A future date is treated as not yet born for pregnancy automations.

do $patch$
declare
  src text;
begin
  src := pg_get_functiondef('public.place_storefront_order(text,text,text,jsonb,text,text,text,text,text,text,text,text,text,text,text,integer,date,text,text,boolean)'::regprocedure);
  src := replace(src, chr(13), '');
  if position('baby_birth <= current_date + 366' in src) > 0 then
    return;
  end if;
  if position('baby_birth <= current_date then baby_birth' in src) = 0 then
    raise exception 'place_storefront_order birth check moved';
  end if;
  src := replace(src, 'baby_birth <= current_date then baby_birth', 'baby_birth <= current_date + 366 then baby_birth');
  execute src;
end
$patch$;

do $patch$
declare
  src text;
begin
  src := pg_get_functiondef('public.record_storefront_checkout(text,text,text,integer,date,text,text,boolean)'::regprocedure);
  src := replace(src, chr(13), '');
  if position('baby_birth > current_date + 366' in src) > 0 then
    return;
  end if;
  if position('baby_birth > current_date then' in src) = 0 then
    raise exception 'record_storefront_checkout birth check moved';
  end if;
  src := replace(src, 'baby_birth > current_date then', 'baby_birth > current_date + 366 then');
  execute src;
end
$patch$;

create or replace function private.customer_baby_dates(target_store uuid)
returns table (email text, baby_date date, born boolean, noted_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  with facts as (
    select lower(btrim(customer.email)) as email,
           sale.baby_birth_date as baby_date,
           sale.baby_birth_date <= (now() at time zone 'Asia/Jerusalem')::date as born,
           sale.created_at as noted_at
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

notify pgrst, 'reload schema';
