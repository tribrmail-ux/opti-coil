-- ============================================================================
-- Opticoil — Migration 0001: Foundation & tenancy
-- ----------------------------------------------------------------------------
-- Establishes the multi-tenant slab the whole app sits on (spec §3, §13):
--   * plan            — SaaS plans (global, not tenant-scoped), feature flags
--   * tenant          — one company per row; currency lives here
--   * subscription    — tenant <-> plan link + thin billing boundary (no live pay)
--   * tenant_settings — VAT rate, currency, coil mass constants (config-as-data)
--
-- Design rules honoured here:
--   * UUID primary keys everywhere (no sequential ints across tenants).
--   * Money as exact numeric — never float.
--   * Company-specific values stored as DATA, not hardcoded.
--   * Billing goes through a provider-agnostic boundary; PayFast is deferred.
-- RLS policies are added in migration 0003 once profiles exist.
-- ============================================================================

-- gen_random_uuid() is available in Postgres 17 core; ensure pgcrypto anyway.
create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------------
-- updated_at helper: keeps updated_at fresh on every UPDATE.
-- ---------------------------------------------------------------------------
create or replace function public.set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

-- ---------------------------------------------------------------------------
-- plan — SaaS plans. Global (no tenant_id): plans are the vendor's catalogue.
-- price_currency is the VENDOR's currency (ZAR, SA Pty) — distinct from a
-- tenant's operating currency (spec §13 note). Founder plan is free.
-- feature_flags is JSON so gating a feature is a config change, not code.
-- ---------------------------------------------------------------------------
create table public.plan (
  id              uuid primary key default gen_random_uuid(),
  code            text not null unique,               -- 'founder', 'starter', ...
  name            text not null,
  price_amount    numeric(14,2) not null default 0,   -- exact money
  price_currency  text not null default 'ZAR',        -- vendor billing currency
  seat_allowance  integer,                            -- null = unlimited
  feature_flags   jsonb not null default '{}'::jsonb,
  is_active       boolean not null default true,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);

create trigger trg_plan_updated_at
  before update on public.plan
  for each row execute function public.set_updated_at();

-- ---------------------------------------------------------------------------
-- tenant — one company (customer) per row. currency_code / currency_symbol are
-- the tenant's OPERATING currency (Country Roofing = NAD / N$).
-- ---------------------------------------------------------------------------
create table public.tenant (
  id               uuid primary key default gen_random_uuid(),
  name             text not null,
  slug             text not null unique,
  status           text not null default 'active'
                   check (status in ('active', 'suspended', 'cancelled')),
  currency_code    text not null default 'NAD',
  currency_symbol  text not null default 'N$',
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);

create trigger trg_tenant_updated_at
  before update on public.tenant
  for each row execute function public.set_updated_at();

-- ---------------------------------------------------------------------------
-- subscription — links a tenant to a plan and carries billing status.
-- This is the thin billing boundary: `provider` / `provider_ref` are where a
-- PayFast (or any) adapter records its handle. Nothing charges in Phase 1.
-- One active subscription per tenant in Phase 1 (unique tenant_id).
-- ---------------------------------------------------------------------------
create table public.subscription (
  id                  uuid primary key default gen_random_uuid(),
  tenant_id           uuid not null unique references public.tenant(id) on delete cascade,
  plan_id             uuid not null references public.plan(id),
  billing_status      text not null default 'free'
                      check (billing_status in ('free', 'active', 'past_due', 'cancelled')),
  provider            text,           -- e.g. 'payfast' (null in Phase 1)
  provider_ref        text,           -- external subscription id (null in Phase 1)
  started_at          timestamptz not null default now(),
  current_period_end  timestamptz,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now()
);

create trigger trg_subscription_updated_at
  before update on public.subscription
  for each row execute function public.set_updated_at();

-- ---------------------------------------------------------------------------
-- tenant_settings — config-as-data (spec §2, §6, §7, §16).
-- One row per tenant. VAT rate, currency, and the coil mass constants live
-- here so they become editable later without code changes.
-- ---------------------------------------------------------------------------
create table public.tenant_settings (
  tenant_id            uuid primary key references public.tenant(id) on delete cascade,
  vat_rate             numeric(6,4) not null default 0.1500,   -- 15%
  currency_code        text not null default 'NAD',
  currency_symbol      text not null default 'N$',
  -- Coil mass constants (spec §7 / §16): mass_per_m = k * gauge_mm at base width.
  k_coloured           numeric(10,4) not null default 7.5270,  -- Z-coated (Coloured) steel
  k_zincal             numeric(10,4) not null default 7.2090,  -- AZ/AM (Zincal) steel
  coil_base_width_mm   numeric(10,2) not null default 925.00,
  -- Aluminium 0.8mm provisional (spec §7 / §15 open item) — flagged for confirm.
  aluminium_08_mass_per_m numeric(10,4) not null default 2.0000,
  aluminium_08_confirmed  boolean not null default false,
  -- Escape hatch for future settings without a migration.
  extra                jsonb not null default '{}'::jsonb,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now()
);

create trigger trg_tenant_settings_updated_at
  before update on public.tenant_settings
  for each row execute function public.set_updated_at();

-- ============================================================================
-- SEED — the Founder plan and Country Roofing as the first tenant.
-- ============================================================================

-- Founder plan: free, every Phase 1 feature enabled, unlimited seats.
insert into public.plan (code, name, price_amount, price_currency, seat_allowance, feature_flags)
values (
  'founder',
  'Founder',
  0,
  'ZAR',
  null,  -- unlimited seats
  jsonb_build_object(
    'dashboard',            true,
    'customers',            true,
    'catalogue_pricing',    true,
    'stock',                true,
    'stock_import',         true,
    'qto',                  true,
    'quote',                true,
    'customer_order',       true,
    'manufacturing_order',  true,
    'substitution',         true,
    'admin_settings',       true
  )
);

-- Country Roofing tenant (Namibia, NAD / N$).
insert into public.tenant (name, slug, status, currency_code, currency_symbol)
values ('Country Roofing', 'country-roofing', 'active', 'NAD', 'N$');

-- Subscribe Country Roofing to Founder (free).
insert into public.subscription (tenant_id, plan_id, billing_status)
select t.id, p.id, 'free'
from public.tenant t, public.plan p
where t.slug = 'country-roofing' and p.code = 'founder';

-- Default settings for Country Roofing (VAT 15%, NAD, coil constants).
insert into public.tenant_settings (tenant_id)
select id from public.tenant where slug = 'country-roofing';
