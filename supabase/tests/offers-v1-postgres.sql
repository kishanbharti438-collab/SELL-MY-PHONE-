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
  v_expired uuid;
  v_result jsonb;
begin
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

  v_result := public.decide_customer_offer(
    v_second, 'testrequest_12345', '1234567890', v_hash, 'accepted'
  );
  if v_result->>'status' <> 'accepted' then
    raise exception 'customer acceptance failed';
  end if;

  v_result := public.decide_customer_offer(
    v_second, 'testrequest_12345', '1234567890', v_hash, 'rejected'
  );
  if v_result->>'status' <> 'accepted' then
    raise exception 'a later decision overwrote the first decision';
  end if;

  v_expired := public.create_customer_offer(
    'testrequest_12345', '1234567890', 4000, now() + interval '2 seconds',
    'kishanbharti438@gmail.com'
  );
  perform pg_sleep(2.2);
  perform public.expire_customer_offers('testrequest_12345');

  if (select status from public.customer_offers where id = v_expired) <> 'expired' then
    raise exception 'expired offer was not transitioned to expired';
  end if;
end;
$$;
reset role;

do $$
begin
  if has_table_privilege('anon', 'public.customer_offers', 'select')
     or has_table_privilege('authenticated', 'public.customer_offers', 'select')
     or has_table_privilege('service_role', 'public.customer_offers', 'insert')
     or has_table_privilege('service_role', 'public.customer_offers', 'update')
     or has_table_privilege('service_role', 'public.customer_offer_events', 'select')
     or has_table_privilege('service_role', 'public.customer_offer_events', 'insert') then
    raise exception 'offer table privileges are too broad';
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

  if (select count(*) from public.customer_offer_events where request_id = 'testrequest_12345') < 5 then
    raise exception 'offer event audit trail is incomplete';
  end if;
end;
$$;
