# Customer request access setup (Sell My Phone)

These files add a private phone + 6-digit PIN lookup backend. They do not change the live app by themselves.

## 1. Create the database tables
In Supabase Dashboard -> SQL Editor -> New query, paste and run:
`supabase/migrations/202612230001_customer_request_access.sql`

## 2. Configure the Edge Function
In Edge Functions -> Create new edge function:
- Function name: `customer-request-access`
- Replace the demo contents of `index.ts` with `supabase/functions/customer-request-access/index.ts`
- Add secret `PIN_PEPPER` with a long random value (at least 32 random bytes). Generate it privately; do not send it in chat.
- Ensure the built-in `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` function environment variables are available. Never put the service-role key in the website or share it.

Deploy only after the SQL and secrets are configured.

## 3. Important
The website frontend has now been wired to call this function for registration, status lookup, and admin status sync. Do not advertise phone + PIN lookup as active until the Edge Function is deployed, PIN_PEPPER is configured, JWT verification is set as described below, and an end-to-end test succeeds. Existing requests do not automatically get PINs; an admin must verify the customer and issue a new PIN through a separate safe process.
