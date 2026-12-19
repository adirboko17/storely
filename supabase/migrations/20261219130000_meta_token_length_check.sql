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
  if length(clean_token) not between 20 and 1000 or clean_token !~ '^[A-Za-z0-9_|.-]+$' then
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
