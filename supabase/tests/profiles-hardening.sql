-- Verify profile hardening: least-privilege grants, owner-only RLS, one signup trigger.
do $$
declare
  trigger_count integer;
  profile_count integer;
begin
  if has_table_privilege('anon', 'public.profiles', 'select')
     or has_table_privilege('anon', 'public.profiles', 'insert')
     or has_table_privilege('authenticated', 'public.profiles', 'delete')
     or has_table_privilege('authenticated', 'public.profiles', 'truncate')
     or has_table_privilege('authenticated', 'public.profiles', 'references')
     or has_table_privilege('authenticated', 'public.profiles', 'trigger')
     or has_table_privilege('service_role', 'public.profiles', 'select') then
    raise exception 'profile table grants are broader than required';
  end if;

  if not has_table_privilege('authenticated', 'public.profiles', 'select')
     or not has_table_privilege('authenticated', 'public.profiles', 'insert')
     or not has_table_privilege('authenticated', 'public.profiles', 'update') then
    raise exception 'authenticated role is missing required profile privileges';
  end if;

  if has_function_privilege('anon', 'public.handle_new_auth_user()', 'execute')
     or has_function_privilege('authenticated', 'public.handle_new_auth_user()', 'execute')
     or has_function_privilege('service_role', 'public.handle_new_auth_user()', 'execute') then
    raise exception 'signup trigger function is directly executable by API roles';
  end if;

  if to_regprocedure('public.handle_new_user()') is not null
     and (has_function_privilege('anon', 'public.handle_new_user()', 'execute')
       or has_function_privilege('authenticated', 'public.handle_new_user()', 'execute')) then
    raise exception 'legacy signup trigger function remains exposed';
  end if;

  select count(*) into trigger_count
  from pg_trigger t
  join pg_class c on c.oid = t.tgrelid
  join pg_namespace n on n.oid = c.relnamespace
  where not t.tgisinternal
    and n.nspname = 'auth'
    and c.relname = 'users'
    and t.tgname in ('on_auth_user_created', 'on_auth_user_created_profile');

  if trigger_count <> 1 then
    raise exception 'expected exactly one profile signup trigger, found %', trigger_count;
  end if;

  if exists (
    select 1 from pg_policies
    where schemaname = 'public'
      and tablename = 'profiles'
      and (roles @> array['anon']::name[] or roles @> array['public']::name[])
  ) then
    raise exception 'profiles contains an anon or PUBLIC policy';
  end if;
end;
$$;

-- Prove the retained trigger creates the profile row.
insert into auth.users (id, email, raw_user_meta_data)
values (
  '33333333-3333-4333-8333-333333333333',
  'trigger-check@example.test',
  '{"display_name":"Trigger Check"}'::jsonb
)
on conflict (id) do nothing;

do $$
begin
  if not exists (
    select 1 from public.profiles
    where id = '33333333-3333-4333-8333-333333333333'
      and email = 'trigger-check@example.test'
      and display_name = 'Trigger Check'
  ) then
    raise exception 'signup trigger did not create the expected profile';
  end if;
end;
$$;
