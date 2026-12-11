# Mac PROD Envoy: restore existing Supabase publishable-key authentication

## Problem

The live Mac Envoy container had `ANON_KEY` and `SUPABASE_PUBLISHABLE_KEY` but empty `ANON_KEY_ASYMMETRIC` and `SERVICE_ROLE_KEY_ASYMMETRIC`. Envoy's built-in `TRANSLATION_ENABLED` condition was false, causing the existing `sb_publishable_` key to return HTTP 401 on `/auth/v1/settings`.

No new Supabase keys or Google credentials are required **for this specific problem**. Do not copy key values into GitHub or this document.

## Exact configuration change

In the Mac host file `/srv/infrastructure/vitaloop/prod/supabase/docker-compose.yml`, under `services.api-gw.environment`:

```diff
-      ANON_KEY_ASYMMETRIC: ${ANON_KEY_ASYMMETRIC:-}
-      SERVICE_ROLE_KEY_ASYMMETRIC: ${SERVICE_ROLE_KEY_ASYMMETRIC:-}
+      ANON_KEY_ASYMMETRIC: ${ANON_KEY_ASYMMETRIC:-${ANON_KEY}}
+      SERVICE_ROLE_KEY_ASYMMETRIC: ${SERVICE_ROLE_KEY_ASYMMETRIC:-${SERVICE_ROLE_KEY}}
```

This preserves explicit asymmetric keys if supplied, while allowing the **existing** legacy anon/service-role JWTs as fallback.

## Verification performed

- Existing Envoy: legacy anon key HTTP 200, existing publishable key HTTP 401.
- Isolated Envoy with identical mounted config, same publishable/anon secrets, only the two variables corrected: **both HTTP 200**.
- Live gateway recreated using `up -d --no-deps --force-recreate api-gw`; all other services left untouched.
- Live/isolated generated `/etc/envoy/lds.yaml` SHA-256 both `39c587e057ef426562a123201f2e266f8da4cfbab98b1bf4d8c9b8d179c1f371`.
- Live Envoy reports "sb_ key translation enabled" and healthy; app API readiness HTTP 200.
- Temporary isolated Envoy removed after test.
- Direct second public-key HTTP test against the promoted gateway was limited by tool access; rerun CI live-key gate for final browser-key verification.

## Recovery and rollback

Live host Compose (patched): SHA-256 `24f8eb342f69cbad504ff133ac70d41b954824af1f4c5455279ba692b21173f9`.

Protected rollback copy:
`/srv/infrastructure/vitaloop/prod/releases/auth-publishable-fallback-candidate-20261211/docker-compose.before-promotion.yml`

For a genuine authentication regression, restore this exact original Compose file only and recreate **api-gw** with the original project name `vitaloop-prod-candidate-supabase`, project directory and `/srv/secrets/vitaloop/prod/supabase.env`. Never restart or restore Auth database or application services as part of this rollback.

**Scope:** gateway key translation only. This does **not** resolve Google OAuth configuration, Creem checkout E2E, stale Cloudflare cache or front-end image rollout.

## Revalidation after GitHub Secret update

The operator confirmed updating the repository Actions secret `PROD_VITE_SUPABASE_ANON_KEY` on 2026-12-11. A **new** workflow must re-run `frontend/scripts/check-public-auth-gateway.mjs` and report `MAC_AUTH_GATEWAY_PASS` before frontend images can be promoted. No key material belongs in GitHub source code or logs; the operator's confirmation is not itself evidence of a successful live Auth request.
