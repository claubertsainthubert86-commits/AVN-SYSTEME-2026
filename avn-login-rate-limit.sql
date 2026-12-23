-- AVN persistent login rate limit — apply once in Supabase SQL Editor.
-- Uses a private service-role-only table and an atomic RPC.
create table if not exists public.avn_login_rate_limits (
  key_hash text primary key check (length(key_hash) = 64),
  failures integer not null default 0 check (failures >= 0),
  blocked_until timestamptz,
  updated_at timestamptz not null default now()
);

alter table public.avn_login_rate_limits enable row level security;
revoke all on table public.avn_login_rate_limits from anon, authenticated, public;
grant all on table public.avn_login_rate_limits to service_role;

create or replace function public.avn_login_rate_limit(p_key_hash text, p_event text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_row public.avn_login_rate_limits%rowtype;
  v_now timestamptz := clock_timestamp();
begin
  if p_key_hash is null or length(p_key_hash) <> 64 or p_event not in ('check','fail','success') then
    raise exception 'invalid rate limit input';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_key_hash, 0));
  if p_event = 'success' then
    delete from public.avn_login_rate_limits where key_hash = p_key_hash;
    return jsonb_build_object('blocked', false, 'retry_after', 0);
  end if;
  select * into v_row from public.avn_login_rate_limits where key_hash = p_key_hash;
  if found and v_row.blocked_until is not null and v_row.blocked_until > v_now then
    return jsonb_build_object('blocked', true, 'retry_after', ceil(extract(epoch from (v_row.blocked_until-v_now)))::integer);
  end if;
  if p_event = 'check' then
    return jsonb_build_object('blocked', false, 'retry_after', 0);
  end if;
  insert into public.avn_login_rate_limits(key_hash, failures, blocked_until, updated_at)
  values (p_key_hash, 1, null, v_now)
  on conflict (key_hash) do update
    set failures = case when public.avn_login_rate_limits.blocked_until is not null and public.avn_login_rate_limits.blocked_until <= v_now then 1 else public.avn_login_rate_limits.failures + 1 end,
        blocked_until = case when (case when public.avn_login_rate_limits.blocked_until is not null and public.avn_login_rate_limits.blocked_until <= v_now then 1 else public.avn_login_rate_limits.failures + 1 end) >= 6 then v_now + interval '15 minutes' else null end,
        updated_at = v_now;
  select * into v_row from public.avn_login_rate_limits where key_hash = p_key_hash;
  return jsonb_build_object('blocked', v_row.blocked_until is not null and v_row.blocked_until > v_now,
                            'retry_after', case when v_row.blocked_until is not null and v_row.blocked_until > v_now then ceil(extract(epoch from (v_row.blocked_until-v_now)))::integer else 0 end);
end;
$$;

revoke all on function public.avn_login_rate_limit(text, text) from public, anon, authenticated;
grant execute on function public.avn_login_rate_limit(text, text) to service_role;

-- Remove expired counters older than 30 days (safe housekeeping).
delete from public.avn_login_rate_limits where updated_at < now() - interval '30 days';
