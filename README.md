# Opticoil

Multi-tenant SaaS for roofing / roll-forming merchants: turns roof-sheeting
takeoffs into quotes, reserves coil tonnage on acceptance, and feeds the shop
floor a cut-list. First tenant: **Country Roofing** (Namibia).

Building **Phase 1** only (see `Opticoil_Phase1_BuildSpec.md`). Phases 2–4 are a
roadmap the foundation anticipates but does not build.

## Stack
- **Supabase (Postgres)** — database + auth, multi-tenant with row-level security.
- **Cloudflare (Pages + Workers)** — hosting/deploy (wired up in Milestone 2).
- **Billing** — thin provider boundary only; PayFast deferred (no live payments in Phase 1).

## Status

| Milestone | Scope | State |
|-----------|-------|-------|
| **1 — Foundation** | Multi-tenant data model, RLS isolation, roles, numbering, audit, reference config (spec §3, §4, §16) | Done |
| 2 — App shell + login | Cloudflare Pages app, Supabase auth, first screens | Next |
| 3 — Catalogue/Pricing + Stock | Products, pricing engine, coil import (spec §5–§9, §12) | Planned |
| 4 — The spine | QTO → Quote → Customer Order → Manufacturing Order (spec §10) | Planned |

See [`docs/FOUNDATION.md`](docs/FOUNDATION.md) for a plain-language tour of the database.

## Database
SQL migrations live in `supabase/migrations/` and are applied to the Supabase
project in order. They are the source of truth for the schema.
