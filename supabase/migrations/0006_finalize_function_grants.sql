-- ============================================================================
-- Opticoil — Migration 0006: Finalize function grants
-- ----------------------------------------------------------------------------
-- anon still inherited EXECUTE on current_tenant_id/has_role via the PUBLIC
-- role. Revoke from PUBLIC and grant explicitly to authenticated only.
--
-- NOTE (intentional, will still show in the advisor):
--   * authenticated CAN execute current_tenant_id()/has_role() — required,
--     because the RLS policies evaluate them as the calling role. They expose
--     only the caller's OWN tenant/role, so this is safe by design.
--   * document_counter / tenant_bootstrap have RLS on with no policies — a
--     deliberate hard lock; only SECURITY DEFINER internals touch them.
-- ============================================================================

revoke execute on function public.current_tenant_id() from public;
revoke execute on function public.has_role(text)      from public;

grant execute on function public.current_tenant_id() to authenticated;
grant execute on function public.has_role(text)      to authenticated;
