-- Sell My Phone: additive offer/decision workflow.
-- Does not alter Requests, customer_requests_private, existing functions, or existing RLS policies.

create table if not exists public.customer_offers (
  id uuid primary key default gen_random_uuid(),
  request_id text not null check (request_id ~ '^[A-Za-z0-9_-]{10,150}
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id is null or p_request_id !~ '^[A-Za-z0-9_-]{10,150}
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_request_id, 0));

  for v_old in
    update public.customer_offers set status = 'expired'
    where request_id = p_request_id and status = 'sent' and expires_at <= now()
    returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, p_request_id, 'offer_expired', 'system');
  end loop;

  for v_old in
    update public.customer_offers set status = 'superseded'
    where request_id = p_request_id and status = 'sent' and expires_at > now()
    returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_request_id is null or p_request_id !~ '^[A-Za-z0-9_-]{10,150}

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $
declare
  v_count integer := 0;
  v_old record;
begin
  if p_request_id is null or p_request_id !~ '^[A-Za-z0-9_-]{10,150}
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_mobile is null or p_mobile !~ '^[0-9]{10}
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_amount_inr is null or p_amount_inr <= 0
     or p_expires_at is null or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or coalesce(lower(p_admin_email), '') <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_mobile is null or p_mobile !~ '^[0-9]{10}

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_mobile is null or p_mobile !~ '^[0-9]{10}
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_amount_inr is null or p_amount_inr <= 0
     or p_expires_at is null or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or coalesce(lower(p_admin_email), '') <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_pin_hash is null or p_pin_hash !~ '^[0-9a-f]{64}

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_mobile is null or p_mobile !~ '^[0-9]{10}
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_amount_inr is null or p_amount_inr <= 0
     or p_expires_at is null or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or coalesce(lower(p_admin_email), '') <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_mobile is null or p_mobile !~ '^[0-9]{10}
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_amount_inr is null or p_amount_inr <= 0
     or p_expires_at is null or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or coalesce(lower(p_admin_email), '') <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
 then
    raise exception 'invalid request id';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_mobile is null or p_mobile !~ '^[0-9]{10}
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_amount_inr is null or p_amount_inr <= 0
     or p_expires_at is null or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or coalesce(lower(p_admin_email), '') <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_mobile is null or p_mobile !~ '^[0-9]{10}

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_mobile is null or p_mobile !~ '^[0-9]{10}
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_amount_inr is null or p_amount_inr <= 0
     or p_expires_at is null or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or coalesce(lower(p_admin_email), '') <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_pin_hash is null or p_pin_hash !~ '^[0-9a-f]{64}

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_mobile is null or p_mobile !~ '^[0-9]{10}
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_amount_inr is null or p_amount_inr <= 0
     or p_expires_at is null or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or coalesce(lower(p_admin_email), '') <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_mobile is null or p_mobile !~ '^[0-9]{10}
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;

     or p_amount_inr is null or p_amount_inr <= 0
     or p_expires_at is null or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or coalesce(lower(p_admin_email), '') <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
),
  mobile text not null check (mobile ~ '^[0-9]{10}$'),
  amount_inr integer not null check (amount_inr > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'sent'
    check (status in ('sent','accepted','rejected','expired','superseded')),
  expires_at timestamptz not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decision_source text,
  constraint customer_offers_decision_check check (
    (status in ('accepted','rejected') and decided_at is not null)
    or (status not in ('accepted','rejected') and decided_at is null)
  )
);
create index if not exists customer_offers_request_created_idx
  on public.customer_offers(request_id, created_at desc);
create index if not exists customer_offers_mobile_created_idx
  on public.customer_offers(mobile, created_at desc);

create table if not exists public.customer_offer_events (
  id bigint generated always as identity primary key,
  offer_id uuid not null references public.customer_offers(id),
  request_id text not null,
  event_type text not null check (event_type in ('offer_sent','offer_accepted','offer_rejected','offer_expired','offer_superseded')),
  actor_type text not null check (actor_type in ('admin','customer','system')),
  actor_ref text,
  event_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists customer_offer_events_offer_idx
  on public.customer_offer_events(offer_id, created_at);

alter table public.customer_offers enable row level security;
alter table public.customer_offer_events enable row level security;
revoke all on public.customer_offers from anon, authenticated;
revoke all on public.customer_offer_events from anon, authenticated;

create or replace function public.create_customer_offer(
  p_request_id text,
  p_mobile text,
  p_amount_inr integer,
  p_expires_at timestamptz,
  p_admin_email text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer_id uuid;
  v_old record;
begin
  if p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr <= 0
     or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or lower(p_admin_email) <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  -- Ensure the request is registered to this mobile before issuing an offer.
  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
      where request_id = p_request_id and status = 'sent'
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref)
    values (v_old.id, p_request_id, 'offer_superseded', 'system', 'new_offer');
  end loop;

  insert into public.customer_offers(request_id, mobile, amount_inr, expires_at, created_by)
  values (p_request_id, p_mobile, p_amount_inr, p_expires_at, lower(p_admin_email))
  returning id into v_offer_id;

  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type, actor_ref, event_data)
  values (v_offer_id, p_request_id, 'offer_sent', 'admin', lower(p_admin_email),
          jsonb_build_object('amount_inr', p_amount_inr, 'expires_at', p_expires_at));
  return v_offer_id;
end;
$$;

create or replace function public.decide_customer_offer(
  p_offer_id uuid,
  p_request_id text,
  p_mobile text,
  p_pin_hash text,
  p_decision text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.customer_offers%rowtype;
begin
  if p_decision not in ('accepted','rejected') then
    raise exception 'invalid decision';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id
      and cr.mobile = p_mobile
      and cr.pin_hash = p_pin_hash
  ) then
    raise exception 'request not found';
  end if;

  select * into v_offer
  from public.customer_offers
  where id = p_offer_id and request_id = p_request_id and mobile = p_mobile
  for update;

  if not found then raise exception 'offer not found'; end if;
  if v_offer.status = 'sent' and v_offer.expires_at <= now() then
    update public.customer_offers set status = 'expired' where id = p_offer_id;
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id, 'offer_expired', 'system');
    return jsonb_build_object('status','expired');
  end if;
  if v_offer.status <> 'sent' then
    return jsonb_build_object('status',v_offer.status,'already_decided',true);
  end if;

  update public.customer_offers
    set status = p_decision, decided_at = now(), decision_source = 'customer'
    where id = p_offer_id;
  insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (p_offer_id, p_request_id,
      case when p_decision = 'accepted' then 'offer_accepted' else 'offer_rejected' end,
      'customer');
  return jsonb_build_object('status',p_decision,'decided_at',now());
end;
$$;

create or replace function public.expire_customer_offers(p_request_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
  v_old record;
begin
  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id, request_id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, v_old.request_id, 'offer_expired', 'system');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.create_customer_offer(text,text,integer,timestamptz,text) from public, anon, authenticated;
revoke all on function public.decide_customer_offer(uuid,text,text,text,text) from public, anon, authenticated;
revoke all on function public.expire_customer_offers(text) from public, anon, authenticated;
grant execute on function public.create_customer_offer(text,text,integer,timestamptz,text) to service_role;
grant execute on function public.decide_customer_offer(uuid,text,text,text,text) to service_role;
grant execute on function public.expire_customer_offers(text) to service_role;
