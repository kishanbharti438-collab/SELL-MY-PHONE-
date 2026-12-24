# Sell My Phone — Offers v1 (isolated implementation)

## Safety boundary
This is an additive, un-deployed feature branch. It does not modify `main`, the live Pages site, production Firebase `Requests`, the deployed Edge Functions, existing migrations, or existing Storage/RLS policies. It adds a separate Edge Function named `customer-offers`, updates the existing lookup function source on this branch only, and adds the offer tables plus a user-owned profile table. Do not deploy or run the migration against production until the owner reviews and explicitly approves.

## Included
- Admin-only offer creation and request-scoped decision history using a verified Firebase ID token for the configured admin.
- INR offer amount and expiry (1–30 days; default 7).
- Previous still-open offer becomes superseded; every issue/supersede/decision is recorded in append-only event rows.
- Customer retrieves offers using the existing mobile + PIN credential.
- Customer can accept or reject only an active, unexpired offer.
- Offer amounts are capped at ₹10,00,000 in the UI, Edge Function, and database constraint.
- Admin notes are moved to `AdminPrivateNotes/{requestId}`; this collection is admin-only. New request documents no longer store admin notes. The admin panel includes a migration action that copies every legacy `adminNote` and removes that field from the customer-readable `Requests` document in one Firestore batch per request, then verifies no legacy fields remain. Unexpected non-string legacy values are retained in `legacyAdminNote` rather than silently discarded.
- Decisions are serialized in a database transaction via a security-definer RPC; repeated decisions return the current status and cannot overwrite it.
- Service-role-only database access; the private request mirror explicitly grants only SELECT/INSERT/UPDATE to `service_role`; offer writes are restricted to security-definer RPCs; no service key in browser code.
- PIN registration verifies the Firestore request document using the customer's Firebase token and existing Firestore rules; the stored customer UID and mobile must match before a PIN can be registered.
- Reuses the existing PIN hash and lookup rate limiter. The existing customer lookup source is minimally updated on this feature branch to return the matching request ID and use the same platform IP source for rate limiting.

## Files
- `supabase/migrations/202612230001_customer_request_access.sql` (existing prerequisite; not modified)
- `supabase/migrations/202612230002_customer_request_access_service_role_grants.sql`
- `supabase/migrations/202612240001_customer_offers.sql`
- `supabase/migrations/202612240002_profiles.sql` (RLS-protected account profiles used by the live account dashboard)
- `reset-password.html` (completes the password-reset redirect already sent by `auth.html`)
- `supabase/functions/customer-offers/index.ts`
- `firestore.rules` (final rules; apply only after phase-1 note migration and zero remaining legacy `adminNote` fields)
- `docs/firestore-rules-phase1-interim.rules` (interim rules for enabling the admin-only notes collection before running migration)
- `supabase/tests/offers-v1-postgres.sql`
- `.github/workflows/offers-v1-checks.yml`

## Admin-note privacy migration (required before final rules)
1. Do not publish the final `firestore.rules` yet.
2. First publish `docs/firestore-rules-phase1-interim.rules`. This adds admin-only access to `AdminPrivateNotes` while preserving the existing request access long enough for the migration. It does not itself hide old `adminNote` fields.
3. Deploy the updated website only after review/merge. Admin signs in, opens the dashboard, and taps **पुरानी निजी टिप्पणियाँ सुरक्षित करें** once.
4. Wait for the dashboard result. It must show **त्रुटि: 0** and **अभी बाकी पुराने नोट: 0**. If either is non-zero, stop and do not publish final rules. Refresh admin requests and confirm notes still appear.
5. Only after zero remaining legacy fields, publish the final `firestore.rules`. It removes `adminNote` from the allowed update fields and keeps `AdminPrivateNotes` admin-only. This prevents future admin notes from being written into customer-readable request documents.
6. Verify customer PIN lookup and the “इसी डिवाइस की रिक्वेस्ट देखें” flow still work, and verify admin notes remain visible only in the admin panel.

## Deployment plan (not performed)
1. Review SQL and function source.
2. Prepare a separate Supabase staging project and non-production Firebase test user with dummy customer data only.
3. Resolve the existing function-name mismatch before staging: the website currently calls `/functions/v1/clever-handler`, while the repository/setup guide names `customer-request-access`. Confirm the actual deployed slug in the Supabase dashboard; do not guess or change the live endpoint during this review.
4. Apply the prerequisite base migration `202612230001_customer_request_access.sql` and confirm `customer_requests_private` plus `consume_customer_lookup` exist in staging.
5. Apply `202612230002_customer_request_access_service_role_grants.sql` to explicitly grant only SELECT/INSERT/UPDATE on the private request mirror to `service_role`. This is required for projects using Supabase's secure default grants.
6. Apply the additive offers migration `202612240001_customer_offers.sql`.
7. Apply `202612240002_profiles.sql`; verify the `profiles` table has RLS enabled, authenticated users can access only their own row, and anonymous users have no table privileges. Add the GitHub Pages origin and exact `auth.html` / `reset-password.html` redirect URLs to Supabase Auth URL Configuration before testing email confirmation and password recovery.
8. Deploy function under exact slug `customer-offers`; set only the required server secrets (`SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`, `PIN_PEPPER`, and `FIREBASE_PROJECT_ID` pointing to the staging Firebase project) in staging. The staging website must also use that Firebase project's web config and the staging Supabase values in `supabase-config.js`; never deploy those staging config values to the live site. Deploy with Supabase JWT gateway verification disabled for this function (`--no-verify-jwt` / `verify_jwt = false`) because the admin path validates Firebase ID tokens itself and the customer path validates mobile + PIN. The existing lookup function also receives Firebase ID tokens, so its staging deployment must use `verify_jwt = false` under the exact confirmed function slug. Supabase's gateway expects a Supabase JWT by default and rejects an external Firebase bearer token before the handler can verify it. Do not change the existing production function's setting during this review.
9. Run the test matrix below, including profile isolation and signup / confirmation / password-reset / login / logout flows.
10. Deploy the branch's updated existing lookup function under the exact confirmed slug with gateway JWT verification disabled for this Firebase-token custom-auth flow; then run browser smoke tests for request submission, PIN lookup, admin login, admin status update, CSV export, and customer offer actions. Do not edit or deploy the live `index.html` directly.
11. Only after owner approval, schedule production migration/function deployment. Do not toggle Verify JWT blindly: both Edge Functions validate Firebase identity/credentials in application code and need the gateway setting documented for their exact deployment.

## API
POST `/functions/v1/customer-offers`:
- Admin: `{action:"create_offer", requestId, mobile, amountInr, validDays?}` with Firebase bearer token.
- Admin: `{action:"admin_get_offers", requestId}` with verified Firebase admin bearer token.
- Customer: `{action:"get_offers", mobile, pin, requestId}`.
- Customer: `{action:"decide_offer", mobile, pin, requestId, offerId, decision:"accepted"|"rejected"}`.

Responses never include admin notes, PIN hashes, customer UID, or internal event data.

## Required staging test matrix
1. Admin token missing, unverified, or wrong email => denied.
2. PIN registration with a missing request, another customer's request ID, mismatched UID, or mismatched mobile => denied.
3. Valid admin, unknown request/mobile mismatch, invalid amount, and expiry outside 1–30 days => denied.
4. Valid admin offer => one active offer and `offer_sent` event.
5. New offer on same request => previous active offer superseded and event retained.
6. Correct mobile + PIN => only that request's offers returned; wrong PIN/mobile => denied.
7. Customer accepts active offer => status accepted, timestamp set, event written.
8. Customer rejects active offer => status rejected, timestamp set, event written.
9. Expired offer => cannot be accepted/rejected; status becomes expired.
10. Repeat or race accept/reject => first valid decision wins; later request cannot overwrite it.
11. Non-admin request for admin offer history => denied.
12. Anonymous direct table access => denied.
13. Existing customer request submission, PIN lookup, admin update, CSV export, and live site regression checks remain unchanged.
14. Verify no logs expose PINs, tokens, secrets, or personal request payloads.
15. Profile RLS: a signed-in user can read/create/update only their own profile; another user's profile is invisible and cannot be inserted or modified; anon cannot read or write profiles.
16. Account flow: signup, email confirmation redirect, login, protected dashboard, profile save, logout, password reset email, and password update all work on the GitHub Pages origin.

## Website integration now present on this branch
- Admin request cards include an offer validity selector, a secure-offer action, and an admin-only offer/decision history panel. This action calls the new Edge Function; it does not replace the legacy offerPrice field or status-save action.
- Customer PIN lookup now returns the matching request ID with each safe request record. The customer can load offers and accept/reject a still-open offer from that request card.
- Existing lookup and admin status workflows remain in place. No offer API writes directly from the browser to the database.
- The existing customer lookup function source is changed on this feature branch only to include requestId; production remains unchanged.

## Verification completed on the isolated branch
The GitHub Actions workflow passed on an earlier implementation commit. Subsequent code-review hardening added a migration-only Firestore rule path, preservation of unexpected legacy note values, and atomic Firestore batches; these later commits still require a fresh CI run before release:
- Deno type-check passed for both Edge Functions using explicit database schema types.
- Both Edge Functions lazily initialize the Supabase client only after checking required server configuration; missing configuration returns a controlled server error instead of failing at module initialization.
- Firebase project ID is configurable through `FIREBASE_PROJECT_ID`, allowing staging functions to validate tokens from a separate Firebase project while preserving the existing production project as the default.
- Private lookup and offer responses include `Cache-Control: no-store`.
- Static ownership-guard check passed: PIN registration reads the request document through Firestore REST using the customer's Firebase token and compares the stored UID and mobile.
- Firestore rules inspection confirms a customer can read only a request with their own UID and cannot update it; the submission sets `customerUid` to the signed-in Firebase UID. CI asserts these assumptions.
- Node syntax parse passed for the frontend JavaScript module.
- The prerequisite customer-access migration, explicit `service_role` grants migration, and new offers migration executed successfully on an ephemeral PostgreSQL 16 database.
- PostgreSQL integration tests passed for private request mirror read/upsert/update permissions; offer creation and superseding; acceptance and rejection not overwriting an earlier decision; wrong PIN hash and mobile mismatch rejection; invalid amount and unknown request rejection; expiry and rejection of expired/superseded decisions; audit-event creation; and database-role privileges.
- API roles cannot directly write offer rows or read/mutate event rows; the service role reads offers and invokes the restricted RPCs.

The profile migration and password-reset page were added to this branch after the earlier green run; the updated CI must pass before release. These checks are not a Supabase staging deployment. The current branch also includes a phase-1-only Firestore rule exception that permits deletion of only the legacy `adminNote` field even when an old record has an unusual status; ordinary status edits retain the original validation. The note migration and regular admin note/status save now use Firestore write batches so the private copy and public-field deletion/status update succeed or fail together. The Firestore ownership check has not yet been exercised with a real Firebase token against the live Firestore rules. The checks also do not validate the actual Supabase Edge Function gateway settings or browser end-to-end behavior.

## Remaining release gates
The existing function slug mismatch is resolved by inspection: the live website calls `/functions/v1/clever-handler`, and the Supabase dashboard lists the deployed function as `customer-request-access` with URL slug `clever-handler`. Preserve that exact old endpoint. The new `customer-offers` function is a separate endpoint and must be deployed separately. Next, deploy only to a separate staging Supabase project with dummy data, then complete the full browser/customer/admin regression matrix. Production deployment, production migration, PR merge, and any live-site change still require the owner's explicit approval.
