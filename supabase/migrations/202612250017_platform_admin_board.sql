-- Foodieclicks migration 017: real platform-admin board (2026-12-25).
-- Admin-only RPCs for the Platform tab: list restaurants with their
-- subscription, list pending plan/billing requests (recorded by
-- request_plan_change, migration 016), approve (activate server-side)
-- or reject a request, with audit entries for both decisions.
-- No silent access to tenant internals: these RPCs return only
-- restaurant identity + subscription/request metadata, never menu,
-- orders, accounting, inventory or HR data.
-- Every RPC verifies is_platform_admin() first and raises 42501
-- otherwise. Run as postgres (Supabase SQL editor) AFTER 016.
-- SECURITY.md rule: revoke from public/anon/authenticated, then grant
-- execute to authenticated explicitly; names are in the isolation
-- test whitelist (run_isolation_tests.py).

begin;

-- A request is a *_requested subscription_events row; it stays pending
-- until an admin decision stamps handled_at/handled_by/decision.
alter table public.subscription_events
  add column if not exists handled_at timestamptz,
  add column if not exists handled_by uuid references auth.users(id)
    on delete set null,
  add column if not exists decision text
    check (decision is null or decision in ('approved','rejected'));

create index if not exists subscription_events_pending_idx
  on public.subscription_events (created_at)
  where handled_at is null and event_type like '%\_requested';

-- ------------------------------------------------------------ guard
create or replace function public.assert_platform_admin()
returns void language plpgsql stable security definer
set search_path = '' as $$
begin
  if not public.is_platform_admin() then
    raise exception 'platform administration is for Foodieclicks admins only'
      using errcode = '42501';
  end if;
end $$;
revoke all on function public.assert_platform_admin()
  from public, anon, authenticated;

-- ------------------------------------------------- list restaurants
create or replace function public.admin_list_restaurants()
returns jsonb language plpgsql stable security definer
set search_path = '' as $$
begin
  perform public.assert_platform_admin();
  return coalesce((
    select jsonb_agg(row_data order by created_at desc)
    from (
      select r.created_at,
        jsonb_build_object(
          'id', r.id,
          'name', r.name,
          'nameAr', r.name_ar,
          'slug', r.slug,
          'city', r.city,
          'isPublished', r.is_published,
          'archivedAt', r.archived_at,
          'createdAt', r.created_at,
          'ownerEmail', (
            select u.email from public.memberships m
            join auth.users u on u.id = m.user_id
            where m.restaurant_id = r.id and m.role = 'owner'
              and m.status = 'active'
            order by m.joined_at limit 1),
          'planId', coalesce(s.plan_id, 'emenu'),
          'cycle', coalesce(s.cycle, 'monthly'),
          'status', coalesce(s.status, 'active'),
          'renewalDate', s.renewal_date,
          'cancelAtPeriodEnd', coalesce(s.cancel_at_period_end, false),
          'pendingRequests', (
            select count(*) from public.subscription_events e
            where e.restaurant_id = r.id and e.handled_at is null
              and e.event_type like '%\_requested')
        ) as row_data
      from public.restaurants r
      left join public.subscriptions s on s.restaurant_id = r.id
    ) rows
  ), '[]'::jsonb);
end $$;
revoke all on function public.admin_list_restaurants()
  from public, anon, authenticated;
grant execute on function public.admin_list_restaurants()
  to authenticated;

-- ------------------------------------------- list pending requests
create or replace function public.admin_list_plan_requests()
returns jsonb language plpgsql stable security definer
set search_path = '' as $$
begin
  perform public.assert_platform_admin();
  return coalesce((
    select jsonb_agg(row_data order by created_at asc)
    from (
      select e.created_at,
        jsonb_build_object(
          'id', e.id,
          'restaurantId', e.restaurant_id,
          'restaurantName', r.name,
          'restaurantNameAr', r.name_ar,
          'slug', r.slug,
          'kind', case e.event_type
                    when 'plan_change_requested' then 'plan_change'
                    when 'cycle_change_requested' then 'cycle_change'
                    when 'cancel_requested' then 'cancel'
                    else 'resume' end,
          'fromPlan', e.from_plan,
          'toPlan', e.to_plan,
          'cycle', e.cycle,
          'currentPlanId', coalesce(s.plan_id, 'emenu'),
          'currentCycle', coalesce(s.cycle, 'monthly'),
          'cancelAtPeriodEnd', coalesce(s.cancel_at_period_end, false),
          'requestedByEmail', (
            select u.email from auth.users u where u.id = e.created_by),
          'createdAt', e.created_at
        ) as row_data
      from public.subscription_events e
      join public.restaurants r on r.id = e.restaurant_id
      left join public.subscriptions s on s.restaurant_id = e.restaurant_id
      where e.handled_at is null
        and e.event_type in ('plan_change_requested',
          'cycle_change_requested', 'cancel_requested', 'resume_requested')
    ) rows
  ), '[]'::jsonb);
end $$;
revoke all on function public.admin_list_plan_requests()
  from public, anon, authenticated;
grant execute on function public.admin_list_plan_requests()
  to authenticated;

-- --------------------------------------------- approve / reject one
create or replace function public.admin_decide_plan_request(
  p_request_id uuid, p_decision text)
returns jsonb language plpgsql security definer
set search_path = '' as $$
declare
  v_req public.subscription_events;
  v_sub jsonb;
begin
  perform public.assert_platform_admin();
  if p_decision not in ('approved','rejected') then
    raise exception 'invalid decision' using errcode = '22023';
  end if;
  select * into v_req from public.subscription_events
   where id = p_request_id
     and event_type in ('plan_change_requested',
       'cycle_change_requested', 'cancel_requested', 'resume_requested')
   for update;
  if not found then
    raise exception 'plan request not found' using errcode = '22023';
  end if;
  if v_req.handled_at is not null then
    raise exception 'plan request already handled' using errcode = '22023';
  end if;

  if p_decision = 'approved' then
    -- Activation goes through set_subscription (migration 016), which
    -- re-checks platform-admin, validates plan/cycle, updates the
    -- subscription, writes its own event + audit. Cancel/resume keep
    -- the requested plan/cycle and only flip cancel_at_period_end.
    v_sub := public.set_subscription(v_req.restaurant_id,
      jsonb_build_object(
        'planId', coalesce(v_req.to_plan, ''),
        'cycle', coalesce(v_req.cycle, ''),
        'cancelAtPeriodEnd', v_req.event_type = 'cancel_requested'));
  end if;

  update public.subscription_events
     set handled_at = now(), handled_by = auth.uid(),
         decision = p_decision
   where id = v_req.id;

  perform public.write_audit(v_req.restaurant_id,
    'subscription.request_' || p_decision,
    'subscription', v_req.restaurant_id::text,
    jsonb_build_object('requestId', v_req.id,
      'kind', v_req.event_type,
      'from', v_req.from_plan, 'to', v_req.to_plan,
      'cycle', v_req.cycle));

  return jsonb_build_object(
    'id', v_req.id,
    'decision', p_decision,
    'restaurantId', v_req.restaurant_id,
    'subscription', v_sub);
end $$;
revoke all on function public.admin_decide_plan_request(uuid, text)
  from public, anon, authenticated;
grant execute on function public.admin_decide_plan_request(uuid, text)
  to authenticated;

commit;
