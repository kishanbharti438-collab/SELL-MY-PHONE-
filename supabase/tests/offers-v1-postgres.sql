-- PostgreSQL integration checks for the isolated offers migration.
insert into public.customer_requests_private
  (request_id, mobile, customer_uid, pin_hash, safe_payload)
values
  ('testrequest_12345', '1234567890', 'test-user',
   encode(digest('test-pepper:1234567890:123456', 'sha256'), 'hex'),
   '{"model":"Test handset"}'::jsonb);

-- Exercise the RPCs using the same database role as the Edge Function.
set role service_role;
do $main$
declare
  v_hash text := encode(digest('test-pepper:1234567890:123456', 'sha256'), 'hex');
  v_first uuid;
  v_second uuid;
  v_duplicate uuid;
  v_result jsonb;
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
  v_duplicate := public.create_customer_offer(
    'testrequest_12345', '1234567890', 4500, now() + interval '7 days',
    'kishanbharti438@gmail.com'
  );
  if v_duplicate <> v_second then
    raise exception 'rapid duplicate offer submission created a second offer';
  end if;
  if (select count(*) from public.customer_offers
      where request_id = 'testrequest_12345' and status = 'sent') <> 1 then
    raise exception 'rapid duplicate submission left multiple active offers';
  end if;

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

  v_result := public.decide_customer_offer(
    v_first, 'testrequest_12345', '1234567890', v_hash, 'accepted'
  );
  if v_result->>'status' <> 'superseded' then
    raise exception 'a superseded offer was allowed to change';
  end if;

  begin
    perform public.decide_customer_offer(
      v_second, 'testrequest_12345', '1234567890', repeat('f', 64), 'rejected'
    );
    raise exception 'wrong PIN hash was accepted';
  exception when others then
    if sqlerrm <> 'request not found' then raise; end if;
  end;

  begin
    perform public.decide_customer_offer(
      v_second, 'testrequest_12345', '1234567891', v_hash, 'rejected'
    );
    raise exception 'mobile mismatch was accepted';
  exception when others then
    if sqlerrm <> 'request not found' then raise; end if;
  end;

  begin
    perform public.create_customer_offer(
      'testrequest_12345', '1234567890', 0, now() + interval '7 days',
      'kishanbharti438@gmail.com'
    );
    raise exception 'zero amount was accepted';
  exception when others then
    if sqlerrm <> 'invalid offer details' then raise; end if;
  end;

  begin
    perform public.create_customer_offer(
      'testrequest_12345', '1234567890', 1000001, now() + interval '7 days',
      'kishanbharti438@gmail.com'
    );
    raise exception 'amount above one million was accepted';
  exception when others then
    if sqlerrm <> 'invalid offer details' then raise; end if;
  end;

  begin
    perform public.create_customer_offer(
      'missingrequest_12345', '1234567890', 1000, now() + interval '7 days',
      'kishanbharti438@gmail.com'
    );
    raise exception 'unknown request was accepted';
  exception when others then
    if sqlerrm <> 'request not found' then raise; end if;
  end;
end;
$main$;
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

set role service_role;
do $expiredecision$
declare
  v_expired_id uuid;
  v_hash text := encode(digest('test-pepper:1234567890:123456', 'sha256'), 'hex');
  v_result jsonb;
begin
  select id into v_expired_id from public.customer_offers
    where request_id = 'testrequest_12345' and status = 'expired'
    order by created_at desc limit 1;
  v_result := public.decide_customer_offer(
    v_expired_id, 'testrequest_12345', '1234567890', v_hash, 'accepted'
  );
  if v_result->>'status' <> 'expired' then
    raise exception 'expired offer was allowed to be accepted';
  end if;
end;
$expiredecision$;
reset role;

do $assert$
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
$assert$;
