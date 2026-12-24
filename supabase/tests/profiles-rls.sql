-- RLS tests for the authenticated profile table.
insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'one@example.test'),
  ('22222222-2222-4222-8222-222222222222', 'two@example.test')
on conflict (id) do nothing;

set role authenticated;
select set_config('request.jwt.claim.sub', '11111111-1111-4111-8111-111111111111', false);
insert into public.profiles(id, email, display_name)
values ('11111111-1111-4111-8111-111111111111', 'one@example.test', 'User One')
on conflict (id) do update set display_name = excluded.display_name;

do $$
declare affected integer;
begin
  if (select count(*) from public.profiles where id = '11111111-1111-4111-8111-111111111111') <> 1 then
    raise exception 'profile owner cannot read own profile';
  end if;
  if (select count(*) from public.profiles where id = '22222222-2222-4222-8222-222222222222') <> 0 then
    raise exception 'profile owner can read another user profile';
  end if;
  update public.profiles set display_name = 'Changed' where id = '22222222-2222-4222-8222-222222222222';
  get diagnostics affected = row_count;
  if affected <> 0 then raise exception 'profile owner changed another user profile'; end if;
  begin
    insert into public.profiles(id, email, display_name)
    values ('22222222-2222-4222-8222-222222222222', 'two@example.test', 'Other');
    raise exception 'profile owner inserted another user profile';
  exception when insufficient_privilege then
    null;
  end;
end;
$$;
reset role;

do $$
begin
  if has_table_privilege('anon', 'public.profiles', 'select')
     or has_table_privilege('anon', 'public.profiles', 'insert')
     or has_table_privilege('authenticated', 'public.profiles', 'delete') then
    raise exception 'profile table grants are too broad';
  end if;
end;
$$;
