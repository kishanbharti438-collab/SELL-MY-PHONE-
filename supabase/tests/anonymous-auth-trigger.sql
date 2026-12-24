-- Verify anonymous Supabase auth does not fail on the email-required profiles table.
begin;

insert into auth.users (id, email, is_anonymous, raw_user_meta_data)
values ('44444444-4444-4444-8444-444444444444', null, true, '{}'::jsonb)
on conflict (id) do nothing;

do $$
begin
  if exists (select 1 from public.profiles where id = '44444444-4444-4444-8444-444444444444') then
    raise exception 'anonymous user unexpectedly received an email profile';
  end if;
end;
$$;

insert into auth.users (id, email, is_anonymous, raw_user_meta_data)
values ('55555555-5555-4555-8555-555555555555', 'regular-user@example.test', false, '{"display_name":"Regular Test"}'::jsonb)
on conflict (id) do nothing;

do $$
begin
  if not exists (
    select 1 from public.profiles
    where id = '55555555-5555-4555-8555-555555555555'
      and email = 'regular-user@example.test'
      and display_name = 'Regular Test'
  ) then
    raise exception 'regular email user profile was not created';
  end if;
end;
$$;

rollback;
