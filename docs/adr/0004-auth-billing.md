# 0004. Keycloak for users, hashed API keys for machines, Stripe for billing

Date: 2026-12-17. Status: accepted.

## Authentication
- **Users** (dashboard) authenticate through Keycloak (OIDC). The control plane verifies the token against
  the realm's JWKS and maps the subject to a tenant and role. A dev-login path exists for local runs and
  tests and is never enabled in production.
- **Machines** (the ingest API) authenticate with API keys `sk_<prefix>.<secret>`. Only the SHA-256 of the
  whole key is stored; the secret is shown once. The Rust service and the TypeScript control plane compute
  the same hash, so a key minted in the dashboard works at the ingest endpoint.

## Billing
Each tenant maps to a Stripe customer and a metered subscription (test mode). Monthly usage from the CQRS
read model is reported to Stripe as meter events. Billing is optional: with no Stripe key the endpoints
return 503 and the rest of the platform runs, so the lab works without external credentials.

## Consequences
- Keys are revocable (`revoked_at`); the ingest service caches resolutions for 30 s, so a revoke takes
  effect within that window.
- The Stripe webhook keeps a tenant's status in sync (active/suspended); its signature is verified when a
  webhook secret is configured.
