begin;
create table public.customer_request_rate_limits (
  bucket text primary key,
  window_start timestamptz not null default now(),
  hits integer not null default 0 check (hits >= 0)
);
alter table public.customer_request_rate_limits enable row level security;
revoke all on public.customer_request_rate_limits from public, anon, authenticated;
grant select, insert, update, delete on public.customer_request_rate_limits to service_role;

create function public.check_customer_request_rate_limit(ip_digest text, token_digest text, action_name text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  ip_limit integer;
  token_limit integer;
  window_length interval := interval '15 minutes';
  ip_hits integer;
  token_hits integer;
begin
  if ip_digest is null or ip_digest !~ '^[a-f0-9]{64}$' then
    return false;
  end if;
  if token_digest is not null and token_digest !~ '^[a-f0-9]{64}$' then
    return false;
  end if;
  if action_name = 'verify' then
    ip_limit := 30;
    token_limit := 20;
  elsif action_name = 'submit' then
    ip_limit := 10;
    token_limit := 5;
  else
    return false;
  end if;

  delete from public.customer_request_rate_limits where window_start < now() - interval '1 day';

  insert into public.customer_request_rate_limits(bucket, window_start, hits)
  values ('ip:' || action_name || ':' || ip_digest, now(), 1)
  on conflict (bucket) do update set
    hits = case
      when public.customer_request_rate_limits.window_start < now() - window_length then 1
      else public.customer_request_rate_limits.hits + 1
    end,
    window_start = case
      when public.customer_request_rate_limits.window_start < now() - window_length then now()
      else public.customer_request_rate_limits.window_start
    end
  returning hits into ip_hits;

  if ip_hits > ip_limit then
    return false;
  end if;

  if token_digest is null then
    return true;
  end if;

  insert into public.customer_request_rate_limits(bucket, window_start, hits)
  values ('token:' || action_name || ':' || token_digest, now(), 1)
  on conflict (bucket) do update set
    hits = case
      when public.customer_request_rate_limits.window_start < now() - window_length then 1
      else public.customer_request_rate_limits.hits + 1
    end,
    window_start = case
      when public.customer_request_rate_limits.window_start < now() - window_length then now()
      else public.customer_request_rate_limits.window_start
    end
  returning hits into token_hits;

  return token_hits <= token_limit;
end $$;

revoke all on function public.check_customer_request_rate_limit(text, text, text) from public, anon, authenticated;
grant execute on function public.check_customer_request_rate_limit(text, text, text) to service_role;
commit;
