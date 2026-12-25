-- Foodieclicks migration 018: admin board v2 (2026-12-25).
-- Reviewer notes relayed by Hossam: real counters, restaurant table
-- data (menu count, last activity, AI usage), suspend/reactivate with
-- server-side guest blocking, new-signups list, admin audit log.
-- Every admin RPC verifies is_platform_admin() first (42501 otherwise)
-- and returns identity/subscription/usage metadata only -- never menu
-- contents, orders, accounting, inventory or HR data.
-- Run as postgres (Supabase SQL editor) AFTER 017.
-- SECURITY.md rule: revoke from public/anon/authenticated, then grant
-- execute to authenticated explicitly; names are in the isolation
-- test whitelist (run_isolation_tests.py).

begin;

-- ------------------------------------------------------- suspension
alter table public.restaurants
  add column if not exists suspended_at timestamptz,
  add column if not exists suspended_by uuid references auth.users(id)
    on delete set null,
  add column if not exists suspension_reason text
    check (suspension_reason is null
           or char_length(suspension_reason) <= 500);

-- --------------------------------------------------------- counters
create or replace function public.admin_overview()
returns jsonb language plpgsql stable security definer
set search_path = '' as $$
begin
  perform public.assert_platform_admin();
  return jsonb_build_object(
    'totalRestaurants', (select count(*) from public.restaurants
                          where archived_at is null),
    'publishedRestaurants', (select count(*) from public.restaurants
                              where is_published and archived_at is null
                                and suspended_at is null),
    'suspendedRestaurants', (select count(*) from public.restaurants
                              where suspended_at is not null
                                and archived_at is null),
    'newSignupsWeek', (select count(*) from auth.users
                        where created_at >= now() - interval '7 days'),
    'newRestaurantsWeek', (select count(*) from public.restaurants
                            where created_at >= now() - interval '7 days'),
    'restaurantsWithoutMenu', (
      select count(*) from public.restaurants r
       where r.archived_at is null
         and not exists (select 1 from public.menu_items i
                          where i.restaurant_id = r.id)),
    'pendingRequests', (select count(*) from public.subscription_events
                         where handled_at is null
                           and event_type like '%\_requested'),
    'aiUnitsThisMonth', (select coalesce(sum(units),0)
                          from public.ai_usage_events
                          where usage_month = date_trunc('month',
                            (now() at time zone 'Asia/Dubai'))::date),
    'aiUnitsAllTime', (select coalesce(sum(units),0)
                        from public.ai_usage_events)
  );
end $$;
revoke all on function public.admin_overview()
  from public, anon, authenticated;
grant execute on function public.admin_overview() to authenticated;

-- ------------------------------------------- restaurants (extended)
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
          'suspendedAt', r.suspended_at,
          'suspensionReason', r.suspension_reason,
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
              and e.event_type like '%\_requested'),
          'menuItems', (select count(*) from public.menu_items i
                         where i.restaurant_id = r.id),
          'aiUnitsThisMonth', (
            select coalesce(sum(units),0) from public.ai_usage_events a
             where a.restaurant_id = r.id
               and a.usage_month = date_trunc('month',
                 (now() at time zone 'Asia/Dubai'))::date),
          -- Honest last activity: latest of profile/menu edits and
          -- guest orders. Login times are per user, not per restaurant.
          'lastActivityAt', greatest(
            r.updated_at,
            (select max(o.placed_at) from public.orders o
              where o.restaurant_id = r.id),
            (select max(i.updated_at) from public.menu_items i
              where i.restaurant_id = r.id))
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

-- ------------------------------------------------------- new users
create or replace function public.admin_list_new_users(
  p_limit integer default 50)
returns jsonb language plpgsql stable security definer
set search_path = '' as $$
begin
  perform public.assert_platform_admin();
  return coalesce((
    select jsonb_agg(row_data order by created_at desc)
    from (
      select u.created_at,
        jsonb_build_object(
          'email', u.email,
          'createdAt', u.created_at,
          'lastSignInAt', u.last_sign_in_at,
          'restaurantCount', (select count(*) from public.memberships m
                               where m.user_id = u.id
                                 and m.status = 'active'),
          'isPlatformAdmin', exists (
            select 1 from public.platform_admins pa
             where pa.user_id = u.id)
        ) as row_data
      from auth.users u
      order by u.created_at desc
      limit least(greatest(coalesce(p_limit, 50), 1), 200)
    ) rows
  ), '[]'::jsonb);
end $$;
revoke all on function public.admin_list_new_users(integer)
  from public, anon, authenticated;
grant execute on function public.admin_list_new_users(integer)
  to authenticated;

-- --------------------------------------------- suspend / reactivate
create or replace function public.admin_set_restaurant_suspended(
  p_restaurant_id uuid, p_suspended boolean,
  p_reason text default null)
returns jsonb language plpgsql security definer
set search_path = '' as $$
declare
  v_r public.restaurants;
begin
  perform public.assert_platform_admin();
  select * into v_r from public.restaurants
   where id = p_restaurant_id for update;
  if not found then
    raise exception 'restaurant not found' using errcode = '22023';
  end if;
  if p_suspended and v_r.suspended_at is null then
    update public.restaurants
       set suspended_at = now(), suspended_by = auth.uid(),
           suspension_reason = nullif(trim(coalesce(p_reason,'')),'')
     where id = v_r.id returning * into v_r;
    perform public.write_audit(v_r.id, 'restaurant.suspended',
      'restaurant', v_r.id::text,
      jsonb_build_object('slug', v_r.slug,
        'reason', v_r.suspension_reason));
  elsif not p_suspended and v_r.suspended_at is not null then
    update public.restaurants
       set suspended_at = null, suspended_by = null,
           suspension_reason = null
     where id = v_r.id returning * into v_r;
    perform public.write_audit(v_r.id, 'restaurant.reactivated',
      'restaurant', v_r.id::text,
      jsonb_build_object('slug', v_r.slug));
  end if;
  return jsonb_build_object('id', v_r.id, 'slug', v_r.slug,
    'suspendedAt', v_r.suspended_at,
    'suspensionReason', v_r.suspension_reason);
end $$;
revoke all on function public.admin_set_restaurant_suspended(
  uuid, boolean, text) from public, anon, authenticated;
grant execute on function public.admin_set_restaurant_suspended(
  uuid, boolean, text) to authenticated;

-- ------------------------------------------------------ audit log
-- Admin decisions only: rows written by a platform admin, plus the
-- subscription/restaurant decision actions themselves.
create or replace function public.admin_audit_log(
  p_limit integer default 100)
returns jsonb language plpgsql stable security definer
set search_path = '' as $$
begin
  perform public.assert_platform_admin();
  return coalesce((
    select jsonb_agg(row_data order by created_at desc)
    from (
      select a.created_at,
        jsonb_build_object(
          'id', a.id,
          'action', a.action,
          'actorEmail', (select u.email from auth.users u
                          where u.id = a.actor_user_id),
          'restaurantName', r.name,
          'restaurantSlug', r.slug,
          'metadata', a.metadata,
          'createdAt', a.created_at
        ) as row_data
      from public.audit_log a
      left join public.restaurants r on r.id = a.restaurant_id
      where a.actor_user_id in (select user_id
                                  from public.platform_admins)
         or a.action in ('subscription.request_approved',
                         'subscription.request_rejected',
                         'restaurant.suspended',
                         'restaurant.reactivated')
      order by a.created_at desc
      limit least(greatest(coalesce(p_limit, 100), 1), 200)
    ) rows
  ), '[]'::jsonb);
end $$;
revoke all on function public.admin_audit_log(integer)
  from public, anon, authenticated;
grant execute on function public.admin_audit_log(integer)
  to authenticated;

-- --------------------------------- guest paths respect suspension
-- get_public_menu: latest body (016) + suspended restaurants return
-- null, indistinguishable from unpublished/unknown.
create or replace function public.get_public_menu(p_slug text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_restaurant public.restaurants;
begin
  select * into v_restaurant from public.restaurants
   where slug = lower(trim(coalesce(p_slug, '')))
     and is_published and archived_at is null
     and suspended_at is null;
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

-- place_guest_order: latest body (016) + suspended check for guests.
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
  -- Suspended by platform admin: guests cannot order (members keep
  -- internal access so the owner can fix things / contact support).
  if v_restaurant.suspended_at is not null and not v_is_member then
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

commit;
