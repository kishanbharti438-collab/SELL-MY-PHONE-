# Sell My Phone — Safe Upgrade Roadmap

## Safety contract
- This roadmap is isolated on branch `feature/next-gen-safe-updates`; production `main` and GitHub Pages must remain unchanged until a reviewed pull request is explicitly merged.
- Do not replace or rewrite the existing `index.html`, Firebase configuration, Firestore rules, Supabase Edge Function, migrations, or storage policies as a shortcut.
- Keep existing request submission, PIN lookup, admin login, admin request management, purchased-phone records, CSV export, and PWA behavior working.
- Every schema change must be additive, reversible where practical, and tested against a staging project/database before production.
- Never expose Firebase service-account credentials, Supabase service-role keys, PINs, or private customer details in client code, logs, public photo URLs, or Git history.

## Current architecture observed
- Customer requests and admin workflow currently use Firebase Authentication and Cloud Firestore.
- The PIN-based cross-device lookup uses a Supabase Edge Function and private Supabase tables.
- Supabase Storage is configured for optional phone photos; the current bucket is public, so customers must not upload sensitive documents.
- The customer lookup function path in the repository is `supabase/functions/customer-request-access/index.ts`, while the web client currently calls `/functions/v1/clever-handler`. Verify deployed function routing before changing either side.
- The README describes Firebase setup; documentation should be reconciled with the actual mixed Firebase/Supabase architecture before public launch.

## Phase 1 — Customer trust and deal workflow (first release)
1. Customer offer card: show offered price, inspection result, status, admin note, and last updated time through the existing mobile+PIN lookup.
2. Customer decision: add explicit Accept offer / Reject offer actions. Require confirmation, prevent duplicate submissions, store timestamp and decision, and preserve an immutable audit trail.
3. Admin decision inbox: show customer decisions, filter by pending/accepted/rejected, and allow admin to confirm next step. Customer acceptance must not automatically mark a phone as purchased or payment completed.
4. Offer expiry and revision history: show when an offer expires; retain prior offers and who changed them.
5. Contact and support: safe call/WhatsApp contact links, clear working hours, and a support reference ID. Do not publish private admin numbers until supplied and approved.

## Phase 2 — Better phone intake and inspection
1. Structured condition checklist: display, touch, body, camera, microphone, speaker, charging, buttons, Wi-Fi/mobile network, biometrics, and accessories.
2. Evidence capture: optional front/back photos and short notes; validate file type/size and use private storage with signed, time-limited access before collecting sensitive evidence.
3. Transparent diagnostic labels: distinguish browser-permission checks from true hardware diagnostics. Battery health, sensors, IMEI authenticity, water damage, and motherboard condition cannot be reliably certified by a normal browser-only test.
4. Quote support: admin-entered price ranges and reason codes for deductions; no automatic price promise until a verified valuation model exists.

## Phase 3 — Operations and records
1. Pickup workflow: customer address only after consent, pickup slot, assigned agent, OTP handover confirmation, and cancellation flow.
2. Payment ledger: payment method, amount, reference, date, reconciliation status; never collect/store UPI PIN, OTP, card PIN, or banking passwords.
3. Inventory lifecycle: purchased → inspection → repair/refurbishment → ready to list → sold; serial/IMEI handling must be privacy- and law-compliant.
4. Business dashboard: daily enquiries, conversion, purchase spend, resale revenue, gross margin, pending pickups, and pending payments.
5. CSV exports with role-based access and data minimization.

## Phase 4 — Marketplace and scale
1. Refurbished-phone catalogue with verified condition grades, real photos, warranty/return terms, and stock availability.
2. Multi-city partner/vendor accounts with separate roles and city-scoped data access.
3. Repair/referral partners and service tracking.
4. Notifications by WhatsApp/SMS/email only after provider setup, consent, template compliance, and cost review.
5. Search indexing, analytics, accessibility, performance, and a tested Android app distribution plan.

## Release gates for every phase
- Work on a separate feature branch.
- Add automated checks for authorization, PIN rate limits, duplicate actions, invalid state transitions, and data leakage.
- Test customer and admin journeys with test accounts and test data.
- Verify current production data remains readable and unchanged.
- Review privacy policy, retention, consent, and storage visibility.
- Open a draft pull request with screenshots and a test checklist.
- Merge to `main` only after explicit owner approval; never enable branch auto-deployment for a feature branch.

## First implementation target
Phase 1, items 1–3: customer offer display and accept/reject workflow with an admin decision inbox. Keep it additive and isolated. Before implementation, map the live deployed Edge Function, Firebase collection fields, and current production configuration; do not guess or deploy based only on repository folder names.
