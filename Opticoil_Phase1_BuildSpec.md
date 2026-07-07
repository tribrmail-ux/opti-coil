# Opticoil — Phase 1 Build Spec

**Hand-off document for Replit Agent.** Opticoil is a multi-tenant SaaS application for roofing / roll-forming merchants: it turns roof-sheeting takeoffs into quotes, reserves coil tonnage on acceptance, and feeds the shop floor a cut-list. The flagship tenant is Country Roofing (Namibia). Build Phase 1 only; Phases 2–4 are a roadmap so the foundation anticipates them without over-building.

---

## 0. Stack

Stack-agnostic — the builder chooses. A Postgres database (e.g. Supabase, already connected to this workspace) suits the multi-tenant model well and supports row-level security for tenant isolation; recommended, not mandated. Whatever the stack, the foundation rules in §3 are non-negotiable.

---

## 1. What Opticoil is

A make-to-order quoting and stock-reservation system for a roof-sheeting business. A customer enquires; an estimator captures quantities (a QTO); that becomes a customer-facing quote showing **totals only**; on acceptance it flows into a customer order and then a manufacturing order. Roof sheeting is rollformed per order from steel/aluminium coil, so the system never holds finished stock — it reserves coil **tonnage**.

Quantities are entered **manually** into the QTO. The estimator does the layout/takeoff in AutoCAD externally and types the resulting lengths in — there is no CAD/DWG import in Phase 1.

Build as SaaS from day one. Country Roofing is the first tenant, on a free "Founder" plan with every feature enabled.

---

## 2. Core design principles

1. **Multi-tenant.** Every table carries `tenant_id`; every query is tenant-scoped. Two tenants must never see each other's data. Build this into the first table — retrofitting it is a rewrite.
2. **Config-as-data, not hardcode.** Company-specific values — coil mass constants, profiles and cover widths, price-class labels, corrosion rules, VAT rate, currency — live in settings/lookup tables, not in code. Phase 1 needn't expose every setting in the UI, but the values must be data so they can become editable later.
3. **Payment-provider boundary.** All billing goes through a thin `billing` interface. PayFast (via the operator's SA Pty, ZAR) is the planned first implementation, but the rest of the app must not know that. Swapping providers means swapping one adapter. Live wiring is deferred (roadmap) — Phase 1 needs only the boundary and the plan/subscription data.
4. **Make-to-order.** Material is reserved at order acceptance and consumed at manufacture. An unaccepted quote holds nothing but soft, planning-only demand.

---

## 3. Foundation & data integrity (non-negotiable)

These prevent the failures that surface months in. Honour them from the first migration.

- **UUID primary keys** on all entities (not sequential integers) — safer across tenants, no enumeration, easier future merges.
- **Tenant isolation enforced server-side** (e.g. Postgres row-level security keyed on `tenant_id`), never by client-side filtering alone. A user belongs to exactly one tenant in Phase 1.
- **Money as exact types** — decimal/numeric with fixed precision (or integer minor units). Never floats. Currency code stored on the tenant; VAT rate a tenant setting.
- **Document numbering** — human-readable, sequential, per-tenant, per-document-type: `QTO-2026-0001`, `QUO-2026-0001`, `CO-2026-0001`, `MO-2026-0001`. Generated atomically so numbers never collide or skip.
- **Price snapshotting** — a quote line stores the **resolved unit price at the time of quoting** plus its source (`class` / `override` / `markup` / `poa`) and a reference to the product. Later catalogue price changes must NOT alter already-issued quotes.
- **Document immutability & versioning** — a Draft quote is editable; once Sent or Accepted it is locked, and changes create a new **revision** linked to the prior. Customer Orders and Manufacturing Orders are immutable once created — they move only through status transitions.
- **Status state machines** (transitions controlled, not free-text):
  - QTO: `draft → ready → converted` (or `archived`)
  - Quote: `draft → sent → accepted | rejected | expired`; a revision spawns a new linked quote
  - Customer Order: `created (awaiting QTO approval) → qto_approved → in_manufacturing → fulfilled | cancelled`
  - Manufacturing Order: `planned → in_production → completed | cancelled` — creatable only when its CO is `qto_approved`
- **Soft delete / status, not hard delete** — items are discontinued via a status flag (e.g. `is_active`, `discontinued_at`), never physically removed, so historical documents referencing them stay intact. (203ECO is discontinued, not deleted — past quotes that used it must still render.)
- **Audit log** — an events table recording entity, action, user, timestamp, and before/after for the changes that matter: price overrides, reservations, and every status transition. This is beyond the per-row `created_by`/`updated_by` stamps.
- **Rounding** — compute from full precision, round only for display (money 2 dp; mass 1–2 dp; sqm price 2 dp). Store full precision.
- **Reservation rules** — a hard reservation is created on CO acceptance and released on CO cancellation. If `available_kg < required_kg`, allow the reservation but **flag "oversell / reorder needed"** (you rollform to order and can reorder coil — don't block, warn).

---

## 4. Users & roles

Per-tenant users with role-based permissions, enforced server-side:

- **Estimator** — sheeting layouts/takeoffs; creates and edits QTOs.
- **Salesperson** — creates quotes, manages customers, converts accepted quotes to orders.
- **Stock manager** — sees the stock pipeline and available-to-promise; manages coil records and imports.
- **Admin (tenant owner)** — manages users, catalogue, pricing, and tenant settings.

Roles are additive (one user may hold several). All actions are stamped with user + timestamp.

---

## 5. Data model

All entities carry `tenant_id`, `created_by`, `created_at`, `updated_at`, UUID id.

### Customer
- name, type (`Contractor` | `Retail` | `Project` | `Private`)
- `price_class` (`A` | `B` | `C`) — set when the customer is loaded; drives default pricing
- `is_regular` (bool) — informational; the takeoff fee is discretionary regardless
- payment terms: `account` | `cod` (simple field; real credit control is a later phase)
- contact details

### Product (catalogue / simplified quoting item)
The customer-facing quoting unit — **not** linked to a specific coil.
- name/description, category (`sheeting` | `flashing` | `fastener` | `insulation` | `accessory` | `turbine` | `fee`)
- sheeting: `profile` (`Titelok` | `IBR` | `Corrugated`), `cover_width_mm` (700 / 686 / 762), `finish` (`Zincalume` | `Coloured` | `Aluminium`)
- `unit_of_measure` (`lineal_m` | `sqm` | `each` | `roll` | `kg`)
- `is_poa` (bool) — if true, no auto price; user enters it manually
- pricing fields — see §6
- `unit_mass_kg` (fasteners/insulation/accessories, entered as data); sheeting & flashing mass are computed (§7)
- `is_active`, `discontinued_at` (soft delete)

### Coil / Stock item (the real inventory unit)
- code (e.g. `C-PP-925-AZ150-0.47MM-G550`), parsed: `width_mm` (925/912), `coating` (Z200/Z275/AZ70/AZ100/AZ150/AZ200/AM80/AM100/AM150/AL), `gauge_mm`, `grade`, `colour`
- `material_family` (derived): `steel` (Z*, AZ*, AM*) | `aluminium` (AL)
- `corrosion_class` (derived/ranked from coating; used for the substitution floor)
- `on_hand_kg` (from import), `reserved_kg` (hard reservations), computed `available_kg = on_hand_kg − reserved_kg`
- `cost_per_kg` (nullable now; populated in the purchasing phase)
- `mass_per_m_override` (nullable; a coil cert's exact figure wins over the formula)
- `reorder_level_kg`, `supplier_lead_days` (nullable; stock-manager planning)

### Supplier
- name (Arcelor Mittal, Safal, BSi, …), contact. Lightweight in Phase 1 (lookup only); expanded in the purchasing phase.

### QTO (estimate / takeoff)
- customer, project name/reference, number (`QTO-…`), status, line items
- QTO line: product, and for sheeting the **individual sheet lengths** (qty × length); flashings (`girth_mm`, qty of 3 m lengths); others (qty in the item's UoM)
- a discretionary **takeoff-fee** line the estimator adds only when the takeoff was done

### Quote
- derived from a QTO; shows **totals only** (sums per product line, never individual lengths)
- number (`QUO-…`), `valid_until` (expiry), `revision`, status, link to prior revision
- line items store **snapshotted** unit price + source (§3)
- computed: total order weight, longest length (§7), subtotal, VAT (15%), total
- creates **soft demand** ("quoted / pipeline") against coil specs — planning only, holds nothing; cleared on expiry/rejection

### Customer Order (CO)
- number (`CO-…`), created when a quote is **accepted**
- converts the quote's soft demand into a **hard reservation** of coil tonnage
- releases the QTO to the client for on-site verification
- `qto_approved` (bool) + `qto_approved_by` / `qto_approved_at` — the gate

### Manufacturing Order (MO)
- number (`MO-…`), creatable only when its CO is `qto_approved`
- carries the **cut-list**: the individual sheet lengths from the QTO, grouped by coil spec, for the shop floor
- on completion, tonnage moves from reserved to consumed

### SaaS structure
- **Tenant** — company, plan, status
- **Plan** — name, feature flags, seat allowance, price (data)
- **Subscription** — tenant ↔ plan, billing status (Founder = free, all flags on)
- **Tenant settings** — VAT rate, currency, coil mass constants, etc.

---

## 6. Pricing engine

- Each **customer** has a `price_class` (A/B/C), set at load, resolving the default price on every quote line. Always overridable on the line.
- **Volume bands** (A = 3000+ sqm, B = 500–2999, C = 0–499) are **display-only guidance** on the pricing page — greyed, never driving a price.
- **Sheeting**: three per-metre prices per product (one per class). The **per-sqm price is derived by formula**: `sqm_price = per_metre_price ÷ (cover_width_mm ÷ 1000)`. (Verified: Titelok ZN A = 101.9 ÷ 0.700 = 145.57.) Never hardcode the sqm value.
- **Two pricing modes per product**: `direct` (manual class price — Phase 1 default, import the 2026 list) or `markup` (`class price = cost × (1 + class_markup_pct)`, a toggle for once costs exist). Resolved price always overridable; the chosen value is snapshotted onto the quote line.
- **Flat-priced items** (screws, turbines, straining wire, bullnosing, transport-per-km): single price, no class.
- **Insulation**: per roll, with a derived per-sqm shown alongside.
- **POA items** (B8/stainless screws, Alu-Cushion): `is_poa = true` → no auto price; salesperson enters it.
- **Takeoff fee**: a catalogue item (category `fee`) added to a QTO at the estimator's discretion.
- **VAT** 15%, **currency** N$ (NAD) — tenant settings.

Seed: import `Country_Roofing_Price_List_2026.xlsx` (drop 203ECO — discontinued).

---

## 7. Weight engine

One relationship drives everything: because sheet is rollformed from coil, **one lineal metre of finished sheet consumes one lineal metre of coil**, regardless of profile.

- **Coil mass per metre** (at 925 mm): `mass_per_m = k × gauge_mm`, with `k = 7.527` for Coloured (Z-coated steel) and `k = 7.209` for Zincal (AZ/AM steel). For 912 mm, multiply by `912/925`. (Derived from supplier figures and reproduced exactly: Coloured 0.47 → 3.535, 0.58 → 4.363; Zincal 0.47 → 3.388.) Store `k` and width as editable parameters; a per-coil `mass_per_m_override` wins when a cert gives the exact figure.
- **Aluminium 0.8 mm** ≈ 2.0 kg/m at 925 mm — provisional, flagged for confirmation.
- **Sheeting tonnage** = `total_lineal_m × mass_per_m`. If quantity is area: `lineal_m = area_sqm ÷ (cover_width_mm ÷ 1000)`.
- **Flashing weight** (same engine): `mass = mass_per_m(gauge, finish) × (girth_mm ÷ 925) × total_length_m`. Flashings are 3 m lengths, typically 0.47 mm; QTO captures qty of 3 m pieces (2 × 3 m = 6 m), the 6 m shows on the quote.
- **Fasteners / insulation / accessories**: catalogue `unit_mass_kg` (box-of-1000 ÷ 1000 for screws; roll/board weight for insulation).
- **Total order weight** = sum of line masses. **Longest length** = max sheet length on the order — show it on the quote and treat it as a transport constraint (will it fit a truck), not just a number.

---

## 8. Substitution engine

When an exact coil match isn't available, suggest the closest: **hold material → relax thickness → relax colour**. Profile is irrelevant (rollformed per order).

- **Material families**: steel = Z200/Z275 (Coloured), AZ70/100/150/200 (Zincal), AM80/100/150 (aluzinc-mag). Aluminium = AL.
- **Steel substitutes for steel** (across Z/AZ/AM within the rules). **Aluminium is a sealed island** — never substitute steel↔aluminium either way.
- **Corrosion floor**: never substitute *down* in corrosion resistance. A coastal job specced AZ/AM (or aluminium) must not be offered plain Z200. Rank coatings by corrosion class; never drop below the specced floor.
- Output: a ranked list of available alternatives, closest first; user confirms.

---

## 9. Stock states & lifecycle

A coil spec carries demand in these states:

- **Available** — `on_hand_kg − reserved_kg`, uncommitted.
- **Quoted (soft)** — demand from open quotes; visible to the stock manager as pipeline; holds nothing; cleared on expiry/rejection.
- **Reserved (hard)** — committed on CO acceptance; decrements available.
- **Consumed** — drawn at manufacture (MO completion).

**Available-to-promise** = `on_hand − reserved`. The stock manager's view shows pipeline (soft) tonnage by coil spec, to pre-stock and avoid surprises.

---

## 10. Document flow (the spine)

```
Enquiry → QTO (internal) → Quote (totals only; soft demand)
   → ACCEPT → Customer Order (hard reservation; QTO released to client)
   → client confirms → QTO approved (gate)
   → Manufacturing Order (cut-list to shop) → consume tonnage
```

- The QTO holds the detail (individual lengths); the Quote hides it (totals only).
- The hard reservation fires at the **Customer Order**.
- The **MO cannot be created** until `qto_approved` is set. In Phase 1, staff set this flag when the client confirms (record who/when); a client-facing approval portal is a later phase.
- The QTO detail becomes the MO cut-list — entered once, used twice.

---

## 11. Screens (Phase 1)

1. **Dashboard** — open quotes, pipeline tonnage, low-stock flags.
2. **Customers** — list/add/edit; class, type, terms.
3. **Pricing & Catalogue** — products with UoM, class prices (direct or markup), flat prices, POA flags; greyed volume-band guidance; the takeoff-fee item.
4. **Stock** — coil list with on-hand/reserved/available; Excel/CSV import; manual add/edit.
5. **QTO** — build a takeoff: sheeting lengths, flashings, insulation, fasteners; optional takeoff fee.
6. **Quote** — generated from QTO; totals only, weight + longest length, VAT, validity, revisions; line-price overrides; accept action.
7. **Customer Order** — created on acceptance; QTO-approval gate; shows reservation.
8. **Manufacturing Order** — cut-list grouped by coil; locked until QTO approved.
9. **Admin / Settings** — users & roles; tenant settings (VAT, currency, coil constants); plan/subscription (read-only in Phase 1).

---

## 12. Stock import (Phase 1 interim)

MRPEasy stays the stock system-of-record for now. The stock manager uploads an Excel/CSV snapshot (daily or so). Import rules:

- **Idempotent upsert** by coil code — safe to re-run.
- Items missing from the file are **flagged**, not silently zeroed.
- If a new `on_hand_kg` is below existing `reserved_kg`, **flag negative available** — never delete reservations.
- Manual add/edit also supported.

Available-to-promise = imported on-hand − app reservations. (Replaced by full purchasing ownership in a later phase.)

---

## 13. SaaS scaffolding (build the structure, defer the wiring)

- **Tenant** on every table; all data tenant-scoped; isolation enforced server-side (§3).
- **Plan / Subscription / feature-flag** tables as data. Gating a feature = a config change, not a code change.
- **Payment boundary** stubbed: a `billing` interface; PayFast the intended first adapter (SA Pty, ZAR). No live charging in Phase 1.
- Country Roofing = one tenant on the **Founder** plan: free, all flags enabled.
- Note (not a build task): the SA Pty is the **vendor/billing entity**; Country Roofing Namibia is a **customer/tenant**. Keep the two distinct — relevant for cross-border VAT once other tenants are billed.

---

## 14. Roadmap (do NOT build now — model should anticipate)

- **Phase 2 — production truth & dispatch**: reweigh coil after rolling, capture actual consumed weight, variance = waste/yield; dispatch (collection vs site delivery, loads, longest-length as transport constraint); backorders/partial deliveries; returns/credit notes; client-facing QTO-approval portal.
- **Phase 3 — purchasing & landed cost**: suppliers, purchase orders, goods-received notes; freight allocated **by weight** → landed cost per coil; reorder levels + lead times → reorder suggestions; stock valuation. App takes stock ownership from MRPEasy here.
- **Phase 4 — finance, billing & reporting**: invoicing, customer accounts/credit terms (or integrate existing accounting); reporting (quote conversion, sales by customer/profile, stock valuation, pipeline); deeper audit views; **live PayFast subscription billing** for paying tenants.

---

## 15. Open items to populate (data, not blockers)

- Aluminium 0.8 mm mass/m — confirm against a coil cert (provisional 2.0 kg/m @ 925).
- Fastener unit masses (class-4 range) — from box weights.
- Insulation roll/panel masses and any missing UoM flags — a table will be supplied.
- Corrosion-class ranking per coating — confirm the ordering for the substitution floor.

---

## 16. Enums & seed config (store as data)

- **Customer types**: Contractor, Retail, Project, Private
- **Price classes**: A, B, C (+ greyed volume bands: 3000+, 500–2999, 0–499 sqm)
- **Profiles → cover width**: Titelok → 700, IBR → 686, Corrugated → 762
- **Finishes**: Zincalume, Coloured, Aluminium
- **Coatings → family → corrosion rank**: Z200/Z275 → steel; AZ70/100/150/200 → steel; AM80/100/150 → steel; AL → aluminium (rank so AZ/AM/AL sit above plain Z for the coastal floor)
- **Units of measure**: lineal_m, sqm, each, roll, kg
- **Coil mass constants**: k_coloured = 7.527, k_zincal = 7.209, base width = 925 mm
- **Tax/currency**: VAT 15%, currency NAD (N$)
