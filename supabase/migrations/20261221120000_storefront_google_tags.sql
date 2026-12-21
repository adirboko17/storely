-- Google Tag Manager, Google Analytics 4, Google Ads, and custom code for the storefront.
-- The ids, events, and code stay in store_settings.marketing.connected.{gtm,ga4,gads,code}.
-- All of it ends up in the public page anyway, so storefront_shop returns it as is.

-- GA4 event checkboxes are stored as indexes 0..4, the same order as the Meta events.
create or replace function private.store_google_config(target_store uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'gtm', case when connected->'gtm'->>'id' ~ '^GTM-[A-Z0-9]{4,10}$' then connected->'gtm'->>'id' end,
    'ga4', case when connected->'ga4'->>'id' ~ '^G-[A-Z0-9]{6,12}$' then jsonb_build_object(
      'id', connected->'ga4'->>'id',
      'events', coalesce((
        select jsonb_agg(names.name order by names.ord)
        from unnest(array['page_view', 'view_item', 'add_to_cart', 'begin_checkout', 'purchase']) with ordinality as names(name, ord)
        where jsonb_typeof(connected->'ga4'->'events') <> 'array'
           or exists (
             select 1
             from jsonb_array_elements_text(connected->'ga4'->'events') as picked(value)
             where picked.value = (names.ord - 1)::text
           )
      ), '[]'::jsonb)
    ) end,
    'gads', case when connected->'gads'->>'id' ~ '^AW-[0-9]{6,12}$' then connected->'gads'->>'id' end,
    'code', case when btrim(coalesce(connected->'code'->>'head', '')) <> '' or btrim(coalesce(connected->'code'->>'body', '')) <> '' then jsonb_build_object(
      'head', left(coalesce(connected->'code'->>'head', ''), 20000),
      'body', left(coalesce(connected->'code'->>'body', ''), 20000)
    ) end,
    'currency', coalesce(settings.currency, 'ILS')
  )
  from public.store_settings as settings
  cross join lateral (select coalesce(settings.marketing->'connected', '{}'::jsonb) as connected) as picked
  where settings.store_id = target_store;
$$;

revoke all on function private.store_google_config(uuid) from public, anon, authenticated;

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
    'tracking', jsonb_build_object(
      'meta', private.store_meta_config(found_store),
      'google', private.store_google_config(found_store)
    )
  );
end;
$$;
