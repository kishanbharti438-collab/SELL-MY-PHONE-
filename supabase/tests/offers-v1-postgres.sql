-- PostgreSQL integration checks for the isolated offers migration.
insert into public.customer_requests_private
  (request_id, mobile, customer_uid, pin_hash, safe_payload)
values
  ('testrequest_12345', '1234567890', 'test-user',
   encode(digest('test-pepper:1234567890:123456', 'sha256'), 'hex'),
   '{"model":"Test handset"}'::jsonb);

-- Exercise the RPCs using the same database role as the Edge Function.
set role service_role;
do $$
declare
  v_hash text := encode(digest('test-pepper:1234567890:123456', 'sha256'), 'hex');
  v_first uuid;
  v_second uuid;
begin
  if (select count(*) from public.customer_requests_private
      where request_id = 'testrequest_12345' and mobile = '1234567890') <> 1 then
    raise exception 'service_role cannot read the private request record';
  end if;

  insert into public.customer_requests_private
    (request_id, mobile, customer_uid, pin_hash, safe_payload)
  values
    ('testrequest_67890', '1234567891', 'test-user-2',
     encode(digest('test-pepper:1234567891:123456', 'sha256'), 'hex'),
     '{"model":"Second test handset"}'::jsonb)
  on conflict (request_id) do update
    set safe_payload = excluded.safe_payload;

  update public.customer_requests_private
    set updated_at = now()
    where request_id = 'testrequest_67890';

  v_first := public.create_customer_offer(
    'testrequest_12345', '1234567890', 5000, now() + interval '7 days',
    'kishanbharti438@gmail.com'
  );
  v_second := public.create_customer_offer(
    'testrequest_12345', '1234567890', 4500, now() + interval '7 days',
    'kishanbharti438@gmail.com'
  );

  if (select status from public.customer_offers where id = v_first) <> 'superseded' then
    raise exception 'previous active offer was not superseded';
  end if;

  if (select count(*) from public.customer_offers where id = v_second and status = 'sent') <> 1 then
    raise exception 'new offer was not created as active';
  end if;

  perform public.decide_customer_offer(
    v_second, 'testrequest_12345', '1234567890', v_hash, 'accepted'
  );
  if (select status from public.customer_offers where id = v_second) <> 'accepted' then
    raise exception 'customer acceptance failed';
  end if;

  perform public.decide_customer_offer(
    v_second, 'testrequest_12345', '1234567890', v_hash, 'rejected'
  );
  if (select status from public.customer_offers where id = v_second) <> 'accepted' then
    raise exception 'a later decision overwrote the first decision';
  end if;
end;
$$;
reset role;

-- Use separate transactions because PostgreSQL now() is fixed at transaction start.
set role service_role;
do $expire$
begin
  perform public.create_customer_offer(
    'testrequest_12345', '1234567890', 4000, now() + interval '1 second',
    'kishanbharti438@gmail.com'
  );
end;
$expire$;
reset role;
select pg_sleep(1.2);
select public.expire_customer_offers('testrequest_12345');

do $$
begin
  if (select count(*) from public.customer_offers
      where request_id = 'testrequest_12345' and status = 'expired') <> 1 then
    raise exception 'expired offer was not transitioned to expired';
  end if;

  if has_table_privilege('anon', 'public.customer_offers', 'select')
     or has_table_privilege('authenticated', 'public.customer_offers', 'select')
     or has_table_privilege('service_role', 'public.customer_offers', 'insert')
     or has_table_privilege('service_role', 'public.customer_offers', 'update')
     or has_table_privilege('service_role', 'public.customer_offer_events', 'select')
     or has_table_privilege('service_role', 'public.customer_offer_events', 'insert') then
    raise exception 'offer table privileges are too broad';
  end if;

  if not has_table_privilege('service_role', 'public.customer_requests_private', 'select')
     or not has_table_privilege('service_role', 'public.customer_requests_private', 'insert')
     or not has_table_privilege('service_role', 'public.customer_requests_private', 'update')
     or has_table_privilege('anon', 'public.customer_requests_private', 'select')
     or has_table_privilege('authenticated', 'public.customer_requests_private', 'select') then
    raise exception 'private request table grants are incorrect';
  end if;

  if not has_table_privilege('service_role', 'public.customer_offers', 'select')
     or not has_function_privilege('service_role',
       'public.create_customer_offer(text,text,integer,timestamp with time zone,text)', 'execute')
     or not has_function_privilege('service_role',
       'public.decide_customer_offer(uuid,text,text,text,text)', 'execute')
     or not has_function_privilege('service_role',
       'public.expire_customer_offers(text)', 'execute') then
    raise exception 'service_role is missing required read/RPC privileges';
  end if;

  if has_function_privilege('anon',
       'public.create_customer_offer(text,text,integer,timestamp with time zone,text)', 'execute')
     or has_function_privilege('authenticated',
       'public.decide_customer_offer(uuid,text,text,text,text)', 'execute') then
    raise exception 'untrusted role can execute a privileged offer RPC';
  end if;

  if (select count(*) from public.customer_offer_events where request_id = 'testrequest_12345') < 6 then
    raise exception 'offer event audit trail is incomplete';
  end if;
end;
$$;
