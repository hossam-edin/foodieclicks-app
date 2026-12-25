-- Foodieclicks migration 016: approved plan split enforcement (2026-12-25).
-- Split approved by Hossam:
--   E-Menu: digital menu + QR only (no orders/Daily Post/accounting/
--           inventory/HR/AI/admin).
--   Menu:   E-Menu + guest orders + Daily Post (+ free photo session,
--           a service, not a software feature).
--   Growth: Menu + accounting + inventory/stock + employees/HR.
--           NO AI, NO advanced admin.
--   Pro:    Growth + AI tools + advanced admin & billing
--           (+ dedicated account manager, a service).
-- Owners can no longer self-activate a plan/cycle change (or cancel/
-- resume): they send a request (request_plan_change, recorded in
-- subscription_events + audit); only a platform admin (platform_admins,
-- migration 001; is_platform_admin) activates via set_subscription,
-- after payment. Prices are confirmed by email, never in the app.
-- Enforcement is central where possible: the can_* role helpers now also
-- require the plan feature, which gates every RPC and RLS policy that
-- already used them (orders update, stock/accounting selects, HR,
-- supplier costs, salary/identity details). RPCs that checked
-- member_role() directly (migration 010 list) get an explicit
-- assert_plan. Bodies below are copied from each function's latest
-- definition (004/006/008/010) with only the guard/message changed;
-- accounting accuracy (014) and menu themes (015) are untouched
-- (accounting_summary/upsert_accounting_record gate via
-- can_view_accounting/check_record_permission, menu_json unchanged).
-- plan_allows is re-asserted in its migration-011 form (platform admin
-- bypass only inside a restaurant they are a member of), so this file
-- is correct whether or not 011 was applied before it.
-- Apply AFTER 014 and 015. Do not apply before the matching app build
-- (2026-12-25-plan-split) is ready to deploy with it.

begin;

-- ------------------------------------------------------------ plan matrix
create or replace function public.plan_features(p_plan_id text)
returns jsonb language sql immutable set search_path = '' as $$
  select case p_plan_id
    when 'emenu' then '{"menu":true,"orders":false,"accounting":false,"hr":false,"stock":false,"dailyPost":false,"ai":false,"admin":false}'::jsonb
    when 'menu' then '{"menu":true,"orders":true,"accounting":false,"hr":false,"stock":false,"dailyPost":true,"ai":false,"admin":false}'::jsonb
    when 'growth' then '{"menu":true,"orders":true,"accounting":true,"hr":true,"stock":true,"dailyPost":true,"ai":false,"admin":false}'::jsonb
    when 'pro' then '{"menu":true,"orders":true,"accounting":true,"hr":true,"stock":true,"dailyPost":true,"ai":true,"admin":true}'::jsonb
    else '{"menu":true,"orders":false,"accounting":false,"hr":false,"stock":false,"dailyPost":false,"ai":false,"admin":false}'::jsonb
  end
$$;

create or replace function public.plan_allows(
  p_restaurant_id uuid, p_feature text)
returns boolean language sql stable security definer set search_path = '' as $$
  select (public.is_platform_admin() and public.is_member(p_restaurant_id))
      or coalesce((public.plan_features(coalesce(
           (select plan_id from public.subscriptions
             where restaurant_id = p_restaurant_id), 'emenu'))
           ->> p_feature)::boolean, false)
$$;

-- Internal guard: raises 42501 with a clear, plan-specific message.
create or replace function public.assert_plan(
  p_restaurant_id uuid, p_feature text)
returns void language plpgsql stable security definer
set search_path = '' as $$
begin
  if not public.plan_allows(p_restaurant_id, p_feature) then
    raise exception '%', case p_feature
      when 'orders' then 'online ordering is not included in this restaurant plan'
      when 'dailyPost' then 'Daily Post is included from the Menu plan upward'
      when 'accounting' then 'accounting is included from the Growth plan upward'
      when 'stock' then 'inventory is included from the Growth plan upward'
      when 'hr' then 'employees/HR is included from the Growth plan upward'
      when 'ai' then 'AI tools are included in the Pro plan'
      when 'admin' then 'advanced admin and billing are included in the Pro plan'
      else 'this feature is not included in this restaurant plan' end
      using errcode = '42501';
  end if;
end $$;

revoke all on function public.plan_features(text),
  public.plan_allows(uuid, text),
  public.assert_plan(uuid, text)
  from public, anon, authenticated;

-- ------------------------------------------- role helpers now check plan
-- can_* stay executable by authenticated (RLS policies call them as the
-- querying user; they only answer about the caller). Inside these
-- security-definer helpers, plan_allows runs as the function owner, so
-- its revoke from authenticated does not break policies.
create or replace function public.can_work_orders(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(public.member_role(p_restaurant_id)
                  in ('owner','manager','cashier'), false)
     and public.plan_allows(p_restaurant_id, 'orders')
$$;

create or replace function public.can_view_inventory(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(public.member_role(p_restaurant_id)
                  in ('owner','manager','stock_manager','accountant'), false)
     and public.plan_allows(p_restaurant_id, 'stock')
$$;

create or replace function public.can_manage_stock(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(public.member_role(p_restaurant_id)
                  in ('owner','manager','stock_manager'), false)
     and public.plan_allows(p_restaurant_id, 'stock')
$$;

create or replace function public.can_supplier_costs(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.has_grant(p_restaurant_id, 'supplierCosts')
     and public.plan_allows(p_restaurant_id, 'stock')
$$;

create or replace function public.can_view_accounting(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(public.member_role(p_restaurant_id)
                  in ('owner','manager','accountant'), false)
     and public.plan_allows(p_restaurant_id, 'accounting')
$$;

create or replace function public.can_salary_details(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.has_grant(p_restaurant_id, 'salaryDetails')
     and public.plan_allows(p_restaurant_id, 'accounting')
$$;

create or replace function public.can_view_hr(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(public.member_role(p_restaurant_id)
                  in ('owner','hr_manager'), false)
     and public.plan_allows(p_restaurant_id, 'hr')
$$;

create or replace function public.can_identity_details(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.has_grant(p_restaurant_id, 'identityDetails')
     and public.plan_allows(p_restaurant_id, 'hr')
$$;

revoke all on function
  public.can_work_orders(uuid), public.can_view_inventory(uuid),
  public.can_manage_stock(uuid), public.can_supplier_costs(uuid),
  public.can_view_accounting(uuid), public.can_salary_details(uuid),
  public.can_view_hr(uuid), public.can_identity_details(uuid)
  from public, anon;


-- -------------------------------------- subscription: request, not self-serve
-- Allow recording owner requests in subscription_events.
do $$
declare v_con text;
begin
  for v_con in
    select conname from pg_constraint
     where conrelid = 'public.subscription_events'::regclass
       and contype = 'c'
       and pg_get_constraintdef(oid) like '%event_type%'
  loop
    execute format('alter table public.subscription_events drop constraint %I', v_con);
  end loop;
end $$;
alter table public.subscription_events
  add constraint subscription_events_event_type_check
  check (event_type in ('created','plan_changed','cycle_changed',
    'cancel_scheduled','resumed','plan_change_requested',
    'cycle_change_requested','cancel_requested','resume_requested'));

create or replace function public.request_plan_change(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_before public.subscriptions;
  v_kind text := coalesce(nullif(p_payload ->> 'kind', ''), 'plan_change');
  v_plan text := coalesce(nullif(p_payload ->> 'planId', ''), '');
  v_cycle text := coalesce(nullif(p_payload ->> 'cycle', ''), '');
begin
  if not public.is_owner(p_restaurant_id) then
    raise exception 'only the owner can request a plan change'
      using errcode = '42501';
  end if;
  if v_kind not in ('plan_change','cycle_change','cancel','resume') then
    raise exception 'invalid plan request' using errcode = '22023';
  end if;
  v_before := public.ensure_subscription(p_restaurant_id);
  if v_plan = '' then v_plan := v_before.plan_id; end if;
  if v_cycle = '' then v_cycle := v_before.cycle; end if;
  if v_plan not in ('emenu','menu','growth','pro')
     or v_cycle not in ('monthly','yearly') then
    raise exception 'invalid plan or cycle' using errcode = '22023';
  end if;
  insert into public.subscription_events
    (restaurant_id, event_type, from_plan, to_plan, cycle, created_by)
  values (p_restaurant_id,
    case v_kind when 'plan_change' then 'plan_change_requested'
                when 'cycle_change' then 'cycle_change_requested'
                when 'cancel' then 'cancel_requested'
                else 'resume_requested' end,
    v_before.plan_id, v_plan, v_cycle, auth.uid());
  perform public.write_audit(p_restaurant_id, 'subscription.change_requested',
    'subscription', p_restaurant_id::text,
    jsonb_build_object('kind', v_kind, 'from', v_before.plan_id,
                       'to', v_plan, 'cycle', v_cycle));
  -- The subscription itself is unchanged until Foodieclicks activates.
  return jsonb_build_object('requested', true, 'kind', v_kind,
    'planId', v_before.plan_id, 'cycle', v_before.cycle,
    'requestedPlanId', v_plan, 'requestedCycle', v_cycle);
end $$;
revoke all on function public.request_plan_change(uuid, jsonb)
  from public, anon;
grant execute on function public.request_plan_change(uuid, jsonb)
  to authenticated;

-- set_subscription (from 008; activation now platform-admin only)
create or replace function public.set_subscription(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_before public.subscriptions;
  v_after public.subscriptions;
  v_plan text := coalesce(nullif(p_payload ->> 'planId', ''), '');
  v_cycle text := coalesce(nullif(p_payload ->> 'cycle', ''), '');
  v_cancel boolean := coalesce((p_payload ->> 'cancelAtPeriodEnd')::boolean,
                               false);
  v_today date := public.restaurant_today(p_restaurant_id);
begin
  -- Activation is Foodieclicks-only (after payment). Owners send a
  -- request via request_plan_change; they cannot self-activate a plan,
  -- cycle, cancellation or resume here.
  if not public.is_platform_admin() then
    raise exception 'plan changes are activated by Foodieclicks after payment; send a request instead'
      using errcode = '42501';
  end if;
  v_before := public.ensure_subscription(p_restaurant_id);
  if v_plan = '' then v_plan := v_before.plan_id; end if;
  if v_cycle = '' then v_cycle := v_before.cycle; end if;
  if v_plan not in ('emenu','menu','growth','pro')
     or v_cycle not in ('monthly','yearly') then
    raise exception 'invalid plan or cycle' using errcode = '22023';
  end if;
  update public.subscriptions set
    plan_id = v_plan, cycle = v_cycle,
    status = 'active', cancel_at_period_end = v_cancel,
    current_period_start = case
      when v_plan <> v_before.plan_id or v_cycle <> v_before.cycle
      then v_today else current_period_start end,
    renewal_date = case
      when v_plan <> v_before.plan_id or v_cycle <> v_before.cycle
      then v_today + case when v_cycle = 'yearly'
                          then interval '1 year' else interval '1 month' end
      else renewal_date end,
    updated_by = auth.uid()
  where restaurant_id = p_restaurant_id
  returning * into v_after;
  insert into public.subscription_events
    (restaurant_id, event_type, from_plan, to_plan, cycle, created_by)
  values (p_restaurant_id,
    case when v_plan <> v_before.plan_id then 'plan_changed'
         when v_cycle <> v_before.cycle then 'cycle_changed'
         when v_cancel and not v_before.cancel_at_period_end
           then 'cancel_scheduled'
         when not v_cancel and v_before.cancel_at_period_end then 'resumed'
         else 'plan_changed' end,
    v_before.plan_id, v_plan, v_cycle, auth.uid());
  perform public.write_audit(p_restaurant_id, 'subscription.changed',
    'subscription', p_restaurant_id::text,
    jsonb_build_object('from', v_before.plan_id, 'to', v_plan,
                       'cycle', v_cycle, 'cancelAtPeriodEnd', v_cancel));
  return jsonb_build_object('planId', v_after.plan_id,
    'cycle', v_after.cycle, 'status', v_after.status,
    'renewal', v_after.renewal_date,
    'cancelAtPeriodEnd', v_after.cancel_at_period_end);
end $$;
revoke all on function public.set_subscription(uuid, jsonb)
  from public, anon;
grant execute on function public.set_subscription(uuid, jsonb)
  to authenticated;


-- --------------------------- direct-guard RPCs get an explicit plan check

-- reopen_day: latest body + assert_plan('accounting')
create or replace function public.reopen_day(
  p_restaurant_id uuid, p_date date, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.day_closings;
begin
  if not coalesce(public.member_role(p_restaurant_id) = 'owner', false) then
    raise exception 'reopening a locked day needs the owner' using errcode = '42501';
  end if;
  perform public.assert_plan(p_restaurant_id, 'accounting');
  if coalesce(trim(p_reason), '') = '' then
    raise exception 'reason to reopen is required' using errcode = 'P0001';
  end if;
  select * into v_row from public.day_closings
   where restaurant_id = p_restaurant_id and closing_date = p_date;
  if not found then raise exception 'closing not found' using errcode = 'P0002'; end if;
  update public.day_closings set locked = false,
    reopen_log = reopen_log || jsonb_build_object(
      'reason', trim(p_reason), 'at', now(), 'by', auth.uid())
   where restaurant_id = p_restaurant_id and closing_date = p_date;
  update public.ops_settings set locked_through = null
   where restaurant_id = p_restaurant_id and locked_through = p_date;
  perform public.write_audit(p_restaurant_id, 'accounting.day_reopened',
    'day_closing', p_date::text, jsonb_build_object('reason', trim(p_reason)));
  return jsonb_build_object('date', p_date, 'locked', false);
end $$;

-- delete_trashed_record: latest body + assert_plan('accounting')
create or replace function public.delete_trashed_record(
  p_restaurant_id uuid, p_ref text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.accounting_records;
begin
  if not coalesce(public.member_role(p_restaurant_id) in ('owner','accountant'), false) then
    raise exception 'permanent delete needs owner or accountant'
      using errcode = '42501';
  end if;
  perform public.assert_plan(p_restaurant_id, 'accounting');
  v_row := public.record_by_ref(p_restaurant_id, p_ref);
  if v_row.id is null or v_row.trashed_at is null then
    return jsonb_build_object('deleted', false);
  end if;
  perform public.require_locked_open(p_restaurant_id, v_row.record_date);
  delete from public.accounting_records where id = v_row.id;
  perform public.write_audit(p_restaurant_id, 'accounting.record_deleted',
    'accounting_record', v_row.id::text, '{}'::jsonb);
  return jsonb_build_object('deleted', true);
end $$;

-- upsert_order_accounting: latest body + assert_plan('accounting')
create or replace function public.upsert_order_accounting(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.accounting_records; v_date date;
begin
  if not coalesce(public.member_role(p_restaurant_id) in ('owner','manager','cashier','accountant'), false) then
    raise exception 'order accounting needs an operations role' using errcode = '42501';
  end if;
  perform public.assert_plan(p_restaurant_id, 'accounting');
  v_date := coalesce(nullif(p_payload ->> 'date', '')::date,
                     public.restaurant_today(p_restaurant_id));
  perform public.require_locked_open(p_restaurant_id, v_date);
  insert into public.accounting_records (restaurant_id, client_ref,
    record_type, record_date, title, category, source_id, amount, method,
    status, notes, vat_amount, service_amount, channel, order_ref, created_by)
  values (p_restaurant_id, nullif(p_payload ->> 'id', ''), 'revenue', v_date,
    coalesce(nullif(trim(p_payload ->> 'title'), ''), 'QR order'),
    'QR orders',
    public.default_source(p_restaurant_id,
      coalesce(nullif(p_payload ->> 'method', ''), 'cash'), 'revenue'),
    coalesce((p_payload ->> 'amount')::numeric, 0),
    coalesce(nullif(p_payload ->> 'method', ''), 'cash'), 'paid',
    coalesce(p_payload ->> 'notes', ''),
    greatest(0, coalesce((p_payload ->> 'vatAmount')::numeric, 0)),
    greatest(0, coalesce((p_payload ->> 'serviceAmount')::numeric, 0)),
    'qr', nullif(p_payload ->> 'orderRef', ''), auth.uid())
  on conflict (restaurant_id, order_ref)
    where order_ref is not null and trashed_at is null
  do update set amount = excluded.amount, method = excluded.method,
    vat_amount = excluded.vat_amount, service_amount = excluded.service_amount,
    notes = excluded.notes
  returning * into v_row;
  return jsonb_build_object('id', coalesce(v_row.client_ref, v_row.id::text));
end $$;

-- remove_order_accounting: latest body + assert_plan('accounting')
create or replace function public.remove_order_accounting(
  p_restaurant_id uuid, p_order_ref text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not coalesce(public.member_role(p_restaurant_id) in ('owner','manager','cashier','accountant'), false) then
    raise exception 'order accounting needs an operations role' using errcode = '42501';
  end if;
  perform public.assert_plan(p_restaurant_id, 'accounting');
  delete from public.accounting_records
   where restaurant_id = p_restaurant_id and order_ref = p_order_ref
     and not public.is_locked_date(p_restaurant_id, record_date);
  return jsonb_build_object('removed', true);
end $$;

-- upsert_money_source: latest body + assert_plan('accounting')
create or replace function public.upsert_money_source(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.money_sources;
begin
  if not coalesce(public.member_role(p_restaurant_id) in ('owner','accountant','manager'), false) then
    raise exception 'sources need owner, accountant or manager' using errcode = '42501';
  end if;
  perform public.assert_plan(p_restaurant_id, 'accounting');
  insert into public.money_sources (restaurant_id, client_ref, name,
    source_type, is_active)
  values (p_restaurant_id, nullif(p_payload ->> 'id', ''),
    trim(p_payload ->> 'name'),
    coalesce(nullif(p_payload ->> 'type', ''), 'expenseSource'),
    coalesce((p_payload ->> 'active')::boolean, true))
  on conflict (restaurant_id, client_ref) where client_ref is not null
  do update set name = excluded.name, source_type = excluded.source_type,
    is_active = excluded.is_active
  returning * into v_row;
  return jsonb_build_object('id', coalesce(v_row.client_ref, v_row.id::text));
end $$;

-- delete_money_source: latest body + assert_plan('accounting')
create or replace function public.delete_money_source(
  p_restaurant_id uuid, p_ref text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.money_sources;
begin
  if not coalesce(public.member_role(p_restaurant_id) in ('owner','accountant','manager'), false) then
    raise exception 'sources need owner, accountant or manager' using errcode = '42501';
  end if;
  perform public.assert_plan(p_restaurant_id, 'accounting');
  v_row := public.source_by_ref(p_restaurant_id, p_ref);
  if v_row.id is null then return jsonb_build_object('deleted', false); end if;
  if exists (select 1 from public.accounting_records where source_id = v_row.id) then
    raise exception 'this source has records; deactivate it instead of deleting'
      using errcode = 'P0001';
  end if;
  delete from public.money_sources where id = v_row.id;
  return jsonb_build_object('deleted', true);
end $$;

-- decide_adjustment: latest body + assert_plan('stock')
create or replace function public.decide_adjustment(
  p_restaurant_id uuid, p_ref text, p_approve boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_mv public.stock_movements;
begin
  if not coalesce(public.member_role(p_restaurant_id) = 'owner', false) then
    raise exception 'owner approval required' using errcode = '42501';
  end if;
  perform public.assert_plan(p_restaurant_id, 'stock');
  select * into v_mv from public.stock_movements
   where restaurant_id = p_restaurant_id
     and (client_ref = p_ref or id::text = p_ref)
   for update;
  if not found then raise exception 'adjustment not found' using errcode = 'P0002'; end if;
  if v_mv.status <> 'pendingApproval' then
    return jsonb_build_object('status', v_mv.status);
  end if;
  perform public.require_locked_open(p_restaurant_id,
    public.restaurant_today(p_restaurant_id));
  if p_approve then
    update public.stock_items set qty = round(qty + v_mv.qty, 3)
     where id = v_mv.stock_item_id;
    update public.stock_movements set status = 'applied',
      approved_by = auth.uid(), approved_at = now() where id = v_mv.id;
  else
    update public.stock_movements set status = 'rejected',
      rejected_by = auth.uid(), rejected_at = now() where id = v_mv.id;
  end if;
  perform public.write_audit(p_restaurant_id,
    case when p_approve then 'stock.adjustment_approved'
         else 'stock.adjustment_rejected' end,
    'stock_movement', v_mv.id::text, '{}'::jsonb);
  return jsonb_build_object('status',
    case when p_approve then 'applied' else 'rejected' end);
end $$;

-- record_consumption: latest body + assert_plan('stock')
create or replace function public.record_consumption(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_item public.stock_items; v_mv public.stock_movements;
  v_qty numeric := coalesce((p_payload ->> 'qty')::numeric, 0);
  v_actor record; v_date date := public.restaurant_today(p_restaurant_id);
begin
  if not coalesce(public.member_role(p_restaurant_id) in ('owner','manager','stock_manager','cashier'), false) then
    raise exception 'consumption needs an operations role' using errcode = '42501';
  end if;
  perform public.assert_plan(p_restaurant_id, 'stock');
  if v_qty <= 0 then
    raise exception 'quantity must be above zero' using errcode = 'P0001';
  end if;
  perform public.require_locked_open(p_restaurant_id, v_date);
  v_item := public.stock_item_by_ref(p_restaurant_id, p_payload ->> 'stockId');
  if v_item.id is null then raise exception 'stock item not found' using errcode = 'P0002'; end if;
  select * into v_actor from public.actor_label(p_restaurant_id);
  insert into public.stock_movements (restaurant_id, client_ref, stock_item_id,
    movement_date, movement_type, qty, reason, status, unit_cost_at_time,
    actor_user_id, actor_name, actor_role, order_ref, kind)
  values (p_restaurant_id, nullif(p_payload ->> 'id', ''), v_item.id, v_date,
    'out', v_qty, coalesce(p_payload ->> 'reason', 'Recipe deduction'),
    'applied', v_item.avg_cost, auth.uid(),
    coalesce(v_actor.actor_name, ''), coalesce(v_actor.actor_role, ''),
    nullif(p_payload ->> 'orderId', ''), nullif(p_payload ->> 'kind', ''))
  on conflict do nothing
  returning * into v_mv;
  if v_mv.id is null then
    return jsonb_build_object('duplicate', true);
  end if;
  update public.stock_items set qty = round(qty - v_qty, 3) where id = v_item.id;
  return jsonb_build_object('id', coalesce(v_mv.client_ref, v_mv.id::text),
    'duplicate', false);
end $$;

-- save_ai_settings: latest body + assert_plan('ai')
create or replace function public.save_ai_settings(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.ai_settings;
begin
  if not coalesce(public.member_role(p_restaurant_id) in ('owner','manager'), false) then
    raise exception 'AI settings need owner or manager' using errcode = '42501';
  end if;
  perform public.assert_plan(p_restaurant_id, 'ai');
  insert into public.ai_settings as s (
    restaurant_id, assistant_enabled, image_studio_enabled, monthly_limit,
    updated_by)
  values (p_restaurant_id,
    coalesce((p_payload ->> 'assistantEnabled')::boolean, true),
    coalesce((p_payload ->> 'imageStudioEnabled')::boolean, true),
    least(100000, greatest(0,
      coalesce((p_payload ->> 'monthlyLimit')::integer, 1000))),
    auth.uid())
  on conflict (restaurant_id) do update set
    assistant_enabled = excluded.assistant_enabled,
    image_studio_enabled = excluded.image_studio_enabled,
    monthly_limit = excluded.monthly_limit,
    updated_by = excluded.updated_by
  returning * into v_row;
  perform public.write_audit(p_restaurant_id, 'ai.settings_saved',
    'ai_settings', p_restaurant_id::text,
    jsonb_build_object('monthlyLimit', v_row.monthly_limit));
  return jsonb_build_object('assistantEnabled', v_row.assistant_enabled,
    'imageStudioEnabled', v_row.image_studio_enabled,
    'monthlyLimit', v_row.monthly_limit);
end $$;

-- save_ai_library: latest body + assert_plan('ai')
create or replace function public.save_ai_library(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row jsonb;
begin
  if not coalesce(public.member_role(p_restaurant_id) in ('owner','manager'), false) then
    raise exception 'AI library needs owner or manager' using errcode = '42501';
  end if;
  perform public.assert_plan(p_restaurant_id, 'ai');
  if jsonb_typeof(coalesce(p_payload -> 'prompts', '[]'::jsonb)) = 'array' then
    delete from public.ai_prompts where restaurant_id = p_restaurant_id;
    for v_row in select * from jsonb_array_elements(
                   coalesce(p_payload -> 'prompts', '[]'::jsonb)) loop
      insert into public.ai_prompts (
        restaurant_id, client_ref, name_en, name_ar, prompt_en, prompt_ar,
        style_en, style_ar, size)
      values (p_restaurant_id,
        nullif(trim(coalesce(v_row ->> 'id', '')), ''),
        coalesce(v_row #>> '{name,en}', ''), coalesce(v_row #>> '{name,ar}', ''),
        coalesce(v_row #>> '{prompt,en}', ''),
        coalesce(v_row #>> '{prompt,ar}', ''),
        coalesce(v_row #>> '{style,en}', ''),
        coalesce(v_row #>> '{style,ar}', ''),
        case when v_row ->> 'size' in ('1:1','4:5','9:16','16:9')
             then v_row ->> 'size' else '4:5' end)
      on conflict (restaurant_id, client_ref) where client_ref is not null
      do nothing;
    end loop;
  end if;
  if jsonb_typeof(coalesce(p_payload -> 'art', '[]'::jsonb)) = 'array' then
    delete from public.ai_art_items where restaurant_id = p_restaurant_id;
    for v_row in select * from jsonb_array_elements(
                   coalesce(p_payload -> 'art', '[]'::jsonb)) loop
      insert into public.ai_art_items (
        restaurant_id, client_ref, prompt_en, prompt_ar, style_en, style_ar,
        size, image_url, favorite, source)
      values (p_restaurant_id,
        nullif(trim(coalesce(v_row ->> 'id', '')), ''),
        coalesce(v_row #>> '{prompt,en}', ''),
        coalesce(v_row #>> '{prompt,ar}', ''),
        coalesce(v_row #>> '{style,en}', ''),
        coalesce(v_row #>> '{style,ar}', ''),
        case when v_row ->> 'size' in ('1:1','4:5','9:16','16:9')
             then v_row ->> 'size' else '4:5' end,
        nullif(v_row ->> 'image', ''),
        coalesce((v_row ->> 'favorite')::boolean, false),
        case when v_row ->> 'source' = 'upload' then 'upload'
             else 'generated' end)
      on conflict (restaurant_id, client_ref) where client_ref is not null
      do nothing;
    end loop;
  end if;
  return jsonb_build_object('saved', true);
end $$;

-- save_restaurant_settings: latest body + assert_plan('admin')
create or replace function public.save_restaurant_settings(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not coalesce(public.member_role(p_restaurant_id) in ('owner','manager'), false) then
    raise exception 'restaurant settings need owner or manager'
      using errcode = '42501';
  end if;
  perform public.assert_plan(p_restaurant_id, 'admin');
  if length(coalesce(p_payload, '{}'::jsonb)::text) > 4000000 then
    raise exception 'settings payload is too large' using errcode = '22023';
  end if;
  insert into public.restaurant_settings as s (
    restaurant_id, branding, cms, portfolio, billing_docs,
    support_requests, updated_by)
  values (p_restaurant_id,
    coalesce(p_payload -> 'branding', '{}'::jsonb),
    coalesce(p_payload -> 'cms', '[]'::jsonb),
    coalesce(p_payload -> 'portfolio', '[]'::jsonb),
    coalesce(p_payload -> 'docs', '[]'::jsonb),
    coalesce(p_payload -> 'supportRequests', '[]'::jsonb),
    auth.uid())
  on conflict (restaurant_id) do update set
    branding = case when p_payload ? 'branding'
                    then excluded.branding else s.branding end,
    cms = case when p_payload ? 'cms' then excluded.cms else s.cms end,
    portfolio = case when p_payload ? 'portfolio'
                     then excluded.portfolio else s.portfolio end,
    billing_docs = case when p_payload ? 'docs'
                        then excluded.billing_docs else s.billing_docs end,
    support_requests = case when p_payload ? 'supportRequests'
                            then excluded.support_requests
                            else s.support_requests end,
    updated_by = excluded.updated_by;
  perform public.write_audit(p_restaurant_id, 'settings.saved',
    'restaurant_settings', p_restaurant_id::text, '{}'::jsonb);
  return jsonb_build_object('saved', true);
end $$;

-- record_ai_usage: AI is Pro-only now (message updated)
create or replace function public.record_ai_usage(
  p_restaurant_id uuid, p_kind text, p_units integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_settings public.ai_settings;
  v_used integer;
begin
  if not coalesce(public.member_role(p_restaurant_id) in ('owner','manager'), false) then
    raise exception 'AI tools need owner or manager' using errcode = '42501';
  end if;
  if p_kind not in ('assistant','image') then
    raise exception 'AI generation is photos only; video is not available'
      using errcode = '22023';
  end if;
  if not public.plan_allows(p_restaurant_id, 'ai') then
    raise exception 'AI tools are included in the Pro plan'
      using errcode = '42501';
  end if;
  insert into public.ai_settings (restaurant_id) values (p_restaurant_id)
  on conflict do nothing;
  select * into v_settings from public.ai_settings
   where restaurant_id = p_restaurant_id for update;
  if (p_kind = 'assistant' and not v_settings.assistant_enabled)
     or (p_kind = 'image' and not v_settings.image_studio_enabled) then
    raise exception 'this AI tool is switched off in AI settings'
      using errcode = '42501';
  end if;
  v_used := public.ai_used_this_month(p_restaurant_id);
  if v_used + greatest(1, coalesce(p_units, 1)) > v_settings.monthly_limit then
    raise exception 'AI monthly limit reached' using errcode = 'P0001';
  end if;
  insert into public.ai_usage_events
    (restaurant_id, user_id, kind, units, usage_month)
  values (p_restaurant_id, auth.uid(), p_kind,
          greatest(1, coalesce(p_units, 1)),
          date_trunc('month', public.restaurant_today(p_restaurant_id))::date);
  return jsonb_build_object(
    'used', public.ai_used_this_month(p_restaurant_id),
    'limit', v_settings.monthly_limit);
end $$;

-- get_menu_orders: the menu part is the app boot payload for every plan
-- (E-Menu owners still load their menu); the orders list is empty unless
-- the plan includes orders.
create or replace function public.get_menu_orders(p_restaurant_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not (public.is_member(p_restaurant_id)
                               or public.is_platform_admin()) then
    raise exception 'not a member of this restaurant' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'is_published', (select is_published from public.restaurants
                      where id = p_restaurant_id),
    'menu', public.menu_json(p_restaurant_id, false),
    'orders_enabled', public.plan_allows(p_restaurant_id, 'orders'),
    'orders', case when not public.plan_allows(p_restaurant_id, 'orders')
                   then '[]'::jsonb else coalesce((
      select jsonb_agg(order_row order by placed_at desc) from (
        select jsonb_build_object(
          'id', o.id, 'order_number', o.order_number, 'status', o.status,
          'payment_status', o.payment_status, 'payment_method', o.payment_method,
          'order_type', o.order_type, 'table_number', o.table_number,
          'customer_name', o.customer_name, 'customer_phone', o.customer_phone,
          'currency', o.currency, 'subtotal', o.subtotal,
          'vat_amount', o.vat_amount, 'service_amount', o.service_amount,
          'total', o.total, 'cancel_reason', o.cancel_reason,
          'cancel_note', o.cancel_note, 'placed_at', o.placed_at,
          'lines', coalesce((
            select jsonb_agg(jsonb_build_object(
              'id', li.id, 'menu_item_id', li.menu_item_id,
              'name_en', li.name_en, 'name_ar', li.name_ar, 'qty', li.qty,
              'unit_price', li.unit_price, 'options', li.options,
              'notes', li.notes, 'line_total', li.line_total)
              order by li.id)
            from public.order_items li where li.order_id = o.id
          ), '[]'::jsonb)
        ) as order_row, o.placed_at
        from public.orders o
        where o.restaurant_id = p_restaurant_id
        order by o.placed_at desc
        limit 200
      ) recent
    ), '[]'::jsonb) end
  );
end $$;

-- place_guest_order: latest body (004) + orders plan check
create or replace function public.place_guest_order(
  p_slug text,
  p_lines jsonb,
  p_order_type text default 'dine_in',
  p_table_number integer default null,
  p_customer_name text default null,
  p_customer_phone text default null,
  p_idempotency_key uuid default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_restaurant public.restaurants;
  v_settings public.menu_settings;
  v_is_member boolean := false;
  v_line jsonb; v_opt jsonb;
  v_item public.menu_items;
  v_option public.menu_item_options;
  v_qty integer;
  v_options jsonb;
  v_option_total numeric;
  v_line_total numeric;
  v_subtotal numeric := 0;
  v_vat numeric; v_service numeric; v_total numeric;
  v_order public.orders;
  v_number bigint;
  v_recent integer;
  v_priced_lines jsonb := '[]'::jsonb;
begin
  select * into v_restaurant from public.restaurants
   where slug = lower(trim(coalesce(p_slug, ''))) and archived_at is null;
  if not found then
    raise exception 'restaurant not found' using errcode = 'P0002';
  end if;
  v_is_member := auth.uid() is not null and public.is_member(v_restaurant.id);
  if not v_restaurant.is_published and not v_is_member then
    raise exception 'restaurant not found' using errcode = 'P0002';
  end if;
  -- E-Menu is menu + QR only: guests cannot order (menu still loads).
  perform public.assert_plan(v_restaurant.id, 'orders');

  -- Idempotent retry returns the original order, never a duplicate.
  if p_idempotency_key is not null then
    select * into v_order from public.orders
     where restaurant_id = v_restaurant.id
       and idempotency_key = p_idempotency_key;
    if found then
      return jsonb_build_object('id', v_order.id,
        'order_number', v_order.order_number, 'status', v_order.status,
        'total', v_order.total, 'currency', v_order.currency,
        'duplicate', true);
    end if;
  end if;

  select * into v_settings from public.menu_settings
   where restaurant_id = v_restaurant.id;
  if not found then
    v_settings.currency := v_restaurant.currency;
    v_settings.vat_rate := 5; v_settings.vat_inclusive := true;
    v_settings.service_rate := 0; v_settings.ordering_enabled := true;
    v_settings.table_ordering := true; v_settings.pickup_pay_first := false;
  end if;
  if not v_settings.ordering_enabled and not v_is_member then
    raise exception 'guest ordering is currently off' using errcode = '42501';
  end if;
  if p_order_type not in ('dine_in', 'pickup') then
    raise exception 'invalid order type' using errcode = '22023';
  end if;
  if p_order_type = 'dine_in' and v_settings.table_ordering
     and not v_is_member and p_table_number is null then
    raise exception 'table number is required' using errcode = '22023';
  end if;
  if jsonb_typeof(p_lines) <> 'array'
     or jsonb_array_length(p_lines) < 1
     or jsonb_array_length(p_lines) > 50 then
    raise exception 'order needs between 1 and 50 lines' using errcode = '22023';
  end if;

  -- Light abuse brake for anonymous QR ordering.
  if not v_is_member then
    select count(*) into v_recent from public.orders
     where restaurant_id = v_restaurant.id
       and placed_at > now() - interval '1 minute';
    if v_recent >= 30 then
      raise exception 'too many orders right now, please try again shortly'
        using errcode = '42501';
    end if;
  end if;

  -- Price every line from the database first (fail before writing).
  for v_line in select * from jsonb_array_elements(p_lines) loop
    v_qty := coalesce((v_line ->> 'qty')::integer, 0);
    if v_qty < 1 or v_qty > 99 then
      raise exception 'invalid quantity' using errcode = '22023';
    end if;
    select i.* into v_item
      from public.menu_items i
      join public.menu_categories c on c.id = i.category_id
     where i.id = (v_line ->> 'item_id')::uuid
       and i.restaurant_id = v_restaurant.id
       and i.is_available and c.is_active;
    if not found then
      raise exception 'a dish in this order is not available'
        using errcode = '22023';
    end if;

    v_options := '[]'::jsonb; v_option_total := 0;
    if jsonb_typeof(coalesce(v_line -> 'option_ids', '[]'::jsonb)) = 'array' then
      for v_opt in select * from jsonb_array_elements(
                     coalesce(v_line -> 'option_ids', '[]'::jsonb)) loop
        select * into v_option from public.menu_item_options
         where id = (v_opt #>> '{}')::uuid and item_id = v_item.id;
        if not found then
          raise exception 'an option in this order is not available'
            using errcode = '22023';
        end if;
        v_option_total := v_option_total + v_option.price_delta;
        v_options := v_options || jsonb_build_object(
          'name_en', v_option.name_en, 'name_ar', v_option.name_ar,
          'price', v_option.price_delta);
      end loop;
    end if;
    -- The current UI cart keeps option names; match them server-side and
    -- take the stored delta (client price is ignored).
    if jsonb_typeof(coalesce(v_line -> 'options', '[]'::jsonb)) = 'array' then
      for v_opt in select * from jsonb_array_elements(v_line -> 'options') loop
        select * into v_option from public.menu_item_options
         where item_id = v_item.id
           and lower(name_en) = lower(trim(coalesce(v_opt ->> 'name_en', '')))
         order by sort_order limit 1;
        if not found then
          raise exception 'an option in this order is not available'
            using errcode = '22023';
        end if;
        v_option_total := v_option_total + v_option.price_delta;
        v_options := v_options || jsonb_build_object(
          'name_en', v_option.name_en, 'name_ar', v_option.name_ar,
          'price', v_option.price_delta);
      end loop;
    end if;

    v_line_total := round(v_qty * (v_item.price + v_option_total), 2);
    v_subtotal := v_subtotal + v_line_total;
    v_priced_lines := v_priced_lines || jsonb_build_object(
      'item_id', v_item.id, 'name_en', v_item.name_en, 'name_ar', v_item.name_ar,
      'qty', v_qty, 'unit_price', v_item.price, 'options', v_options,
      'notes', left(coalesce(v_line ->> 'notes', ''), 500),
      'line_total', v_line_total);
  end loop;

  -- Same formula as the approved UI totalsFor().
  v_vat := round(case when v_settings.vat_inclusive
    then v_subtotal - v_subtotal / (1 + v_settings.vat_rate / 100)
    else v_subtotal * v_settings.vat_rate / 100 end, 2);
  v_service := round(v_subtotal * v_settings.service_rate / 100, 2);
  v_total := round(case when v_settings.vat_inclusive
    then v_subtotal + v_service
    else v_subtotal + v_vat + v_service end, 2);

  insert into public.order_counters (restaurant_id, next_number)
  values (v_restaurant.id, 2)
  on conflict (restaurant_id) do update
    set next_number = public.order_counters.next_number + 1
  returning next_number - 1 into v_number;

  insert into public.orders (
    restaurant_id, order_number, order_type, table_number,
    customer_name, customer_phone, currency, subtotal, vat_amount,
    service_amount, total, idempotency_key)
  values (
    v_restaurant.id, v_number, p_order_type::public.order_type,
    case when p_order_type = 'dine_in' then p_table_number else null end,
    nullif(left(trim(coalesce(p_customer_name, '')), 120), ''),
    nullif(left(trim(coalesce(p_customer_phone, '')), 32), ''),
    v_settings.currency, v_subtotal, v_vat, v_service, v_total,
    p_idempotency_key)
  returning * into v_order;

  insert into public.order_items (
    restaurant_id, order_id, menu_item_id, name_en, name_ar, qty,
    unit_price, options, notes, line_total)
  select v_restaurant.id, v_order.id, x.item_id, x.name_en, x.name_ar, x.qty,
         x.unit_price, x.options, x.notes, x.line_total
    from jsonb_to_recordset(v_priced_lines) as x(
      item_id uuid, name_en text, name_ar text, qty integer,
      unit_price numeric, options jsonb, notes text, line_total numeric);

  perform public.write_audit(v_restaurant.id, 'order.placed', 'order',
    v_order.id::text,
    jsonb_build_object('order_number', v_order.order_number,
                       'source', case when v_is_member then 'staff' else 'guest' end));

  return jsonb_build_object('id', v_order.id,
    'order_number', v_order.order_number, 'status', v_order.status,
    'subtotal', v_order.subtotal, 'vat_amount', v_order.vat_amount,
    'service_amount', v_order.service_amount, 'total', v_order.total,
    'currency', v_order.currency, 'duplicate', false);
end $$;

-- get_public_menu: latest body (008) + orders_enabled so the guest UI
-- hides ordering on E-Menu (the server still rejects the order itself).
create or replace function public.get_public_menu(p_slug text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_restaurant public.restaurants;
begin
  select * into v_restaurant from public.restaurants
   where slug = lower(trim(coalesce(p_slug, '')))
     and is_published and archived_at is null;
  if not found then return null; end if;
  return jsonb_build_object(
    'restaurant', jsonb_build_object(
      'id', v_restaurant.id, 'slug', v_restaurant.slug,
      'name', v_restaurant.name, 'name_ar', v_restaurant.name_ar,
      'slogan', v_restaurant.slogan, 'phone', v_restaurant.phone,
      'address', v_restaurant.address, 'city', v_restaurant.city,
      'currency', v_restaurant.currency,
      'slogan_ar', v_restaurant.slogan_ar,
      'description_en', v_restaurant.description_en,
      'description_ar', v_restaurant.description_ar,
      'whatsapp', v_restaurant.whatsapp, 'email', v_restaurant.email,
      'address_ar', v_restaurant.address_ar, 'city_ar', v_restaurant.city_ar,
      'opening', to_char(v_restaurant.opening_time, 'HH24:MI'),
      'closing', to_char(v_restaurant.closing_time, 'HH24:MI'),
      'open_days_en', v_restaurant.open_days_en,
      'open_days_ar', v_restaurant.open_days_ar,
      'logo_path', v_restaurant.logo_path, 'cover_path', v_restaurant.cover_path),
    'menu', public.menu_json(v_restaurant.id, true),
    'orders_enabled', public.plan_allows(v_restaurant.id, 'orders'),
    -- Daily Post hero for guests: published restaurant + published post +
    -- date arrived (restaurant timezone) + plan includes Daily Post.
    'daily_post', case
      when not public.plan_allows(v_restaurant.id, 'dailyPost') then null
      else (
        select jsonb_build_object(
          'item_id', d.menu_item_id, 'headline', d.headline,
          'caption_en', d.caption_en, 'caption_ar', d.caption_ar,
          'image_url', d.image_url, 'date', d.post_date)
        from public.daily_posts d
        where d.restaurant_id = v_restaurant.id and d.is_current
          and d.is_published
          and (d.post_date is null
               or d.post_date <= public.restaurant_today(v_restaurant.id))
          and d.menu_item_id is not null
      ) end
  );
end $$;
revoke all on function public.get_public_menu(text) from public;
grant execute on function public.get_public_menu(text) to anon, authenticated;

-- Orders table: direct reads/updates follow the plan too (was is_member).
drop policy if exists orders_select on public.orders;
create policy orders_select on public.orders
  for select to authenticated
  using (public.can_work_orders(restaurant_id)
         or public.is_platform_admin());
drop policy if exists order_items_select on public.order_items;
create policy order_items_select on public.order_items
  for select to authenticated
  using (public.can_work_orders(restaurant_id)
         or public.is_platform_admin());

commit;
