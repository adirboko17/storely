-- Crawlers asking for files (robots.txt, sitemap.xml, wp-login.php...) are not shoppers.
-- Oli used to record a page view on every server render, so bots without cookies
-- became one new session per request; drop that history and rebuild the hourly totals.

do $$
declare
  definition text;
  anchor text := E'  visit := private.classify_visit(referrer, utm_source, utm_medium);\n';
begin
  select pg_get_functiondef(p.oid)
  into definition
  from pg_proc as p
  join pg_namespace as n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.proname = 'record_storefront_event';

  if position(anchor in definition) = 0 then
    raise exception 'record_storefront_event anchor not found';
  end if;

  execute replace(
    definition,
    anchor,
    E'  if event_name = ''page_view''\n'
    || E'    and clean_path ~* ''(\\.(txt|xml|json|php|aspx?|env|js|map|ico|cgi|ini|bak|sql|ya?ml|gz|zip)$|^/(wp-|\\.well-known|cgi-bin))'' then\n'
    || E'    return jsonb_build_object(''ok'', false);\n'
    || E'  end if;\n'
    || anchor
  );
end;
$$;

create temporary table bot_sessions on commit drop as
select session.id
from public.storefront_sessions as session
where session.store_id = '27027a78-4e5b-43c8-b064-a43e8603e172'
  and session.converted_at is null
  and not exists (
    select 1
    from public.storefront_events as event
    where event.session_id = session.id
      and event.name <> 'page_view'
  )
  and (
    coalesce(session.country, '') <> 'IL'
    or exists (
      select 1
      from public.storefront_events as event
      where event.session_id = session.id
        and event.path ~* '(\.(txt|xml|json|php|aspx?|env|js|map|ico|cgi|ini|bak|sql|ya?ml|gz|zip)$|^/(wp-|\.well-known|cgi-bin))'
    )
  );

delete from public.storefront_events
where session_id in (select id from bot_sessions);

delete from public.storefront_sessions
where id in (select id from bot_sessions);

delete from public.storefront_traffic_hours
where store_id = '27027a78-4e5b-43c8-b064-a43e8603e172';

insert into public.storefront_traffic_hours (store_id, hour, page_views, purchases, sales)
select
  event.store_id,
  date_trunc('hour', event.occurred_at),
  count(*) filter (where event.name = 'page_view'),
  count(*) filter (where event.name = 'purchase'),
  coalesce(sum(event.amount) filter (where event.name = 'purchase'), 0)
from public.storefront_events as event
where event.store_id = '27027a78-4e5b-43c8-b064-a43e8603e172'
  and event.name in ('page_view', 'purchase')
group by 1, 2;
