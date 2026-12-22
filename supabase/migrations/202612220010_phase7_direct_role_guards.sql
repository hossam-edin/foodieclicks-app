-- Foodieclicks Phase 7b: direct NULL-role guards (second security review,
-- 2026-12-22). Migration 009 fixed the can_*/is_owner helpers, but these
-- functions checked member_role() directly: for a non-member it returns
-- NULL, "NULL not in (...)" / "NULL <> 'owner'" is NULL, and PL/pgSQL
-- "if <null> then raise" does not raise -- so any authenticated user could
-- call them on any restaurant. Every direct check is now wrapped in
-- coalesce(..., false). Bodies are otherwise unchanged from the latest
-- definition of each function. Remaining direct member_role uses are safe:
-- RLS/storage policies (NULL in WHERE = no row), CASE WHEN ... ELSE, and
-- the stock-adjustment pending flag inside a can_manage_stock-guarded RPC.
-- member_role itself is unchanged: returning a sentinel would need a new
-- app_role enum value, which cannot be added and used in one transaction
-- (Supabase SQL editor), and changing its return type would cascade-drop
-- dependent policies.

begin;

-- reopen_day (from 202612220006_phase4_accounting.sql, guard coalesced)
create or replace function public.reopen_day(
  p_restaurant_id uuid, p_date date, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.day_closings;
begin
  if not coalesce(public.member_role(p_restaurant_id) = 'owner', false) then
    raise exception 'reopening a locked day needs the owner' using errcode = '42501';
  end if;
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

-- delete_trashed_record (from 202612220006_phase4_accounting.sql, guard coalesced)
create or replace function public.delete_trashed_record(
  p_restaurant_id uuid, p_ref text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.accounting_records;
begin
  if not coalesce(public.member_role(p_restaurant_id) in ('owner','accountant'), false) then
    raise exception 'permanent delete needs owner or accountant'
      using errcode = '42501';
  end if;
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

-- upsert_order_accounting (from 202612220006_phase4_accounting.sql, guard coalesced)
create or replace function public.upsert_order_accounting(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.accounting_records; v_date date;
begin
  if not coalesce(public.member_role(p_restaurant_id) in ('owner','manager','cashier','accountant'), false) then
    raise exception 'order accounting needs an operations role' using errcode = '42501';
  end if;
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

-- remove_order_accounting (from 202612220006_phase4_accounting.sql, guard coalesced)
create or replace function public.remove_order_accounting(
  p_restaurant_id uuid, p_order_ref text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not coalesce(public.member_role(p_restaurant_id) in ('owner','manager','cashier','accountant'), false) then
    raise exception 'order accounting needs an operations role' using errcode = '42501';
  end if;
  delete from public.accounting_records
   where restaurant_id = p_restaurant_id and order_ref = p_order_ref
     and not public.is_locked_date(p_restaurant_id, record_date);
  return jsonb_build_object('removed', true);
end $$;

-- upsert_money_source (from 202612220006_phase4_accounting.sql, guard coalesced)
create or replace function public.upsert_money_source(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.money_sources;
begin
  if not coalesce(public.member_role(p_restaurant_id) in ('owner','accountant','manager'), false) then
    raise exception 'sources need owner, accountant or manager' using errcode = '42501';
  end if;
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

-- delete_money_source (from 202612220006_phase4_accounting.sql, guard coalesced)
create or replace function public.delete_money_source(
  p_restaurant_id uuid, p_ref text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.money_sources;
begin
  if not coalesce(public.member_role(p_restaurant_id) in ('owner','accountant','manager'), false) then
    raise exception 'sources need owner, accountant or manager' using errcode = '42501';
  end if;
  v_row := public.source_by_ref(p_restaurant_id, p_ref);
  if v_row.id is null then return jsonb_build_object('deleted', false); end if;
  if exists (select 1 from public.accounting_records where source_id = v_row.id) then
    raise exception 'this source has records; deactivate it instead of deleting'
      using errcode = 'P0001';
  end if;
  delete from public.money_sources where id = v_row.id;
  return jsonb_build_object('deleted', true);
end $$;

-- decide_adjustment (from 202612220005_phase3_inventory.sql, guard coalesced)
create or replace function public.decide_adjustment(
  p_restaurant_id uuid, p_ref text, p_approve boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_mv public.stock_movements;
begin
  if not coalesce(public.member_role(p_restaurant_id) = 'owner', false) then
    raise exception 'owner approval required' using errcode = '42501';
  end if;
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

-- record_consumption (from 202612220005_phase3_inventory.sql, guard coalesced)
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

-- save_daily_post (from 202612220008_phase6_workspace.sql, guard coalesced)
create or replace function public.save_daily_post(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_dp jsonb := coalesce(p_payload -> 'dailyPost', '{}'::jsonb);
  v_post jsonb;
  v_item uuid;
  v_published boolean := coalesce((v_dp ->> 'published')::boolean, false);
begin
  if not coalesce(public.member_role(p_restaurant_id) in ('owner','manager'), false) then
    raise exception 'Daily Post needs owner or manager' using errcode = '42501';
  end if;
  if v_published and not public.plan_allows(p_restaurant_id, 'dailyPost') then
    raise exception 'Daily Post is included from the Menu plan upward'
      using errcode = '42501';
  end if;
  if (v_dp ->> 'itemId') ~ '^[0-9a-fA-F-]{36}$' then
    select id into v_item from public.menu_items
     where id = (v_dp ->> 'itemId')::uuid
       and restaurant_id = p_restaurant_id;
  end if;
  insert into public.daily_posts as d (
    restaurant_id, is_current, menu_item_id, headline, caption_en,
    caption_ar, image_url, post_date, is_published, status, created_by)
  values (
    p_restaurant_id, true, v_item,
    case when v_dp ->> 'headline' in ('item','popular','offer','favourite')
         then v_dp ->> 'headline' else 'item' end,
    coalesce(v_dp #>> '{caption,en}', ''),
    coalesce(v_dp #>> '{caption,ar}', ''),
    nullif(v_dp ->> 'image', ''),
    nullif(v_dp ->> 'date', '')::date,
    v_published,
    case when v_published then 'published' else 'hidden' end,
    auth.uid())
  on conflict (restaurant_id) where is_current do update set
    menu_item_id = excluded.menu_item_id,
    headline = excluded.headline,
    caption_en = excluded.caption_en, caption_ar = excluded.caption_ar,
    image_url = excluded.image_url, post_date = excluded.post_date,
    is_published = excluded.is_published, status = excluded.status;
  -- Previous posts: replace the history set with the approved-UI list.
  if jsonb_typeof(coalesce(p_payload -> 'posts', '[]'::jsonb)) = 'array' then
    delete from public.daily_posts
     where restaurant_id = p_restaurant_id and not is_current;
    for v_post in select * from jsonb_array_elements(
                    coalesce(p_payload -> 'posts', '[]'::jsonb)) loop
      insert into public.daily_posts (
        restaurant_id, client_ref, is_current, caption_en, caption_ar,
        image_url, post_date, post_time, channel, status, is_published,
        created_by)
      values (
        p_restaurant_id,
        nullif(trim(coalesce(v_post ->> 'id', '')), ''), false,
        coalesce(v_post #>> '{caption,en}', ''),
        coalesce(v_post #>> '{caption,ar}', ''),
        nullif(v_post ->> 'image', ''),
        nullif(v_post ->> 'date', '')::date,
        nullif(v_post ->> 'time', '')::time,
        coalesce(v_post ->> 'channel', ''),
        case when v_post ->> 'status' in
                  ('published','hidden','scheduled','posted')
             then v_post ->> 'status' else 'scheduled' end,
        coalesce(v_post ->> 'status', '') in ('published','posted'),
        auth.uid())
      on conflict (restaurant_id, client_ref) where client_ref is not null
      do nothing;
    end loop;
  end if;
  perform public.write_audit(p_restaurant_id, 'daily_post.saved',
    'daily_post', p_restaurant_id::text,
    jsonb_build_object('published', v_published));
  return jsonb_build_object('saved', true, 'published', v_published);
end $$;

-- save_ai_settings (from 202612220008_phase6_workspace.sql, guard coalesced)
create or replace function public.save_ai_settings(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.ai_settings;
begin
  if not coalesce(public.member_role(p_restaurant_id) in ('owner','manager'), false) then
    raise exception 'AI settings need owner or manager' using errcode = '42501';
  end if;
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

-- record_ai_usage (from 202612220008_phase6_workspace.sql, guard coalesced)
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
    raise exception 'AI tools are included from the Growth plan upward'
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

-- save_ai_library (from 202612220008_phase6_workspace.sql, guard coalesced)
create or replace function public.save_ai_library(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row jsonb;
begin
  if not coalesce(public.member_role(p_restaurant_id) in ('owner','manager'), false) then
    raise exception 'AI library needs owner or manager' using errcode = '42501';
  end if;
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

-- save_restaurant_settings (from 202612220008_phase6_workspace.sql, guard coalesced)
create or replace function public.save_restaurant_settings(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not coalesce(public.member_role(p_restaurant_id) in ('owner','manager'), false) then
    raise exception 'restaurant settings need owner or manager'
      using errcode = '42501';
  end if;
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

commit;
