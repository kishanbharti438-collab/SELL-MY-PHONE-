-- Prevent accidental duplicate offer creation from rapid repeated submissions.
-- Identical request/mobile/amount/expiry submissions within 30 seconds return the
-- already-created active offer instead of superseding it and creating another row.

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
  if p_request_id is null or p_request_id !~ '^[A-Za-z0-9_-]{10,150}$'
     or p_mobile is null or p_mobile !~ '^[0-9]{10}$'
     or p_amount_inr is null or p_amount_inr < 1 or p_amount_inr > 1000000
     or p_expires_at is null or p_expires_at <= now()
     or p_expires_at > now() + interval '30 days'
     or coalesce(lower(p_admin_email), '') <> 'kishanbharti438@gmail.com' then
    raise exception 'invalid offer details';
  end if;

  if not exists (
    select 1 from public.customer_requests_private cr
    where cr.request_id = p_request_id and cr.mobile = p_mobile
  ) then
    raise exception 'request not found';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_request_id, 0));

  -- A quick retry with identical offer details returns the existing active offer.
  select id into v_offer_id
  from public.customer_offers
  where request_id = p_request_id
    and mobile = p_mobile
    and amount_inr = p_amount_inr
    and status = 'sent'
    and created_at >= now() - interval '30 seconds'
    and expires_at between p_expires_at - interval '10 seconds'
                       and p_expires_at + interval '10 seconds'
  order by created_at desc
  limit 1;

  if v_offer_id is not null then
    return v_offer_id;
  end if;

  for v_old in
    update public.customer_offers
      set status = 'expired'
      where request_id = p_request_id and status = 'sent' and expires_at <= now()
      returning id
  loop
    insert into public.customer_offer_events(offer_id, request_id, event_type, actor_type)
    values (v_old.id, p_request_id, 'offer_expired', 'system');
  end loop;

  for v_old in
    update public.customer_offers
      set status = 'superseded'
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
