# Safe integration branch

This branch is based on `marketplace-full-update`, which itself retains the production `main` app and adds the buyer/seller marketplace.

## Included in this branch
- Marketplace buyer/seller/Admin UI and Firestore rules from the marketplace branch.
- Isolated customer-offers Edge Function.
- Additive offer-history and offer-lifecycle SQL migrations.
- Profile hardening migrations and regression tests.
- CI workflow for isolated database and script checks.

## Preservation safeguards
- The production `main` branch is unchanged.
- The production Firebase project configuration is unchanged.
- No Supabase migration, Edge Function, or Firestore Rules have been deployed to a live project.
- The existing `clever-handler` endpoint is not replaced by the new `customer-offers` endpoint.

## Not release-ready yet
The customer-offer user interface has not yet been ported into the marketplace-enabled full-size app. The offer Edge Function and migrations are present, but they are not activated by the app UI. The latest CI run on the source Offers PR failed its offer lifecycle test after a rapid-duplicate-offer migration change; this branch must pass CI and browser regression tests before merge or deployment.

The marketplace commission is a configurable ledger only. It does not automatically collect or deduct payments.
