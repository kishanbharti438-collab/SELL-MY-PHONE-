# Sell My Phone — Offers v1 (isolated implementation)

## Safety boundary
This is an additive, un-deployed feature branch. It does not modify `main`, the live Pages site, Firebase `Requests`, the existing `customer-request-access` function, existing migrations, or existing Storage/RLS policies. It adds a separate Edge Function named `customer-offers` and two new tables. Do not deploy or run the migration against production until the owner reviews and explicitly approves.

## Included
- Admin-only offer creation using a verified Firebase ID token for the configured admin.
- INR offer amount and expiry (1–30 days; default 7).
- Previous still-open offer becomes superseded; every issue/supersede/decision is recorded in append-only event rows.
- Customer retrieves offers using the existing mobile + PIN credential.
- Customer can accept or reject only an active, unexpired offer.
- Decisions are serialized in a database transaction via a security-definer RPC; repeated decisions return the current status and cannot overwrite it.
- Service-role-only database access; no service key in browser code.
- Reuses existing PIN hash and lookup rate limiter without changing the existing lookup function.

## Files
- `supabase/migrations/202612240001_customer_offers.sql`
- `supabase/functions/customer-offers/index.ts`

## Deployment plan (not performed)
1. Review SQL and function source.
2. Test in a separate Supabase staging project with a non-production Firebase test user and dummy request/PIN.
3. Apply the additive migration in staging.
4. Deploy function under exact slug `customer-offers`; set only the required existing server secrets (`SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`, `PIN_PEPPER`) in staging. Deploy with Supabase JWT gateway verification disabled for this function (`--no-verify-jwt` / `verify_jwt = false`) because the admin path validates Firebase ID tokens itself and the customer path validates mobile + PIN. Do not disable verification on the existing production function.
5. Run the test matrix below.
6. Only after owner approval, schedule production migration/function deployment. Do not toggle Verify JWT blindly: the function verifies Firebase JWT itself, matching the existing function's pattern.
7. Integrate UI in a separate reviewed change. Do not edit live `index.html` directly.

## API
POST `/functions/v1/customer-offers`:
- Admin: `{action:"create_offer", requestId, mobile, amountInr, validDays?}` with Firebase bearer token.
- Customer: `{action:"get_offers", mobile, pin, requestId}`.
- Customer: `{action:"decide_offer", mobile, pin, requestId?, offerId, decision:"accepted"|"rejected"}`.

Responses never include admin notes, PIN hashes, customer UID, or internal event data.

## Required staging test matrix
1. Admin token missing, unverified, or wrong email => denied.
2. Valid admin, unknown request/mobile mismatch, invalid amount, and expiry outside 1–30 days => denied.
3. Valid admin offer => one active offer and `offer_sent` event.
4. New offer on same request => previous active offer superseded and event retained.
5. Correct mobile + PIN => only that request's offers returned; wrong PIN/mobile => denied.
6. Customer accepts active offer => status accepted, timestamp set, event written.
7. Customer rejects active offer => status rejected, timestamp set, event written.
8. Expired offer => cannot be accepted/rejected; status becomes expired.
9. Repeat or race accept/reject => first valid decision wins; later request cannot overwrite it.
10. Anonymous direct table access => denied.
11. Existing customer request submission, PIN lookup, admin update, and live site smoke tests remain unchanged.
12. Verify no logs expose PINs, tokens, secrets, or personal request payloads.

## Website integration now present on this branch
- Admin request cards include an offer validity selector and a separate secure-offer action. This action calls the new Edge Function; it does not replace the legacy offerPrice field or status-save action.
- Customer PIN lookup now returns the matching request ID with each safe request record. The customer can load offers and accept/reject a still-open offer from that request card.
- Existing lookup and admin status workflows remain in place. No offer API writes directly from the browser to the database.
- The existing customer lookup function source is changed on this feature branch only to include requestId; production remains unchanged.

## Remaining release gates
The integration is committed on this isolated branch but has not been built or run against staging. Review the SQL/function code, apply the migration and deploy both Edge Functions in a separate staging Supabase project, then complete the test matrix. Production deployment, migration, PR merge, and any live-site change require the owner's explicit approval.
