-- Anonymous auth users must not access the email profiles table.
begin;

insert into auth.users (id, email, is_anonymous, raw_user_meta_data)
values ('66666666-6666-4666-8666-666666666666', null, true, '{}'::jsonb)
on conflict (id) do nothing;

insert into auth.users (id, email, is_anonymous, raw_user_meta_data)
values ('77777777-7777-4777-8777-777777777777', 'profile-owner@example.test', false, '{}'::jsonb)
on conflict (id) do nothing;

set local role authenticated;
select set_config('request.jwt.claim.sub', '66666666-6666-4666-8666-666666666666', true);
select set_config('request.jwt.claims', '{"sub":"66666666-6666-4666-8666-666666666666","role":"authenticated","is_anonymous":true}', true);

do $$
declare affected integer;
begin
  if (select count(*) from public.profiles) <> 0 then
    raise exception 'anonymous user read profiles';
  end if;
  begin
    insert into public.profiles(id,email,display_name)
    values ('66666666-6666-4666-8666-666666666666','fake@example.test','Anonymous');
    raise exception 'anonymous user inserted profile';
  exception when insufficient_privilege then
    null;
  end;
end;
$$;

reset role;
rollback;
