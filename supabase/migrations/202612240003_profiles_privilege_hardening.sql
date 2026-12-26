-- Harden the existing profile table and consolidate auth signup handling.
-- This migration is safe to re-run and does not delete profile rows.

begin;

-- Only signed-in users need profile CRUD (subject to owner-only RLS policies).
revoke all on table public.profiles from public, anon, authenticated, service_role;
grant select, insert, update on table public.profiles to authenticated;

-- Rebuild the small, known profile policy set so no PUBLIC/anon policy survives.
do $$
declare
  p record;
begin
  for p in
    select policyname
    from pg_policies
    where schemaname = 'public' and tablename = 'profiles'
  loop
    execute format('drop policy %I on public.profiles', p.policyname);
  end loop;
end;
$$;

create policy profiles_select_own
  on public.profiles for select to authenticated
  using ((select auth.uid()) = id);

create policy profiles_insert_own
  on public.profiles for insert to authenticated
  with check ((select auth.uid()) = id);

create policy profiles_update_own
  on public.profiles for update to authenticated
  using ((select auth.uid()) = id)
  with check ((select auth.uid()) = id);

-- Keep one hardened trigger function. Trigger invocations do not require
-- callers to have direct EXECUTE permission on the trigger function.
create or replace function public.handle_new_auth_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  insert into public.profiles (id, email, display_name)
  values (
    new.id,
    new.email,
    coalesce(new.raw_user_meta_data ->> 'display_name', '')
  )
  on conflict (id) do update
    set email = excluded.email,
        updated_at = now();
  return new;
end;
$function$;

revoke all on function public.handle_new_auth_user() from public, anon, authenticated, service_role;
grant execute on function public.handle_new_auth_user() to postgres;

-- Remove the older duplicate signup trigger, retaining the hardened one.
drop trigger if exists on_auth_user_created on auth.users;
drop trigger if exists on_auth_user_created_profile on auth.users;
create trigger on_auth_user_created_profile
  after insert on auth.users
  for each row execute function public.handle_new_auth_user();

-- The legacy trigger function is no longer exposed through the PostgREST RPC API.
do $$
begin
  if to_regprocedure('public.handle_new_user()') is not null then
    revoke all on function public.handle_new_user() from public, anon, authenticated, service_role;
  end if;
end;
$$;

commit;
