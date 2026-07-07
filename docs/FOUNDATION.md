# Opticoil — Milestone 1: The Foundation

This document explains, in plain language, what the database foundation does and
why. It maps every piece back to the Phase 1 build spec.

## What was built

Milestone 1 is the **database slab** the whole app stands on. No app screens yet
— that starts in Milestone 2. Everything here lives in Supabase (Postgres) and is
version-controlled as SQL migration files under `supabase/migrations/`.

### The non-negotiable foundation rules (spec §3) — how each is met

| Rule | How Opticoil does it |
|------|----------------------|
| UUID primary keys | Every table uses `uuid` keys — no guessable sequential IDs. |
| Server-side tenant isolation | Postgres **Row-Level Security** keyed on `tenant_id`. One tenant can never read another's rows, even with a bug in the app. Proven with a two-tenant test. |
| Money as exact types | All money is `numeric` (never floating point). Prices `numeric(14,4)`, totals `numeric(14,2)`. |
| Document numbering | `next_document_number()` hands out `QTO-2026-0001`, `QUO-2026-0001`, `CO-…`, `MO-…` — per tenant, per year, **atomic** so numbers never skip or collide. |
| Config-as-data | VAT rate, currency, coil mass constants, profiles, coatings, units — all stored as **data** in lookup/settings tables, editable later without code changes. |
| Audit log | `audit_log` records entity, action, actor, before/after for the changes that matter (price overrides, reservations, status transitions). |
| Soft delete | Discontinued items will carry `is_active`/`discontinued_at` flags (used by the catalogue in a later milestone) — never physically deleted. |

## The tables

**SaaS / tenancy (spec §13)**
- `plan` — SaaS plans with JSON feature flags. Seeded with **Founder** (free, all features on).
- `tenant` — one company per row. Seeded with **Country Roofing** (NAD / N$).
- `subscription` — links a tenant to a plan; holds the thin **billing boundary**
  (`provider` / `provider_ref`) where PayFast would later plug in. Nothing charges in Phase 1.
- `tenant_settings` — VAT rate (15%), currency, and coil mass constants
  (`k_coloured = 7.527`, `k_zincal = 7.209`, base width `925mm`).

**Users & roles (spec §4)**
- `profiles` — each login belongs to exactly one tenant.
- `app_role` — the four roles: Estimator, Salesperson, Stock manager, Admin.
- `user_role` — additive role grants (a user may hold several).
- `tenant_bootstrap` — pre-assigns an email to a tenant + roles so the founder
  auto-becomes Admin on first sign-up (seeded for `pukuworks@gmail.com`).

**Reference config (spec §16)** — all stored as data:
- `customer_type`, `payment_terms`, `price_class` (with display-only volume bands),
  `product_category`, `profile` (→ cover width), `finish`,
  `coating` (→ material family + corrosion rank), `unit_of_measure`,
  `pricing_mode`, `price_source`, `document_type`.

**Integrity**
- `document_counter` + `next_document_number()` — atomic per-tenant numbering.
- `audit_log` — the events trail.

## Security helpers
- `current_tenant_id()` — resolves the logged-in user's tenant; every RLS policy uses it.
- `has_role(code)` — checks a role; used to gate admin-only writes.

## Known provisional data (spec §15 open items)
These are seeded with the spec's stated defaults and **flagged** for confirmation:
- Aluminium 0.8mm mass/m = 2.0 kg/m (`tenant_settings.aluminium_08_confirmed = false`).
- Corrosion-class ranking of coatings (`coating.is_provisional = true`).
- Fastener/insulation masses and the 2026 price list arrive with the catalogue milestone.

## Migrations in order
1. `0001_foundation_tenancy` — plan, tenant, subscription, settings + seed.
2. `0002_users_roles` — profiles, roles, founder bootstrap.
3. `0003_rls_isolation` — RLS helpers + policies on every table.
4. `0004_numbering_audit_enums` — reference lookups, numbering, audit log.
5. `0005_harden_functions` — pin search_path, lock down definer functions.
6. `0006_finalize_function_grants` — final anon/authenticated grant cleanup.
