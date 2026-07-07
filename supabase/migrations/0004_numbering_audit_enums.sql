-- ============================================================================
-- Opticoil — Migration 0004: Numbering, audit log & reference config (spec §3, §16)
-- ----------------------------------------------------------------------------
--   * reference lookups  — enums stored as DATA (customer types, profiles,
--                          coatings/corrosion rank, units, doc types, ...)
--   * document_counter   — per-tenant, per-type, per-year atomic counters
--   * next_document_number() — hands out QTO-2026-0001 etc. without gaps/collisions
--   * audit_log          — entity/action/actor/before/after for the changes
--                          that matter (price overrides, reservations, status)
-- ============================================================================

-- ---------------------------------------------------------------------------
-- Global reference lookups. These are domain constants shared by all tenants,
-- stored as data (spec §2 config-as-data) so labels/mappings become editable
-- and new values can be added without code changes. Read-only to app users.
-- ---------------------------------------------------------------------------

create table public.customer_type (
  code text primary key, name text not null, sort_order int not null default 0
);
insert into public.customer_type (code, name, sort_order) values
  ('contractor','Contractor',1), ('retail','Retail',2),
  ('project','Project',3), ('private','Private',4);

create table public.payment_terms (
  code text primary key, name text not null
);
insert into public.payment_terms (code, name) values
  ('account','Account'), ('cod','Cash on delivery');

-- Price classes A/B/C with the greyed, DISPLAY-ONLY volume bands (spec §6).
-- min/max sqm are guidance only and never drive a price.
create table public.price_class (
  code        text primary key,       -- 'A','B','C'
  name        text not null,
  band_min_sqm numeric(12,2),         -- display-only guidance
  band_max_sqm numeric(12,2),         -- null = open-ended
  band_label  text not null,
  sort_order  int not null default 0
);
insert into public.price_class (code, name, band_min_sqm, band_max_sqm, band_label, sort_order) values
  ('A','Class A', 3000, null,  '3000+ sqm', 1),
  ('B','Class B', 500,  2999,  '500–2999 sqm', 2),
  ('C','Class C', 0,    499,   '0–499 sqm', 3);

create table public.product_category (
  code text primary key, name text not null, sort_order int not null default 0
);
insert into public.product_category (code, name, sort_order) values
  ('sheeting','Sheeting',1), ('flashing','Flashing',2), ('fastener','Fastener',3),
  ('insulation','Insulation',4), ('accessory','Accessory',5),
  ('turbine','Turbine',6), ('fee','Fee',7);

-- Sheeting profiles and their cover widths (spec §16). Formula-driven sqm
-- pricing divides by (cover_width_mm / 1000), so this mapping is data.
create table public.profile (
  code           text primary key,     -- 'titelok','ibr','corrugated'
  name           text not null,
  cover_width_mm numeric(8,2) not null,
  sort_order     int not null default 0
);
insert into public.profile (code, name, cover_width_mm, sort_order) values
  ('titelok','Titelok',700,1), ('ibr','IBR',686,2), ('corrugated','Corrugated',762,3);

create table public.finish (
  code text primary key, name text not null, sort_order int not null default 0
);
insert into public.finish (code, name, sort_order) values
  ('zincalume','Zincalume',1), ('coloured','Coloured',2), ('aluminium','Aluminium',3);

-- Coatings -> material family -> corrosion rank (spec §8, §16).
-- corrosion_rank: HIGHER = more corrosion-resistant. AZ/AM/AL rank above plain
-- Z for the coastal substitution floor. Ranking is PROVISIONAL (spec §15 open
-- item) — confirm ordering before the substitution engine ships.
create table public.coating (
  code            text primary key,    -- 'Z200','AZ150','AL', ...
  name            text not null,
  material_family text not null check (material_family in ('steel','aluminium')),
  corrosion_rank  int not null,        -- higher = better; provisional
  is_provisional  boolean not null default true,
  sort_order      int not null default 0
);
insert into public.coating (code, name, material_family, corrosion_rank, sort_order) values
  ('Z200','Z200 (galvanised)',   'steel',      10, 1),
  ('Z275','Z275 (galvanised)',   'steel',      20, 2),
  ('AZ70','AZ70 (Zincalume)',    'steel',      30, 3),
  ('AZ100','AZ100 (Zincalume)',  'steel',      40, 4),
  ('AZ150','AZ150 (Zincalume)',  'steel',      50, 5),
  ('AZ200','AZ200 (Zincalume)',  'steel',      60, 6),
  ('AM80','AM80 (aluzinc-mag)',  'steel',      70, 7),
  ('AM100','AM100 (aluzinc-mag)','steel',      80, 8),
  ('AM150','AM150 (aluzinc-mag)','steel',      90, 9),
  ('AL','AL (aluminium)',        'aluminium', 100, 10);

create table public.unit_of_measure (
  code text primary key, name text not null, sort_order int not null default 0
);
insert into public.unit_of_measure (code, name, sort_order) values
  ('lineal_m','Lineal metre',1), ('sqm','Square metre',2),
  ('each','Each',3), ('roll','Roll',4), ('kg','Kilogram',5);

-- Pricing modes and the snapshot price-source enum (spec §3, §6).
create table public.pricing_mode (
  code text primary key, name text not null
);
insert into public.pricing_mode (code, name) values
  ('direct','Direct (manual class price)'), ('markup','Markup (cost + class %)');

create table public.price_source (
  code text primary key, name text not null
);
insert into public.price_source (code, name) values
  ('class','Class price'), ('override','Manual override'),
  ('markup','Cost + markup'), ('poa','Price on application');

-- Document types and their human-readable prefixes (spec §3 numbering).
create table public.document_type (
  code   text primary key,   -- 'qto','quote','customer_order','manufacturing_order'
  name   text not null,
  prefix text not null       -- 'QTO','QUO','CO','MO'
);
insert into public.document_type (code, name, prefix) values
  ('qto','QTO',  'QTO'),
  ('quote','Quote','QUO'),
  ('customer_order','Customer Order','CO'),
  ('manufacturing_order','Manufacturing Order','MO');

-- ---------------------------------------------------------------------------
-- document_counter — per tenant, per doc type, per year. The atomic upsert in
-- next_document_number() guarantees numbers never collide or skip (spec §3).
-- ---------------------------------------------------------------------------
create table public.document_counter (
  tenant_id uuid not null references public.tenant(id) on delete cascade,
  doc_type  text not null references public.document_type(code),
  year      int  not null,
  last_seq  int  not null default 0,
  primary key (tenant_id, doc_type, year)
);

-- next_document_number: returns e.g. 'QTO-2026-0001' for the CURRENT tenant.
-- SECURITY DEFINER + derives tenant from current_tenant_id() so a client can
-- never mint numbers for another tenant. Atomic via INSERT ... ON CONFLICT.
create or replace function public.next_document_number(p_doc_type text)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_tenant uuid := public.current_tenant_id();
  v_year   int  := extract(year from now())::int;
  v_prefix text;
  v_seq    int;
begin
  if v_tenant is null then
    raise exception 'next_document_number: no current tenant in context';
  end if;

  select prefix into v_prefix from public.document_type where code = p_doc_type;
  if v_prefix is null then
    raise exception 'next_document_number: unknown document type %', p_doc_type;
  end if;

  insert into public.document_counter (tenant_id, doc_type, year, last_seq)
  values (v_tenant, p_doc_type, v_year, 1)
  on conflict (tenant_id, doc_type, year)
  do update set last_seq = public.document_counter.last_seq + 1
  returning last_seq into v_seq;

  return v_prefix || '-' || v_year || '-' || lpad(v_seq::text, 4, '0');
end;
$$;

-- ---------------------------------------------------------------------------
-- audit_log — beyond per-row created_by/updated_by. Records the changes that
-- matter: price overrides, reservations, and every status transition (spec §3).
-- ---------------------------------------------------------------------------
create table public.audit_log (
  id          uuid primary key default gen_random_uuid(),
  tenant_id   uuid not null references public.tenant(id) on delete cascade,
  entity_type text not null,          -- 'quote', 'coil', 'customer_order', ...
  entity_id   uuid,
  action      text not null,          -- 'status_change','price_override','reservation',...
  actor_id    uuid references auth.users(id),
  before      jsonb,
  after       jsonb,
  note        text,
  created_at  timestamptz not null default now()
);
create index idx_audit_log_tenant   on public.audit_log(tenant_id, created_at desc);
create index idx_audit_log_entity   on public.audit_log(entity_type, entity_id);

-- ---------------------------------------------------------------------------
-- RLS: reference lookups are read-only to authenticated; document_counter is
-- locked (only the definer function touches it); audit_log is tenant-scoped.
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array[
    'customer_type','payment_terms','price_class','product_category','profile',
    'finish','coating','unit_of_measure','pricing_mode','price_source','document_type'
  ] loop
    execute format('alter table public.%I enable row level security;', t);
    execute format('create policy %I on public.%I for select to authenticated using (true);',
                   t || '_read', t);
  end loop;
end $$;

alter table public.document_counter enable row level security;  -- no policies: locked

alter table public.audit_log enable row level security;
create policy audit_log_read on public.audit_log
  for select to authenticated using (tenant_id = public.current_tenant_id());
create policy audit_log_insert on public.audit_log
  for insert to authenticated with check (tenant_id = public.current_tenant_id());
