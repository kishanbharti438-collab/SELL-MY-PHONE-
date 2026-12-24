# Sell My Phone — Phase 1 Technical Audit

Audit date: 24 December 2026
Audit source: current `main` repository at commit `1d23f46b280698f5fd0a45ddc2c5c0aaf03c9716`.
Scope: read-only inspection. No production files or settings changed.

## Confirmed current flow

- Customer request form creates a document in Firestore collection `Requests`.
- The request document includes customer identity UID, contact details, phone details, requested price, status, and createdAt.
- If a customer requests a photo, the browser uploads it to Supabase Storage bucket `phone-photos`; the SQL setup makes this bucket public.
- PIN registration, PIN lookup, and admin mirror sync are sent from the browser to the Supabase Edge Function URL ending in `/functions/v1/clever-handler`.
- The repository source for the Edge Function is stored at `supabase/functions/customer-request-access/index.ts`.
- The Edge Function stores a PIN hash and safe payload in `customer_requests_private`; direct anon/authenticated access to that table is revoked and lookup attempts are rate-limited through a service-role RPC.
- Admin workflow reads and updates Firestore. The customer PIN lookup renders the mirrored safe payload from Supabase.

## Confirmed integration mismatch to resolve before coding/deployment

The setup guide says to create/deploy an Edge Function named `customer-request-access`, but the current frontend calls `clever-handler`. The repository folder name alone does not prove the deployed function name. The actual Supabase Edge Functions list and deployed function configuration must be checked before changing either endpoint.

## Phase 1 gaps confirmed in current code

1. PIN lookup currently displays phone model, requested price, offer price, status, and inspection result only.
2. Admin notes are shown in the same-browser Firestore view but are not included in the Edge Function safe-payload allowlist, and are not mirrored by the current admin sync call.
3. The customer PIN lookup has no Accept/Reject offer controls.
4. Firestore rules do not allow customers to update their request documents, which is a useful security boundary. Do not weaken this to implement offer decisions.
5. The private Supabase record has a single safe_payload and updated_at field; no explicit offer history, expiry, decision event, or immutable audit table exists in the checked-in migration.
6. The current admin status workflow has multiple lifecycle statuses. Customer acceptance must be recorded as a separate decision and must not directly set `खरीद लिया`, payment complete, or handover complete.
7. The current photo bucket is public. Phase 1 should not broaden photo collection; a later evidence feature should use private storage and short-lived signed URLs.

## Recommended additive Phase 1 data design

- Keep Firestore `Requests` as the existing operational/admin source of truth; do not change existing request creation or existing status semantics.
- Add a separate private Supabase offer/decision record keyed by request_id, with current offer amount, currency, expiry timestamp, offer revision number, customer decision (pending/accepted/rejected), decision timestamp, and created/updated timestamps.
- Add an append-only offer event/history table so revised offers and customer decisions remain auditable.
- Extend the existing Edge Function with server-side actions for retrieving the offer and recording a customer decision. Both actions must verify mobile + PIN server-side, apply rate limiting, validate the request/offer state, and use service-role access only inside the function.
- Customer decision endpoint must be idempotent or reject duplicate/conflicting decisions. It must never update Firestore lifecycle status to purchased or payment complete.
- Admin decision inbox should read the private decision data through an authenticated admin-only server action, or a separately secured admin data path. Do not expose service-role credentials or private table access in the browser.
- Admin offer updates must create a new revision and history event, rather than silently overwrite the only offer value.
- Display a clear last-updated timestamp and expiry state to the customer. Expired offers must not accept new decisions.
- Keep admin notes out of the customer payload unless an explicit customer-safe note field is added and validated separately.

## Required verification before implementation

1. Confirm the actual deployed Supabase Edge Function name(s), including whether `clever-handler` is deployed and what code it runs.
2. Confirm whether the checked-in SQL migration was actually run in the Supabase project and whether the private tables/RPC match the migration.
3. Use a test Firebase account and test phone/PIN record; never test against a real customer's record.
4. Verify current Firestore and Supabase schemas before adding migrations.
5. Build and test only on `feature/next-gen-safe-updates`. Keep `main` and GitHub Pages unchanged.
6. Open a draft PR for review only after the new flow passes authorization, rate-limit, duplicate-action, expiry, and regression tests. Do not merge or deploy without explicit owner approval.

## Current safety status

This audit is documentation only. It did not change `main`, the live website, Firebase, or Supabase.
