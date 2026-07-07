-- ============================================================================
-- Opticoil — Migration 0005: Function hardening (security advisor follow-ups)
-- ----------------------------------------------------------------------------
-- * Pin search_path on set_updated_at (prevents search_path hijacking).
-- * Lock down SECURITY DEFINER functions:
--     - handle_new_user is a trigger only — no one should call it via the API.
--     - current_tenant_id / has_role / next_document_number are for signed-in
--       users only; revoke the anonymous role's ability to call them.
--   (authenticated must keep EXECUTE on current_tenant_id/has_role because the
--    RLS policies evaluate them as the calling role.)
-- ============================================================================

create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

-- handle_new_user: trigger-only. Remove all API-facing execute grants.
revoke execute on function public.handle_new_user() from public, anon, authenticated;

-- Helpers & numbering: no anonymous access.
revoke execute on function public.current_tenant_id()           from anon;
revoke execute on function public.has_role(text)                from anon;
revoke execute on function public.next_document_number(text)    from anon, public;
