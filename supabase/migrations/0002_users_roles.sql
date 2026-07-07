-- ============================================================================
-- Opticoil — Migration 0002: Users & roles (spec §4)
-- ----------------------------------------------------------------------------
--   * profiles        — one row per login (auth.users), bound to ONE tenant
--   * app_role        — the four role types (lookup / config-as-data)
--   * user_role       — additive roles: a user may hold several
--   * tenant_bootstrap— maps an email to a tenant + roles on first sign-up,
--                       so the founder auto-becomes Admin without manual SQL
--   * handle_new_user — trigger that provisions the above on sign-up
--
-- A user belongs to exactly one tenant in Phase 1 (profiles.tenant_id).
-- All roles enforced server-side; RLS policies come in 0003.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- profiles — extends Supabase auth.users with tenant membership + display data.
-- id == auth.users.id (1:1). Deleting the auth user cascades the profile.
-- ---------------------------------------------------------------------------
create table public.profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  tenant_id   uuid not null references public.tenant(id) on delete cascade,
  email       text not null,
  full_name   text,
  is_active   boolean not null default true,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create index idx_profiles_tenant on public.profiles(tenant_id);

create trigger trg_profiles_updated_at
  before update on public.profiles
  for each row execute function public.set_updated_at();

-- ---------------------------------------------------------------------------
-- app_role — the role catalogue (spec §4). Data, not hardcoded strings.
-- ---------------------------------------------------------------------------
create table public.app_role (
  code        text primary key,
  name        text not null,
  description text
);

insert into public.app_role (code, name, description) values
  ('estimator',     'Estimator',     'Sheeting layouts/takeoffs; creates and edits QTOs.'),
  ('salesperson',   'Salesperson',   'Creates quotes, manages customers, converts accepted quotes to orders.'),
  ('stock_manager', 'Stock manager', 'Sees the stock pipeline and available-to-promise; manages coil records and imports.'),
  ('admin',         'Admin',         'Tenant owner: manages users, catalogue, pricing, and tenant settings.');

-- ---------------------------------------------------------------------------
-- user_role — additive role grants. A user may hold several roles.
-- tenant_id is carried for RLS scoping and integrity.
-- ---------------------------------------------------------------------------
create table public.user_role (
  user_id     uuid not null references public.profiles(id) on delete cascade,
  tenant_id   uuid not null references public.tenant(id) on delete cascade,
  role_code   text not null references public.app_role(code),
  created_at  timestamptz not null default now(),
  primary key (user_id, role_code)
);

create index idx_user_role_tenant on public.user_role(tenant_id);

-- ---------------------------------------------------------------------------
-- tenant_bootstrap — pre-assigns an email to a tenant + roles for first login.
-- When someone signs up whose email is listed here, handle_new_user() attaches
-- them to that tenant with those roles. This is how the founder becomes Admin
-- without hand-editing the database. Rows are marked consumed, not deleted.
-- ---------------------------------------------------------------------------
create table public.tenant_bootstrap (
  email       text primary key,
  tenant_id   uuid not null references public.tenant(id) on delete cascade,
  roles       text[] not null default array['admin']::text[],
  full_name   text,
  consumed_at timestamptz,
  created_at  timestamptz not null default now()
);

-- Founder gets all four roles so a solo operator can exercise every screen.
insert into public.tenant_bootstrap (email, tenant_id, roles, full_name)
select 'pukuworks@gmail.com', id,
       array['admin','estimator','salesperson','stock_manager']::text[],
       'Country Roofing Admin'
from public.tenant where slug = 'country-roofing';

-- ---------------------------------------------------------------------------
-- handle_new_user — provisions a profile + roles when a matching auth user
-- signs up. SECURITY DEFINER so the auth-schema trigger can write public tables.
-- If the email has no bootstrap row, no profile is created (they'd be handled
-- by an invite flow in a later phase) — this keeps stray sign-ups tenant-less.
-- ---------------------------------------------------------------------------
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  b public.tenant_bootstrap%rowtype;
  r text;
begin
  select * into b from public.tenant_bootstrap
  where lower(email) = lower(new.email) and consumed_at is null;

  if not found then
    return new;  -- no bootstrap: leave provisioning to a future invite flow
  end if;

  insert into public.profiles (id, tenant_id, email, full_name)
  values (new.id, b.tenant_id, new.email,
          coalesce(b.full_name, new.raw_user_meta_data->>'full_name'));

  foreach r in array b.roles loop
    insert into public.user_role (user_id, tenant_id, role_code)
    values (new.id, b.tenant_id, r)
    on conflict do nothing;
  end loop;

  update public.tenant_bootstrap set consumed_at = now() where email = b.email;

  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();
