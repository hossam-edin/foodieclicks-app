-- Foodieclicks Phase 8: helper-function execute privileges
-- (attacker review 2026-12-24, verified against migrations 001-011).
--
-- Supabase grants EXECUTE on new public functions directly to anon and
-- authenticated via default privileges. Several internal helpers were
-- revoked only "from public, anon", which does NOT remove the direct
-- authenticated grant. Those helpers (employee_by_ref, record_by_ref,
-- stock_item_by_ref, supplier_by_ref, purchase_by_ref, source_by_ref,
-- default_source, employee_entitlements, hr_document_alert_count,
-- restaurant_today, is_locked_date, require_locked_open, actor_label)
-- have no membership check: any signed-in user who knows a restaurant
-- UUID (exposed by get_public_menu) plus a record ref could read full
-- employee/accounting/stock rows of another restaurant.
--
-- Fix: revoke execute from public, anon AND authenticated for every
-- internal helper, and stop the leak recurring by revoking the default
-- privileges so future functions start closed and must be granted
-- explicitly. RLS-policy helpers (is_member, member_role, is_owner,
-- has_grant, shares_restaurant_with, is_platform_admin, can_*,
-- storage_restaurant_id) keep their authenticated grant: policies run
-- as the querying user and those helpers only answer about the caller.
-- Guarded client RPCs keep their grants unchanged.
--
-- NOTE: alter default privileges only affects functions created later
-- by the role running this migration (postgres in the Supabase SQL
-- editor). Run it there, not via a different role.

begin;

revoke all on function
  public.handle_new_user(),
  public.touch_updated_at(),
  public.restaurant_today(uuid),
  public.is_locked_date(uuid, date),
  public.require_locked_open(uuid, date),
  public.actor_label(uuid),
  public.stock_item_by_ref(uuid, text),
  public.supplier_by_ref(uuid, text),
  public.purchase_by_ref(uuid, text),
  public.record_by_ref(uuid, text),
  public.source_by_ref(uuid, text),
  public.default_source(uuid, text, text),
  public.employee_by_ref(uuid, text),
  public.employee_entitlements(uuid, public.employees),
  public.hr_document_alert_count(uuid)
  from public, anon, authenticated;

-- Belt and braces: re-assert the helpers already revoked in earlier
-- migrations, in case any were recreated since.
revoke all on function
  public.write_audit(uuid, text, text, text, jsonb),
  public.enforce_order_transition(),
  public.menu_json(uuid, boolean),
  public.seed_inventory_defaults(uuid),
  public.inventory_json(uuid),
  public.receive_purchase_internal(uuid, jsonb),
  public.correct_purchase_internal(uuid, jsonb),
  public.pay_purchase_remaining_internal(uuid, jsonb),
  public.seed_accounting_defaults(uuid),
  public.record_json(public.accounting_records),
  public.records_json(uuid),
  public.check_record_permission(uuid, text),
  public.resolve_record_employee(),
  public.plan_features(text),
  public.ensure_subscription(uuid),
  public.plan_allows(uuid, text),
  public.ai_used_this_month(uuid)
  from public, anon, authenticated;

-- Future functions start closed: no implicit execute for anon or
-- authenticated. Every new client RPC must grant execute explicitly,
-- and the isolation test's whitelist check fails on anything else.
alter default privileges in schema public
  revoke execute on functions from public, anon, authenticated;

commit;
