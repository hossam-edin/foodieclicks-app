-- 015 menu themes: guest-menu color set per restaurant.
-- Run as postgres. Theme JSON: {id} preset or {id:'custom',primary,accent}.
alter table public.menu_settings
  add column if not exists menu_theme jsonb;

create or replace function public.menu_json(p_restaurant_id uuid, p_public boolean)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'settings', coalesce((
      select jsonb_build_object(
        'currency', s.currency, 'vat_rate', s.vat_rate,
        'vat_inclusive', s.vat_inclusive, 'service_rate', s.service_rate,
        'ordering_enabled', s.ordering_enabled,
        'table_ordering', s.table_ordering,
        'pickup_pay_first', s.pickup_pay_first, 'whatsapp', s.whatsapp,
        'theme', s.menu_theme)
      from public.menu_settings s where s.restaurant_id = p_restaurant_id
    ), jsonb_build_object(
        'currency', (select currency from public.restaurants where id = p_restaurant_id),
        'vat_rate', 5, 'vat_inclusive', true, 'service_rate', 0,
        'ordering_enabled', true, 'table_ordering', true,
        'pickup_pay_first', false, 'whatsapp', null, 'theme', null)),
    'categories', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', c.id, 'name_en', c.name_en, 'name_ar', c.name_ar,
        'image_url', c.image_url, 'is_active', c.is_active,
        'sort_order', c.sort_order) order by c.sort_order, c.created_at)
      from public.menu_categories c
      where c.restaurant_id = p_restaurant_id
        and (not p_public or c.is_active)
    ), '[]'::jsonb),
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', i.id, 'category_id', i.category_id,
        'name_en', i.name_en, 'name_ar', i.name_ar,
        'desc_en', i.desc_en, 'desc_ar', i.desc_ar,
        'recipe_en', i.recipe_en, 'recipe_ar', i.recipe_ar,
        'price', i.price, 'image_url', i.image_url,
        'is_available', i.is_available, 'is_featured', i.is_featured,
        'allergens', i.allergens, 'spice_level', i.spice_level,
        'prep_minutes', i.prep_minutes, 'sort_order', i.sort_order,
        'options', coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', o.id, 'name_en', o.name_en, 'name_ar', o.name_ar,
            'price_delta', o.price_delta, 'sort_order', o.sort_order)
            order by o.sort_order, o.created_at)
          from public.menu_item_options o where o.item_id = i.id
        ), '[]'::jsonb),
        'recipe_ingredients', case
          when p_public or public.member_role(p_restaurant_id)
               not in ('owner','manager','stock_manager')
          then '[]'::jsonb
          else coalesce((
            select jsonb_agg(jsonb_build_object(
              'stockId', coalesce(s.client_ref, s.id::text),
              'qty', ri.qty_per_dish) order by s.name)
            from public.recipe_ingredients ri
            join public.stock_items s on s.id = ri.stock_item_id
            where ri.menu_item_id = i.id
          ), '[]'::jsonb) end
      ) order by i.sort_order, i.created_at)
      from public.menu_items i
      join public.menu_categories c on c.id = i.category_id
      where i.restaurant_id = p_restaurant_id
        and (not p_public or c.is_active)
    ), '[]'::jsonb)
  )
$$;
revoke all on function public.menu_json(uuid, boolean) from public, anon, authenticated;

create or replace function public.save_menu_theme(p_restaurant_id uuid, p_theme jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_id text := coalesce(p_theme ->> 'id', '');
begin
  if auth.uid() is null or not public.can_edit_menu(p_restaurant_id) then
    raise exception 'only the owner or a manager can edit the menu' using errcode = '42501';
  end if;
  if jsonb_typeof(p_theme) <> 'object'
     or v_id not in ('navy-amber','olive-cream','burgundy-gold','teal-coral',
       'charcoal-lime','plum-rose','ocean-sand','forest-mint',
       'terracotta-cream','royal-silver','custom') then
    raise exception 'invalid menu theme' using errcode = '22023';
  end if;
  if v_id = 'custom' and (
       coalesce(p_theme ->> 'primary','') !~ '^#[0-9a-fA-F]{6}$'
    or coalesce(p_theme ->> 'accent','')  !~ '^#[0-9a-fA-F]{6}$') then
    raise exception 'custom theme needs two hex colors' using errcode = '22023';
  end if;
  insert into public.menu_settings (restaurant_id, menu_theme)
  values (p_restaurant_id, p_theme)
  on conflict (restaurant_id) do update set menu_theme = excluded.menu_theme;
  return jsonb_build_object('saved', true, 'theme', p_theme);
end $$;
revoke all on function public.save_menu_theme(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.save_menu_theme(uuid, jsonb) to authenticated;
