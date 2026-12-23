-- Sell My Phone: private customer lookup records
create table if not exists public.customer_requests_private (
  request_id text primary key,
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  customer_uid text not null,
  pin_hash text not null,
  safe_payload jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
create index if not exists customer_requests_private_mobile_idx
  on public.customer_requests_private (mobile);

create table if not exists public.customer_lookup_limits (
  lookup_key text primary key,
  window_started_at timestamptz not null default now(),
  attempts integer not null default 0
);

alter table public.customer_requests_private enable row level security;
alter table public.customer_lookup_limits enable row level security;
revoke all on public.customer_requests_private from anon, authenticated;
revoke all on public.customer_lookup_limits from anon, authenticated;

create or replace function public.consume_customer_lookup(p_lookup_key text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_started timestamptz;
  v_attempts integer;
begin
  insert into public.customer_lookup_limits(lookup_key, window_started_at, attempts)
  values (p_lookup_key, now(), 1)
  on conflict (lookup_key) do update
  set window_started_at = case
        when public.customer_lookup_limits.window_started_at < now() - interval '15 minutes'
        then now() else public.customer_lookup_limits.window_started_at end,
      attempts = case
        when public.customer_lookup_limits.window_started_at < now() - interval '15 minutes'
        then 1 else public.customer_lookup_limits.attempts + 1 end
  returning window_started_at, attempts into v_started, v_attempts;
  return v_attempts <= 5;
end;
$$;
revoke all on function public.consume_customer_lookup(text) from public, anon, authenticated;
grant execute on function public.consume_customer_lookup(text) to service_role;
