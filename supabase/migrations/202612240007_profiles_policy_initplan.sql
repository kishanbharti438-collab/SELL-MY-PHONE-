-- Keep anonymous-user exclusion while allowing RLS auth helpers to use initplans.
begin;

drop policy if exists profiles_select_own on public.profiles;
drop policy if exists profiles_insert_own on public.profiles;
drop policy if exists profiles_update_own on public.profiles;

create policy profiles_select_own
  on public.profiles for select to authenticated
  using (
    (select auth.uid()) = id
    and coalesce(((select auth.jwt()) ->> 'is_anonymous') = 'true', false) = false
  );

create policy profiles_insert_own
  on public.profiles for insert to authenticated
  with check (
    (select auth.uid()) = id
    and coalesce(((select auth.jwt()) ->> 'is_anonymous') = 'true', false) = false
  );

create policy profiles_update_own
  on public.profiles for update to authenticated
  using (
    (select auth.uid()) = id
    and coalesce(((select auth.jwt()) ->> 'is_anonymous') = 'true', false) = false
  )
  with check (
    (select auth.uid()) = id
    and coalesce(((select auth.jwt()) ->> 'is_anonymous') = 'true', false) = false
  );

commit;
