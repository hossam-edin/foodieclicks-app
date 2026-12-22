-- Foodieclicks Phase 7: NULL-role guard fix (found by automated isolation
-- test, 2026-12-22). member_role() returns NULL for non-members, so
-- "member_role(...) in (...)" and "member_role(...) = 'owner'" evaluate to
-- NULL, and PL/pgSQL "if not <null> then raise" does NOT raise. Any RPC
-- guarded only by such a check (e.g. get_inventory) was callable by any
-- authenticated user for any restaurant. Coalesce every role check to
-- false so non-members are denied. Policies are unaffected (NULL in a
-- WHERE clause already means no row), but the helpers are fixed centrally.

begin;

create or replace function public.is_owner(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(public.member_role(p_restaurant_id) = 'owner', false)
$$;

create or replace function public.can_edit_menu(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(public.member_role(p_restaurant_id) in ('owner','manager'), false)
$$;

create or replace function public.can_work_orders(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(public.member_role(p_restaurant_id)
                  in ('owner','manager','cashier'), false)
$$;

create or replace function public.can_view_inventory(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(public.member_role(p_restaurant_id)
                  in ('owner','manager','stock_manager','accountant'), false)
$$;

create or replace function public.can_manage_stock(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(public.member_role(p_restaurant_id)
                  in ('owner','manager','stock_manager'), false)
$$;

create or replace function public.can_view_accounting(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(public.member_role(p_restaurant_id)
                  in ('owner','manager','accountant'), false)
$$;

create or replace function public.can_view_hr(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(public.member_role(p_restaurant_id)
                  in ('owner','hr_manager'), false)
$$;

commit;
