-- ============================================================================
-- Opticoil — Migration 0003: Row-Level Security & tenant isolation (spec §3)
-- ----------------------------------------------------------------------------
-- Tenant isolation is enforced by the DATABASE, not the client. Every request
-- is scoped to the caller's tenant via current_tenant_id(), which resolves the
-- tenant from the logged-in user's profile. Two tenants can never see each
-- other's rows even if the app code has a bug.
--
-- Approach: SECURITY DEFINER helpers read profiles/user_role bypassing RLS
-- (so policies that call them don't recurse), and every tenant-scoped table
-- gets policies keyed on current_tenant_id().
-- ============================================================================

-- ---------------------------------------------------------------------------
-- Helpers. STABLE + SECURITY DEFINER so they run once per query and can read
-- the lookup tables without tripping the very policies we're defining.
-- ---------------------------------------------------------------------------
create or replace function public.current_tenant_id()
returns uuid
language sql
stable
security definer
set search_path = public
as $$
  select tenant_id from public.profiles where id = auth.uid();
$$;

create or replace function public.has_role(role_code text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.user_role ur
    where ur.user_id = auth.uid()
      and ur.role_code = has_role.role_code
  );
$$;

-- ---------------------------------------------------------------------------
-- Enable RLS everywhere. Once enabled with no matching policy, access is
-- denied by default — which is exactly what we want for tenant_bootstrap.
-- ---------------------------------------------------------------------------
alter table public.plan             enable row level security;
alter table public.app_role         enable row level security;
alter table public.tenant           enable row level security;
alter table public.subscription     enable row level security;
alter table public.tenant_settings  enable row level security;
alter table public.profiles         enable row level security;
alter table public.user_role        enable row level security;
alter table public.tenant_bootstrap enable row level security;

-- ---- Global lookups: readable by any authenticated user -------------------
create policy plan_read     on public.plan     for select to authenticated using (true);
create policy app_role_read on public.app_role for select to authenticated using (true);

-- ---- tenant: see & (admin) edit only your own company --------------------
create policy tenant_read on public.tenant
  for select to authenticated
  using (id = public.current_tenant_id());

create policy tenant_admin_update on public.tenant
  for update to authenticated
  using (id = public.current_tenant_id() and public.has_role('admin'))
  with check (id = public.current_tenant_id());

-- ---- subscription: read-only view of your own plan (Phase 1) -------------
create policy subscription_read on public.subscription
  for select to authenticated
  using (tenant_id = public.current_tenant_id());

-- ---- tenant_settings: read for all; edit for admins ----------------------
create policy tenant_settings_read on public.tenant_settings
  for select to authenticated
  using (tenant_id = public.current_tenant_id());

create policy tenant_settings_admin_update on public.tenant_settings
  for update to authenticated
  using (tenant_id = public.current_tenant_id() and public.has_role('admin'))
  with check (tenant_id = public.current_tenant_id());

-- ---- profiles: see everyone in your tenant; edit self or (admin) anyone --
create policy profiles_read on public.profiles
  for select to authenticated
  using (tenant_id = public.current_tenant_id());

create policy profiles_update on public.profiles
  for update to authenticated
  using (id = auth.uid()
         or (tenant_id = public.current_tenant_id() and public.has_role('admin')))
  with check (tenant_id = public.current_tenant_id());

create policy profiles_admin_insert on public.profiles
  for insert to authenticated
  with check (tenant_id = public.current_tenant_id() and public.has_role('admin'));

-- ---- user_role: see your tenant's grants; admins manage them -------------
create policy user_role_read on public.user_role
  for select to authenticated
  using (tenant_id = public.current_tenant_id());

create policy user_role_admin_write on public.user_role
  for all to authenticated
  using (tenant_id = public.current_tenant_id() and public.has_role('admin'))
  with check (tenant_id = public.current_tenant_id() and public.has_role('admin'));

-- tenant_bootstrap: RLS enabled, NO policies -> no client access at all.
-- Only the SECURITY DEFINER handle_new_user() trigger touches it.
