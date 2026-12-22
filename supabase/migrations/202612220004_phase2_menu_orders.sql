-- Foodieclicks Phase 2: menu, public QR menu, guest orders.
-- Apply AFTER 202612220001..003 (identity/tenancy, onboarding, storage).
-- Security model:
--   * Menu/settings/orders tables: RLS deny-by-default, members only.
--     Menu + settings writes: owner/manager. Order status/payment writes:
--     owner/manager/cashier, column-limited, transitions enforced by trigger.
--   * Guests (anon) get NO table access. They reach exactly two
--     SECURITY DEFINER RPCs: get_public_menu(slug) for a PUBLISHED
--     restaurant, and place_guest_order(...) which recomputes every price,
--     option delta, VAT and service charge from the database. Client-sent
--     prices/totals are never read.
--   * Order rows snapshot dish/option names and prices, so later menu
--     edits or deletes never rewrite order history.

begin;

-- ------------------------------------------------------------------ enums
do $$ begin
  create type public.order_status as enum
    ('pending','preparing','ready','completed','cancelled');
exception when duplicate_object then null; end $$;

do $$ begin
  create type public.payment_status as enum ('unpaid','paid');
exception when duplicate_object then null; end $$;

do $$ begin
  create type public.order_type as enum ('dine_in','pickup');
exception when duplicate_object then null; end $$;

-- ----------------------------------------------------------------- tables
create table if not exists public.menu_settings (
  restaurant_id     uuid primary key references public.restaurants(id) on delete cascade,
  currency          char(3) not null default 'AED' check (currency ~ '^[A-Z]{3}$'),
  vat_rate          numeric(6,3) not null default 5 check (vat_rate between 0 and 100),
  vat_inclusive     boolean not null default true,
  service_rate      numeric(6,3) not null default 0 check (service_rate between 0 and 100),
  ordering_enabled  boolean not null default true,
  table_ordering    boolean not null default true,
  pickup_pay_first  boolean not null default false,
  whatsapp          text check (whatsapp is null or char_length(whatsapp) <= 32),
  updated_at        timestamptz not null default now()
);

create table if not exists public.menu_categories (
  id            uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  name_en       text not null check (char_length(trim(name_en)) between 1 and 160),
  name_ar       text not null default '' check (char_length(name_ar) <= 160),
  image_url     text check (image_url is null or char_length(image_url) <= 2000000),
  is_active     boolean not null default true,
  sort_order    integer not null default 0,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (id, restaurant_id)
);
create index if not exists menu_categories_restaurant_idx
  on public.menu_categories(restaurant_id, sort_order);

create table if not exists public.menu_items (
  id            uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  category_id   uuid not null,
  name_en       text not null check (char_length(trim(name_en)) between 1 and 200),
  name_ar       text not null default '' check (char_length(name_ar) <= 200),
  desc_en       text not null default '' check (char_length(desc_en) <= 2000),
  desc_ar       text not null default '' check (char_length(desc_ar) <= 2000),
  recipe_en     text not null default '' check (char_length(recipe_en) <= 4000),
  recipe_ar     text not null default '' check (char_length(recipe_ar) <= 4000),
  price         numeric(12,2) not null default 0 check (price >= 0),
  image_url     text check (image_url is null or char_length(image_url) <= 2000000),
  is_available  boolean not null default true,
  is_featured   boolean not null default false,
  allergens     text[] not null default '{}',
  spice_level   smallint not null default 0 check (spice_level between 0 and 3),
  prep_minutes  integer not null default 15 check (prep_minutes between 1 and 600),
  sort_order    integer not null default 0,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (id, restaurant_id),
  -- Category must belong to the same restaurant (tenant isolation in FK).
  foreign key (category_id, restaurant_id)
    references public.menu_categories(id, restaurant_id) on delete cascade
);
create index if not exists menu_items_restaurant_idx
  on public.menu_items(restaurant_id, category_id, sort_order);

create table if not exists public.menu_item_options (
  id            uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  item_id       uuid not null,
  name_en       text not null check (char_length(trim(name_en)) between 1 and 160),
  name_ar       text not null default '' check (char_length(name_ar) <= 160),
  price_delta   numeric(12,2) not null default 0 check (price_delta >= -100000),
  sort_order    integer not null default 0,
  created_at    timestamptz not null default now(),
  foreign key (item_id, restaurant_id)
    references public.menu_items(id, restaurant_id) on delete cascade
);
create index if not exists menu_item_options_item_idx
  on public.menu_item_options(item_id, sort_order);

-- Per-restaurant human order numbers (1, 2, 3 … per restaurant).
create table if not exists public.order_counters (
  restaurant_id uuid primary key references public.restaurants(id) on delete cascade,
  next_number   bigint not null default 1 check (next_number >= 1)
);

create table if not exists public.orders (
  id              uuid primary key default gen_random_uuid(),
  restaurant_id   uuid not null references public.restaurants(id) on delete cascade,
  order_number    bigint not null check (order_number >= 1),
  status          public.order_status not null default 'pending',
  payment_status  public.payment_status not null default 'unpaid',
  payment_method  text not null default 'cash'
                  check (payment_method in ('cash','card','bank')),
  order_type      public.order_type not null default 'dine_in',
  table_number    integer check (table_number is null or table_number between 1 and 9999),
  customer_name   text check (customer_name is null or char_length(customer_name) <= 120),
  customer_phone  text check (customer_phone is null or char_length(customer_phone) <= 32),
  currency        char(3) not null default 'AED' check (currency ~ '^[A-Z]{3}$'),
  subtotal        numeric(12,2) not null check (subtotal >= 0),
  vat_amount      numeric(12,2) not null default 0 check (vat_amount >= 0),
  service_amount  numeric(12,2) not null default 0 check (service_amount >= 0),
  total           numeric(12,2) not null check (total >= 0),
  cancel_reason   text check (cancel_reason is null or char_length(cancel_reason) <= 80),
  cancel_note     text check (cancel_note is null or char_length(cancel_note) <= 500),
  idempotency_key uuid,
  placed_at       timestamptz not null default now(),
  completed_at    timestamptz,
  cancelled_at    timestamptz,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  unique (id, restaurant_id),
  unique (restaurant_id, order_number),
  unique (restaurant_id, idempotency_key)
);
create index if not exists orders_restaurant_idx
  on public.orders(restaurant_id, placed_at desc);
create index if not exists orders_restaurant_status_idx
  on public.orders(restaurant_id, status, placed_at desc);

create table if not exists public.order_items (
  id            uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  order_id      uuid not null,
  menu_item_id  uuid references public.menu_items(id) on delete set null,
  name_en       text not null check (char_length(name_en) <= 200),
  name_ar       text not null default '' check (char_length(name_ar) <= 200),
  qty           integer not null check (qty between 1 and 99),
  unit_price    numeric(12,2) not null check (unit_price >= 0),
  -- Snapshot: [{"name_en":…,"name_ar":…,"price":…}] priced by the server.
  options       jsonb not null default '[]'::jsonb check (jsonb_typeof(options) = 'array'),
  notes         text not null default '' check (char_length(notes) <= 500),
  line_total    numeric(12,2) not null check (line_total >= 0),
  foreign key (order_id, restaurant_id)
    references public.orders(id, restaurant_id) on delete cascade
);
create index if not exists order_items_order_idx on public.order_items(order_id);

-- ------------------------------------------------------------- updated_at
drop trigger if exists menu_settings_touch on public.menu_settings;
create trigger menu_settings_touch before update on public.menu_settings
  for each row execute function public.touch_updated_at();
drop trigger if exists menu_categories_touch on public.menu_categories;
create trigger menu_categories_touch before update on public.menu_categories
  for each row execute function public.touch_updated_at();
drop trigger if exists menu_items_touch on public.menu_items;
create trigger menu_items_touch before update on public.menu_items
  for each row execute function public.touch_updated_at();
drop trigger if exists orders_touch on public.orders;
create trigger orders_touch before update on public.orders
  for each row execute function public.touch_updated_at();

-- ------------------------------------------------------- role helpers
create or replace function public.can_edit_menu(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.member_role(p_restaurant_id) in ('owner','manager')
$$;

create or replace function public.can_work_orders(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.member_role(p_restaurant_id) in ('owner','manager','cashier')
$$;

revoke all on function public.can_edit_menu(uuid), public.can_work_orders(uuid)
  from public, anon;
grant execute on function public.can_edit_menu(uuid), public.can_work_orders(uuid)
  to authenticated;

-- ------------------------------------------------------------------- RLS
alter table public.menu_settings     enable row level security;
alter table public.menu_categories   enable row level security;
alter table public.menu_items        enable row level security;
alter table public.menu_item_options enable row level security;
alter table public.order_counters    enable row level security;
alter table public.orders            enable row level security;
alter table public.order_items       enable row level security;

revoke all on public.menu_settings, public.menu_categories, public.menu_items,
  public.menu_item_options, public.order_counters, public.orders,
  public.order_items from anon, authenticated;

-- Menu + settings: members read; owner/manager write.
grant select, insert, update, delete
  on public.menu_settings, public.menu_categories, public.menu_items,
     public.menu_item_options to authenticated;

drop policy if exists menu_settings_select on public.menu_settings;
create policy menu_settings_select on public.menu_settings for select to authenticated
  using (public.is_member(restaurant_id) or public.is_platform_admin());
drop policy if exists menu_settings_write on public.menu_settings;
create policy menu_settings_write on public.menu_settings for all to authenticated
  using (public.can_edit_menu(restaurant_id))
  with check (public.can_edit_menu(restaurant_id));

drop policy if exists menu_categories_select on public.menu_categories;
create policy menu_categories_select on public.menu_categories for select to authenticated
  using (public.is_member(restaurant_id) or public.is_platform_admin());
drop policy if exists menu_categories_write on public.menu_categories;
create policy menu_categories_write on public.menu_categories for all to authenticated
  using (public.can_edit_menu(restaurant_id))
  with check (public.can_edit_menu(restaurant_id));

drop policy if exists menu_items_select on public.menu_items;
create policy menu_items_select on public.menu_items for select to authenticated
  using (public.is_member(restaurant_id) or public.is_platform_admin());
drop policy if exists menu_items_write on public.menu_items;
create policy menu_items_write on public.menu_items for all to authenticated
  using (public.can_edit_menu(restaurant_id))
  with check (public.can_edit_menu(restaurant_id));

drop policy if exists menu_item_options_select on public.menu_item_options;
create policy menu_item_options_select on public.menu_item_options for select to authenticated
  using (public.is_member(restaurant_id) or public.is_platform_admin());
drop policy if exists menu_item_options_write on public.menu_item_options;
create policy menu_item_options_write on public.menu_item_options for all to authenticated
  using (public.can_edit_menu(restaurant_id))
  with check (public.can_edit_menu(restaurant_id));

-- order_counters: no client policies (RPC only).
-- Orders: members read; owner/manager/cashier update status/payment columns
-- only. Insert/delete only through place_guest_order (no client grant).
grant select on public.orders, public.order_items to authenticated;
grant update (status, payment_status, payment_method, cancel_reason, cancel_note)
  on public.orders to authenticated;

drop policy if exists orders_select on public.orders;
create policy orders_select on public.orders for select to authenticated
  using (public.is_member(restaurant_id) or public.is_platform_admin());
drop policy if exists orders_update on public.orders;
create policy orders_update on public.orders for update to authenticated
  using (public.can_work_orders(restaurant_id))
  with check (public.can_work_orders(restaurant_id));

drop policy if exists order_items_select on public.order_items;
create policy order_items_select on public.order_items for select to authenticated
  using (public.is_member(restaurant_id) or public.is_platform_admin());

-- ------------------------------------------- order transition enforcement
-- Direct column updates still pass through here: allowed transitions,
-- cancel-after-ready needs reason + owner/manager, pickup-pay-first,
-- terminal states are final, timestamps + audit are server-written.
create or replace function public.enforce_order_transition()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_role public.app_role := public.member_role(new.restaurant_id);
  v_pickup_pay_first boolean;
begin
  if new.restaurant_id <> old.restaurant_id or new.order_number <> old.order_number
     or new.total <> old.total or new.subtotal <> old.subtotal then
    raise exception 'order identity and totals cannot change' using errcode = '42501';
  end if;

  if new.status <> old.status then
    if old.status in ('completed','cancelled') then
      raise exception 'order is % and cannot change status', old.status
        using errcode = '42501';
    end if;
    if not (
      (old.status = 'pending'   and new.status in ('preparing','cancelled')) or
      (old.status = 'preparing' and new.status in ('ready','cancelled')) or
      (old.status = 'ready'     and new.status in ('completed','cancelled'))
    ) then
      raise exception 'order cannot move from % to %', old.status, new.status
        using errcode = '42501';
    end if;
    if new.status = 'cancelled' and old.status = 'ready' then
      if v_role not in ('owner','manager') then
        raise exception 'cancelling a ready order needs a manager or the owner'
          using errcode = '42501';
      end if;
      if coalesce(trim(new.cancel_reason), '') = '' then
        raise exception 'cancelling a ready order needs a reason'
          using errcode = '22023';
      end if;
    end if;
    if new.status = 'preparing' and new.order_type = 'pickup' then
      select pickup_pay_first into v_pickup_pay_first
        from public.menu_settings where restaurant_id = new.restaurant_id;
      if coalesce(v_pickup_pay_first, false) and new.payment_status <> 'paid' then
        raise exception 'pickup orders must be paid before preparing'
          using errcode = '42501';
      end if;
    end if;
    if new.status = 'completed' then new.completed_at := now(); end if;
    if new.status = 'cancelled' then new.cancelled_at := now(); end if;
  end if;

  if new.payment_status = 'paid' and new.status = 'cancelled' then
    raise exception 'a cancelled order cannot be marked paid' using errcode = '42501';
  end if;

  return new;
end $$;

drop trigger if exists orders_transition on public.orders;
create trigger orders_transition before update on public.orders
  for each row execute function public.enforce_order_transition();
revoke all on function public.enforce_order_transition() from public, anon, authenticated;

-- ---------------------------------------------------------- menu JSON out
-- One shape for member workspace + public menu. Caller decides visibility.
create or replace function public.menu_json(p_restaurant_id uuid, p_public boolean)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'settings', coalesce((
      select jsonb_build_object(
        'currency', s.currency, 'vat_rate', s.vat_rate,
        'vat_inclusive', s.vat_inclusive, 'service_rate', s.service_rate,
        'ordering_enabled', s.ordering_enabled,
        'table_ordering', s.table_ordering,
        'pickup_pay_first', s.pickup_pay_first, 'whatsapp', s.whatsapp)
      from public.menu_settings s where s.restaurant_id = p_restaurant_id
    ), jsonb_build_object(
        'currency', (select currency from public.restaurants where id = p_restaurant_id),
        'vat_rate', 5, 'vat_inclusive', true, 'service_rate', 0,
        'ordering_enabled', true, 'table_ordering', true,
        'pickup_pay_first', false, 'whatsapp', null)),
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
        ), '[]'::jsonb)
      ) order by i.sort_order, i.created_at)
      from public.menu_items i
      join public.menu_categories c on c.id = i.category_id
      where i.restaurant_id = p_restaurant_id
        and (not p_public or c.is_active)
    ), '[]'::jsonb)
  )
$$;
revoke all on function public.menu_json(uuid, boolean) from public, anon, authenticated;

-- ------------------------------------------------------------- public menu
-- Guest QR entry. Published + not archived only; anything else is null so
-- unpublished restaurants are indistinguishable from unknown slugs.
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
      'logo_path', v_restaurant.logo_path, 'cover_path', v_restaurant.cover_path),
    'menu', public.menu_json(v_restaurant.id, true)
  );
end $$;
revoke all on function public.get_public_menu(text) from public;
grant execute on function public.get_public_menu(text) to anon, authenticated;

-- --------------------------------------------------------- member workspace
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
    'orders', coalesce((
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
    ), '[]'::jsonb)
  );
end $$;
revoke all on function public.get_menu_orders(uuid) from public, anon;
grant execute on function public.get_menu_orders(uuid) to authenticated;

-- -------------------------------------------------------------- menu sync
-- The approved UI edits the whole menu in memory; this RPC applies one
-- validated snapshot atomically (owner/manager only). Rows keep their UUID
-- when the client sends a real one belonging to this restaurant; new rows
-- get server UUIDs. Rows missing from the payload are deleted (order
-- history is snapshotted, so deletes never rewrite past orders).
-- Payload: {settings:{…}, categories:[{id?,name_en,name_ar,image_url,
-- is_active,sort_order}], items:[{id?,category_id|category_index,…,
-- options:[{id?,name_en,name_ar,price_delta}]}]}
-- category_index lets a brand-new category + its items arrive together.
create or replace function public.sync_menu(p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_settings jsonb := coalesce(p_payload -> 'settings', '{}'::jsonb);
  v_cat jsonb; v_item jsonb; v_opt jsonb;
  v_cat_ids uuid[] := '{}';
  v_item_ids uuid[] := '{}';
  v_cat_id uuid; v_item_id uuid; v_opt_id uuid;
  v_index integer;
begin
  if auth.uid() is null or not public.can_edit_menu(p_restaurant_id) then
    raise exception 'only the owner or a manager can edit the menu'
      using errcode = '42501';
  end if;
  if jsonb_typeof(p_payload) <> 'object'
     or jsonb_typeof(coalesce(p_payload -> 'categories', '[]'::jsonb)) <> 'array'
     or jsonb_typeof(coalesce(p_payload -> 'items', '[]'::jsonb)) <> 'array' then
    raise exception 'invalid menu payload' using errcode = '22023';
  end if;
  if jsonb_array_length(coalesce(p_payload -> 'categories', '[]'::jsonb)) > 200
     or jsonb_array_length(coalesce(p_payload -> 'items', '[]'::jsonb)) > 2000 then
    raise exception 'menu is too large' using errcode = '22023';
  end if;

  insert into public.menu_settings as s (
    restaurant_id, currency, vat_rate, vat_inclusive, service_rate,
    ordering_enabled, table_ordering, pickup_pay_first, whatsapp)
  values (
    p_restaurant_id,
    upper(coalesce(nullif(trim(v_settings ->> 'currency'), ''), 'AED')),
    least(100, greatest(0, coalesce((v_settings ->> 'vat_rate')::numeric, 5))),
    coalesce((v_settings ->> 'vat_inclusive')::boolean, true),
    least(100, greatest(0, coalesce((v_settings ->> 'service_rate')::numeric, 0))),
    coalesce((v_settings ->> 'ordering_enabled')::boolean, true),
    coalesce((v_settings ->> 'table_ordering')::boolean, true),
    coalesce((v_settings ->> 'pickup_pay_first')::boolean, false),
    nullif(trim(coalesce(v_settings ->> 'whatsapp', '')), ''))
  on conflict (restaurant_id) do update set
    currency = excluded.currency, vat_rate = excluded.vat_rate,
    vat_inclusive = excluded.vat_inclusive, service_rate = excluded.service_rate,
    ordering_enabled = excluded.ordering_enabled,
    table_ordering = excluded.table_ordering,
    pickup_pay_first = excluded.pickup_pay_first,
    whatsapp = excluded.whatsapp;

  -- Categories first so items can reference them.
  v_index := 0;
  for v_cat in select * from jsonb_array_elements(
                 coalesce(p_payload -> 'categories', '[]'::jsonb)) loop
    v_cat_id := null;
    if (v_cat ->> 'id') ~ '^[0-9a-fA-F-]{36}$' then
      select id into v_cat_id from public.menu_categories
       where id = (v_cat ->> 'id')::uuid and restaurant_id = p_restaurant_id;
    end if;
    if v_cat_id is null then
      insert into public.menu_categories
        (restaurant_id, name_en, name_ar, image_url, is_active, sort_order)
      values (p_restaurant_id,
        trim(coalesce(v_cat ->> 'name_en', v_cat ->> 'name_ar', '')),
        coalesce(v_cat ->> 'name_ar', ''),
        nullif(v_cat ->> 'image_url', ''),
        coalesce((v_cat ->> 'is_active')::boolean, true),
        coalesce((v_cat ->> 'sort_order')::integer, v_index))
      returning id into v_cat_id;
    else
      update public.menu_categories set
        name_en = trim(coalesce(v_cat ->> 'name_en', name_en)),
        name_ar = coalesce(v_cat ->> 'name_ar', name_ar),
        image_url = nullif(v_cat ->> 'image_url', ''),
        is_active = coalesce((v_cat ->> 'is_active')::boolean, is_active),
        sort_order = coalesce((v_cat ->> 'sort_order')::integer, sort_order)
      where id = v_cat_id;
    end if;
    v_cat_ids := v_cat_ids || v_cat_id;
    v_index := v_index + 1;
  end loop;

  -- Items + options.
  v_index := 0;
  for v_item in select * from jsonb_array_elements(
                  coalesce(p_payload -> 'items', '[]'::jsonb)) loop
    v_cat_id := null;
    if (v_item ->> 'category_id') ~ '^[0-9a-fA-F-]{36}$' then
      select id into v_cat_id from public.menu_categories
       where id = (v_item ->> 'category_id')::uuid
         and restaurant_id = p_restaurant_id;
    end if;
    if v_cat_id is null and (v_item ->> 'category_index') ~ '^[0-9]+$' then
      v_cat_id := v_cat_ids[(v_item ->> 'category_index')::integer + 1];
    end if;
    if v_cat_id is null then
      raise exception 'every dish needs a category in this restaurant'
        using errcode = '22023';
    end if;

    v_item_id := null;
    if (v_item ->> 'id') ~ '^[0-9a-fA-F-]{36}$' then
      select id into v_item_id from public.menu_items
       where id = (v_item ->> 'id')::uuid and restaurant_id = p_restaurant_id;
    end if;
    if v_item_id is null then
      insert into public.menu_items (
        restaurant_id, category_id, name_en, name_ar, desc_en, desc_ar,
        recipe_en, recipe_ar, price, image_url, is_available, is_featured,
        allergens, spice_level, prep_minutes, sort_order)
      values (
        p_restaurant_id, v_cat_id,
        trim(coalesce(v_item ->> 'name_en', v_item ->> 'name_ar', '')),
        coalesce(v_item ->> 'name_ar', ''),
        coalesce(v_item ->> 'desc_en', ''), coalesce(v_item ->> 'desc_ar', ''),
        coalesce(v_item ->> 'recipe_en', ''), coalesce(v_item ->> 'recipe_ar', ''),
        greatest(0, coalesce((v_item ->> 'price')::numeric, 0)),
        nullif(v_item ->> 'image_url', ''),
        coalesce((v_item ->> 'is_available')::boolean, true),
        coalesce((v_item ->> 'is_featured')::boolean, false),
        coalesce((select array_agg(x) from jsonb_array_elements_text(
                    coalesce(v_item -> 'allergens', '[]'::jsonb)) x), '{}'),
        least(3, greatest(0, coalesce((v_item ->> 'spice_level')::integer, 0))),
        least(600, greatest(1, coalesce((v_item ->> 'prep_minutes')::integer, 15))),
        coalesce((v_item ->> 'sort_order')::integer, v_index))
      returning id into v_item_id;
    else
      update public.menu_items set
        category_id = v_cat_id,
        name_en = trim(coalesce(v_item ->> 'name_en', name_en)),
        name_ar = coalesce(v_item ->> 'name_ar', name_ar),
        desc_en = coalesce(v_item ->> 'desc_en', desc_en),
        desc_ar = coalesce(v_item ->> 'desc_ar', desc_ar),
        recipe_en = coalesce(v_item ->> 'recipe_en', recipe_en),
        recipe_ar = coalesce(v_item ->> 'recipe_ar', recipe_ar),
        price = greatest(0, coalesce((v_item ->> 'price')::numeric, price)),
        image_url = nullif(v_item ->> 'image_url', ''),
        is_available = coalesce((v_item ->> 'is_available')::boolean, is_available),
        is_featured = coalesce((v_item ->> 'is_featured')::boolean, is_featured),
        allergens = coalesce((select array_agg(x) from jsonb_array_elements_text(
                        coalesce(v_item -> 'allergens', '[]'::jsonb)) x), '{}'),
        spice_level = least(3, greatest(0,
                        coalesce((v_item ->> 'spice_level')::integer, spice_level))),
        prep_minutes = least(600, greatest(1,
                        coalesce((v_item ->> 'prep_minutes')::integer, prep_minutes))),
        sort_order = coalesce((v_item ->> 'sort_order')::integer, sort_order)
      where id = v_item_id;
    end if;
    v_item_ids := v_item_ids || v_item_id;

    -- Options are small; replace the set for this item.
    delete from public.menu_item_options where item_id = v_item_id;
    if jsonb_typeof(coalesce(v_item -> 'options', '[]'::jsonb)) = 'array' then
      for v_opt in select * from jsonb_array_elements(v_item -> 'options') loop
        insert into public.menu_item_options
          (restaurant_id, item_id, name_en, name_ar, price_delta, sort_order)
        values (p_restaurant_id, v_item_id,
          trim(coalesce(v_opt ->> 'name_en', v_opt ->> 'name_ar', '')),
          coalesce(v_opt ->> 'name_ar', ''),
          coalesce((v_opt ->> 'price_delta')::numeric, 0),
          coalesce((v_opt ->> 'sort_order')::integer, 0));
      end loop;
    end if;
    v_index := v_index + 1;
  end loop;

  -- Snapshot semantics: rows the owner removed in the UI are deleted.
  delete from public.menu_items
   where restaurant_id = p_restaurant_id and not (id = any (v_item_ids));
  delete from public.menu_categories
   where restaurant_id = p_restaurant_id and not (id = any (v_cat_ids));

  perform public.write_audit(p_restaurant_id, 'menu.synced', 'menu',
    p_restaurant_id::text,
    jsonb_build_object('categories', coalesce(array_length(v_cat_ids, 1), 0),
                       'items', coalesce(array_length(v_item_ids, 1), 0)));
  return public.menu_json(p_restaurant_id, false);
end $$;
revoke all on function public.sync_menu(uuid, jsonb) from public, anon;
grant execute on function public.sync_menu(uuid, jsonb) to authenticated;

-- ------------------------------------------------------------ guest order
-- Server-priced: item price + option deltas come from menu tables, VAT and
-- service from menu_settings, currency from settings. The payload carries
-- only ids, quantities, option ids (or names) and notes.
-- p_lines: [{item_id, qty, option_ids:[uuid…] | options:[{name_en}], notes}]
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
revoke all on function public.place_guest_order(text, jsonb, text, integer, text, text, uuid)
  from public;
grant execute on function public.place_guest_order(text, jsonb, text, integer, text, text, uuid)
  to anon, authenticated;

commit;
