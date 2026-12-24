-- Allow Supabase anonymous customers without requiring an email profile.
-- Regular email users continue to receive a profile through the signup trigger.
begin;

create or replace function public.handle_new_auth_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  -- Supabase anonymous sign-ins have no email. They do not need an email profile.
  if new.is_anonymous or new.email is null then
    return new;
  end if;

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

commit;
