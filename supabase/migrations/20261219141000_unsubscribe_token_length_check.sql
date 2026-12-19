create or replace function private.read_unsubscribe_token(token text)
returns table (found_store uuid, found_address text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  raw text;
  store_part text;
  address_part text;
begin
  if length(coalesce(token, '')) not between 73 and 653
     or coalesce(token, '') !~ '^[0-9a-f]+\.[0-9a-f]{32}$' then
    return;
  end if;
  begin
    raw := convert_from(decode(split_part(token, '.', 1), 'hex'), 'UTF8');
  exception
    when others then
      return;
  end;
  if raw !~ '^[0-9a-f-]{36}:[^@[:space:]]+@[^@[:space:]]+$' then
    return;
  end if;
  store_part := left(raw, 36);
  address_part := substr(raw, 38);
  begin
    found_store := store_part::uuid;
  exception
    when others then
      return;
  end;
  if private.unsubscribe_token(found_store, address_part) is distinct from token then
    found_store := null;
    return;
  end if;
  found_address := address_part;
  return next;
end;
$$;

revoke all on function private.read_unsubscribe_token(text) from public, anon, authenticated;
