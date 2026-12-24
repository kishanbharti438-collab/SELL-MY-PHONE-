-- Explicit minimum server-side privileges for the private customer lookup table.
-- Supabase projects created with secure Data API defaults do not automatically
-- grant new public tables to service_role.
revoke all on table public.customer_requests_private from anon, authenticated;
grant select, insert, update on table public.customer_requests_private to service_role;
