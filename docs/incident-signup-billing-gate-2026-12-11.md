# Signup billing gate regression — 2026-12-11

## Status
Partial containment only. NOT READY TO MERGE OR DEPLOY.

The email signup path without returnUrl previously navigated directly to /onboarding.
This branch redirects that path to /subscription?source=signup instead.
It does **not** reconstruct the agreed three-plan selection or 3-day card-required trial.

## Release blockers
- Confirm which website v11 / Cab1 / Cab2 frontends are actually live behind Cloudflare; this GitHub repository's classic frontend is not evidence of the deployed bundle.
- Restore 3 types (Essential, Biohacker, Nutritionist) and all intended monthly/yearly Creem product mappings in the canonical billing backend.
- Enforce server-owned pending-plan/checkout/verified-trial status and role-based routing before Cab1/Cab2 access. Do not trust localStorage, query parameters, or checkout success redirects for entitlements.
- Handle signed Creem subscription.trialing and trial-to-active/past_due/canceled transitions, with idempotent events; verify actual trial configuration in Creem (3 days, card collection).
- Preserve pending plan across email confirmation and Google OAuth; handle returnUrl bypasses; preserve existing paid/free customer access; respect EN Creem vs UA WayForPay.
- Run fresh user E2E for all 3 plans, cancel/failure/return/expiry, tests, and actual Cloudflare build comparison before release.

DO NOT merge as an end-to-end fix.
