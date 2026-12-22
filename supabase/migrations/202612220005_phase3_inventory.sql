-- Foodieclicks Phase 3: inventory, suppliers, purchases/receiving.
-- Apply AFTER 202612220001..004, BEFORE 202612220006 (accounting).
-- Approved decisions enforced here, server-side (permissions-matrix.md):
--   * New stock in by RECEIVING only. Quantity changes by movements only;
--     average cost updates from receiving only (weighted average);
--     unit locks after the first movement.
--   * Stock adjustment: mandatory reason (count/waste/damage/hospitality/
--     entry correction), priced at current average cost, actor + time,
--     variance value recorded. An increase worth over 10% of the item
--     value needs OWNER approval before it applies (pending = no qty change).
--   * Archive replaces delete: reason required, history preserved,
--     blocked while the item has a balance.
--   * Correction = new dated entry referencing the original; the original
--     is marked corrected and never edited; effect counted once.
--   * Input VAT is separate from item cost (flows to VAT liability in 006).
--   * supplierCosts grant: unit costs, purchase totals, supplier balances
--     are OMITTED from RPC payloads without it (manager sees quantities
--     and alerts only). No direct table writes; RPCs only. Purchases and
--     movements have no direct SELECT grant at all.
-- client_ref carries the prototype's stable local id so the approved UI
-- keeps its ids; the uuid primary key is the server identity.

begin;

-- ----------------------------------------------------------------- tables
create table if not exists public.stock_categories (
  id            uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  client_ref    text check (client_ref is null or char_length(client_ref) <= 120),
  name          text not null check (char_length(trim(name)) between 1 and 160),
  name_ar       text not null default '' check (char_length(name_ar) <= 160),
  sort_order    integer not null default 0,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (id, restaurant_id)
);
create unique index if not exists stock_categories_client_ref_uidx
  on public.stock_categories(restaurant_id, client_ref) where client_ref is not null;
create index if not exists stock_categories_restaurant_idx
  on public.stock_categories(restaurant_id, sort_order);

create table if not exists public.suppliers (
  id              uuid primary key default gen_random_uuid(),
  restaurant_id   uuid not null references public.restaurants(id) on delete cascade,
  client_ref      text check (client_ref is null or char_length(client_ref) <= 120),
  name            text not null check (char_length(trim(name)) between 1 and 200),
  category        text not null default '' check (char_length(category) <= 160),
  contact         text not null default '' check (char_length(contact) <= 200),
  phone           text not null default '' check (char_length(phone) <= 64),
  email           text not null default '' check (char_length(email) <= 200),
  supplier_type   text not null default 'supplier'
                  check (supplier_type in ('supplier','grocery','shop','market','other')),
  opening_balance numeric(14,2) not null default 0,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  unique (id, restaurant_id)
);
create unique index if not exists suppliers_client_ref_uidx
  on public.suppliers(restaurant_id, client_ref) where client_ref is not null;
create index if not exists suppliers_restaurant_idx on public.suppliers(restaurant_id);

create table if not exists public.stock_items (
  id              uuid primary key default gen_random_uuid(),
  restaurant_id   uuid not null references public.restaurants(id) on delete cascade,
  client_ref      text check (client_ref is null or char_length(client_ref) <= 120),
  category_id     uuid,
  supplier_id     uuid,
  name            text not null check (char_length(trim(name)) between 1 and 200),
  unit            text not null default 'piece' check (char_length(unit) between 1 and 32),
  qty             numeric(14,3) not null default 0,
  avg_cost        numeric(14,4) not null default 0 check (avg_cost >= 0),
  threshold       numeric(14,3) not null default 0 check (threshold >= 0),
  archived_at     timestamptz,
  archived_reason text check (archived_reason is null or char_length(archived_reason) <= 500),
  archived_by     uuid references auth.users(id) on delete set null,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  unique (id, restaurant_id),
  foreign key (category_id, restaurant_id)
    references public.stock_categories(id, restaurant_id) on delete set null,
  foreign key (supplier_id, restaurant_id)
    references public.suppliers(id, restaurant_id) on delete set null
);
create unique index if not exists stock_items_client_ref_uidx
  on public.stock_items(restaurant_id, client_ref) where client_ref is not null;
create index if not exists stock_items_restaurant_idx on public.stock_items(restaurant_id);

create table if not exists public.purchases (
  id               uuid primary key default gen_random_uuid(),
  restaurant_id    uuid not null references public.restaurants(id) on delete cascade,
  client_ref       text check (client_ref is null or char_length(client_ref) <= 120),
  stock_item_id    uuid not null,
  supplier_id      uuid not null,
  item_name        text not null check (char_length(item_name) <= 200),
  supplier_name    text not null check (char_length(supplier_name) <= 200),
  unit             text not null check (char_length(unit) <= 32),
  qty              numeric(14,3) not null,
  unit_cost        numeric(14,4) not null default 0,
  total            numeric(14,2) not null default 0,
  paid_amount      numeric(14,2) not null default 0,
  input_vat_amount numeric(14,2) not null default 0,
  source_type      text not null default 'supplier'
                   check (source_type in ('supplier','grocery','shop','market','other')),
  method           text not null default 'bank' check (method in ('cash','bank','card')),
  purchase_date    date not null,
  notes            text not null default '' check (char_length(notes) <= 2000),
  attachments      jsonb not null default '[]'::jsonb,
  is_correction    boolean not null default false,
  correction_of    uuid,
  corrected_at     timestamptz,
  corrected_by     uuid references auth.users(id) on delete set null,
  correction_reason text check (correction_reason is null or char_length(correction_reason) <= 500),
  created_by       uuid references auth.users(id) on delete set null,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  unique (id, restaurant_id),
  foreign key (stock_item_id, restaurant_id)
    references public.stock_items(id, restaurant_id),
  foreign key (supplier_id, restaurant_id)
    references public.suppliers(id, restaurant_id),
  foreign key (correction_of, restaurant_id)
    references public.purchases(id, restaurant_id)
);
create unique index if not exists purchases_client_ref_uidx
  on public.purchases(restaurant_id, client_ref) where client_ref is not null;
create index if not exists purchases_restaurant_idx
  on public.purchases(restaurant_id, purchase_date desc);
create index if not exists purchases_correction_idx on public.purchases(correction_of);

create table if not exists public.stock_movements (
  id               uuid primary key default gen_random_uuid(),
  restaurant_id    uuid not null references public.restaurants(id) on delete cascade,
  client_ref       text check (client_ref is null or char_length(client_ref) <= 120),
  stock_item_id    uuid not null,
  purchase_id      uuid,
  movement_date    date not null,
  movement_type    text not null check (movement_type in ('in','out','adjustment')),
  -- UI semantics: 'in'/'out' qty is positive; 'adjustment' qty is signed.
  qty              numeric(14,3) not null,
  reason           text not null default '' check (char_length(reason) <= 1000),
  reason_key       text check (reason_key is null or reason_key in
                     ('count','waste','damage','hospitality','entryCorrection')),
  status           text not null default 'applied'
                   check (status in ('applied','pendingApproval','rejected')),
  variance_value   numeric(14,2),
  unit_cost_at_time numeric(14,4),
  actor_user_id    uuid references auth.users(id) on delete set null,
  actor_name       text not null default '' check (char_length(actor_name) <= 200),
  actor_role       text not null default '' check (char_length(actor_role) <= 40),
  approved_by      uuid references auth.users(id) on delete set null,
  approved_at      timestamptz,
  rejected_by      uuid references auth.users(id) on delete set null,
  rejected_at      timestamptz,
  correction_of    uuid,
  order_ref        text check (order_ref is null or char_length(order_ref) <= 120),
  kind             text check (kind is null or char_length(kind) <= 40),
  created_at       timestamptz not null default now(),
  unique (id, restaurant_id),
  foreign key (stock_item_id, restaurant_id)
    references public.stock_items(id, restaurant_id),
  foreign key (purchase_id, restaurant_id)
    references public.purchases(id, restaurant_id) on delete set null,
  foreign key (correction_of, restaurant_id)
    references public.purchases(id, restaurant_id) on delete set null
);
create unique index if not exists stock_movements_client_ref_uidx
  on public.stock_movements(restaurant_id, client_ref) where client_ref is not null;
create index if not exists stock_movements_restaurant_idx
  on public.stock_movements(restaurant_id, movement_date desc);
-- Recipe deduction / cancellation waste once per order + item + kind.
create unique index if not exists stock_movements_order_once_uidx
  on public.stock_movements(restaurant_id, order_ref, stock_item_id, kind)
  where order_ref is not null and kind is not null;

drop trigger if exists stock_categories_touch on public.stock_categories;
create trigger stock_categories_touch before update on public.stock_categories
  for each row execute function public.touch_updated_at();
drop trigger if exists suppliers_touch on public.suppliers;
create trigger suppliers_touch before update on public.suppliers
  for each row execute function public.touch_updated_at();
drop trigger if exists stock_items_touch on public.stock_items;
create trigger stock_items_touch before update on public.stock_items
  for each row execute function public.touch_updated_at();
drop trigger if exists purchases_touch on public.purchases;
create trigger purchases_touch before update on public.purchases
  for each row execute function public.touch_updated_at();

-- ---------------------------------------------------------------- helpers
create or replace function public.can_view_inventory(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.member_role(p_restaurant_id)
         in ('owner','manager','stock_manager','accountant')
$$;

create or replace function public.can_manage_stock(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.member_role(p_restaurant_id)
         in ('owner','manager','stock_manager')
$$;

-- Receiving / correction / paying remaining / balances: supplierCosts only
-- (owner, stock manager, accountant by role, or an owner grant).
create or replace function public.can_supplier_costs(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.has_grant(p_restaurant_id, 'supplierCosts')
$$;

create or replace function public.restaurant_today(p_restaurant_id uuid)
returns date language sql stable security definer set search_path = '' as $$
  select (now() at time zone coalesce(
    (select timezone from public.restaurants where id = p_restaurant_id),
    'Asia/Dubai'))::date
$$;

-- Replaced in Phase 4 (006) with the real day-closing lock. Until then no
-- accounting periods exist, so nothing is locked.
create or replace function public.is_locked_date(p_restaurant_id uuid, p_date date)
returns boolean language sql stable security definer set search_path = '' as $$
  select false
$$;

create or replace function public.require_locked_open(p_restaurant_id uuid, p_date date)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if public.is_locked_date(p_restaurant_id, p_date) then
    raise exception 'this period is closed and locked; use a correction entry in the open period'
      using errcode = 'P0001';
  end if;
end $$;

create or replace function public.actor_label(p_restaurant_id uuid)
returns table (actor_name text, actor_role text)
language sql stable security definer set search_path = '' as $$
  select coalesce(nullif(p.display_name, ''), 'Member'),
         coalesce(m.role::text, '')
    from public.memberships m
    left join public.profiles p on p.id = m.user_id
   where m.restaurant_id = p_restaurant_id and m.user_id = auth.uid()
     and m.status = 'active'
$$;

-- Resolve a UI client_ref (or a uuid) to a row of the same restaurant.
create or replace function public.stock_item_by_ref(p_restaurant_id uuid, p_ref text)
returns public.stock_items language sql stable security definer set search_path = '' as $$
  select * from public.stock_items
   where restaurant_id = p_restaurant_id
     and (client_ref = p_ref or id::text = p_ref) limit 1
$$;
create or replace function public.supplier_by_ref(p_restaurant_id uuid, p_ref text)
returns public.suppliers language sql stable security definer set search_path = '' as $$
  select * from public.suppliers
   where restaurant_id = p_restaurant_id
     and (client_ref = p_ref or id::text = p_ref) limit 1
$$;
create or replace function public.purchase_by_ref(p_restaurant_id uuid, p_ref text)
returns public.purchases language sql stable security definer set search_path = '' as $$
  select * from public.purchases
   where restaurant_id = p_restaurant_id
     and (client_ref = p_ref or id::text = p_ref) limit 1
$$;

revoke all on function public.can_view_inventory(uuid), public.can_manage_stock(uuid),
  public.can_supplier_costs(uuid), public.restaurant_today(uuid),
  public.is_locked_date(uuid, date), public.require_locked_open(uuid, date),
  public.actor_label(uuid), public.stock_item_by_ref(uuid, text),
  public.supplier_by_ref(uuid, text), public.purchase_by_ref(uuid, text)
  from public, anon;
grant execute on function public.can_view_inventory(uuid), public.can_manage_stock(uuid),
  public.can_supplier_costs(uuid) to authenticated;

-- -------------------------------------------------------------------- RLS
alter table public.stock_categories enable row level security;
alter table public.suppliers        enable row level security;
alter table public.stock_items      enable row level security;
alter table public.purchases        enable row level security;
alter table public.stock_movements  enable row level security;

revoke all on public.stock_categories, public.suppliers, public.stock_items,
  public.purchases, public.stock_movements from anon, authenticated;

-- Direct reads are deliberately narrow: categories in full; suppliers and
-- stock items WITHOUT cost/balance columns. Purchases/movements (unit
-- costs, totals, variances) are reachable only through grant-aware RPCs.
grant select on public.stock_categories to authenticated;
grant select (id, restaurant_id, client_ref, name, category, contact, phone,
              email, supplier_type, created_at, updated_at)
  on public.suppliers to authenticated;
grant select (id, restaurant_id, client_ref, category_id, name, unit, qty,
              threshold, archived_at, archived_reason, created_at, updated_at)
  on public.stock_items to authenticated;

drop policy if exists stock_categories_select on public.stock_categories;
create policy stock_categories_select on public.stock_categories
  for select to authenticated
  using (public.can_view_inventory(restaurant_id));
drop policy if exists suppliers_select on public.suppliers;
create policy suppliers_select on public.suppliers
  for select to authenticated
  using (public.can_view_inventory(restaurant_id));
drop policy if exists stock_items_select on public.stock_items;
create policy stock_items_select on public.stock_items
  for select to authenticated
  using (public.can_view_inventory(restaurant_id));
-- purchases / stock_movements: no client policies (deny-by-default).

-- ------------------------------------------------------------- seed defaults
create or replace function public.seed_inventory_defaults(p_restaurant_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.stock_categories
                  where restaurant_id = p_restaurant_id) then
    insert into public.stock_categories (restaurant_id, client_ref, name, name_ar, sort_order)
    values
      (p_restaurant_id,'scat-food','Food','طعام',0),
      (p_restaurant_id,'scat-dishwash','Dishwash / Kitchen cleaning','غسيل الأطباق / تنظيف المطبخ',1),
      (p_restaurant_id,'scat-plastics','Plastics / Packaging','بلاستيك / تغليف',2),
      (p_restaurant_id,'scat-beverages','Beverages','مشروبات',3),
      (p_restaurant_id,'scat-dry-goods','Dry goods','مواد جافة',4),
      (p_restaurant_id,'scat-frozen','Frozen','مجمدات',5),
      (p_restaurant_id,'scat-produce','Produce','خضار وفاكهة',6),
      (p_restaurant_id,'scat-meat','Meat','لحوم',7),
      (p_restaurant_id,'scat-dairy','Dairy','ألبان وأجبان',8),
      (p_restaurant_id,'scat-other','Other','أخرى',9)
    on conflict do nothing;
  end if;
end $$;
revoke all on function public.seed_inventory_defaults(uuid) from public, anon, authenticated;

-- --------------------------------------------------------------- read model
-- Grant-aware inventory payload in the prototype's OPS shape. Without
-- supplierCosts: cost/opening are null, purchases are empty, movement
-- money fields are null, supplier link is blank.
create or replace function public.inventory_json(p_restaurant_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_costs boolean := public.can_supplier_costs(p_restaurant_id);
begin
  return jsonb_build_object(
    'canSupplierCosts', v_costs,
    'stockCategories', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', coalesce(c.client_ref, c.id::text), '_uuid', c.id,
        'name', c.name, 'nameAr', c.name_ar) order by c.sort_order, c.name)
      from public.stock_categories c where c.restaurant_id = p_restaurant_id),
      '[]'::jsonb),
    'suppliers', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', coalesce(s.client_ref, s.id::text), '_uuid', s.id,
        'name', s.name, 'category', s.category, 'contact', s.contact,
        'phone', s.phone, 'email', s.email, 'type', s.supplier_type,
        'opening', case when v_costs then s.opening_balance end)
        order by s.name)
      from public.suppliers s where s.restaurant_id = p_restaurant_id),
      '[]'::jsonb),
    'stock', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', coalesce(i.client_ref, i.id::text), '_uuid', i.id,
        'name', i.name, 'unit', i.unit, 'qty', i.qty,
        'threshold', i.threshold,
        'cost', case when v_costs then i.avg_cost end,
        'categoryId', coalesce(cat.client_ref, cat.id::text),
        'category', coalesce(cat.name, 'Other'),
        'supplierId', case when v_costs
                           then coalesce(sup.client_ref, sup.id::text, '')
                           else '' end,
        'archived', i.archived_at is not null,
        'archivedReason', i.archived_reason,
        'archivedAt', i.archived_at)
        order by i.created_at desc)
      from public.stock_items i
      left join public.stock_categories cat on cat.id = i.category_id
      left join public.suppliers sup on sup.id = i.supplier_id
      where i.restaurant_id = p_restaurant_id),
      '[]'::jsonb),
    'purchases', case when not v_costs then '[]'::jsonb else coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', coalesce(p.client_ref, p.id::text), '_uuid', p.id,
        'date', p.purchase_date,
        'stockId', coalesce(i.client_ref, i.id::text),
        'itemName', p.item_name, 'unit', p.unit, 'qty', p.qty,
        'unitCost', p.unit_cost, 'total', p.total, 'paid', p.paid_amount,
        'remaining', round(p.total - p.paid_amount, 2),
        'inputVatAmount', p.input_vat_amount,
        'sourceType', p.source_type,
        'supplierId', coalesce(s.client_ref, s.id::text),
        'supplierName', p.supplier_name, 'method', p.method,
        'notes', p.notes, 'locked', true, 'attachments', p.attachments,
        'isCorrection', p.is_correction,
        'correctionOf', case when p.correction_of is null then null
          else (select coalesce(cp.client_ref, cp.id::text)
                  from public.purchases cp where cp.id = p.correction_of) end,
        'corrected', p.corrected_at is not null,
        'correctedAt', p.corrected_at, 'correctionReason', p.correction_reason)
        order by p.purchase_date desc, p.created_at desc)
      from public.purchases p
      join public.stock_items i on i.id = p.stock_item_id
      join public.suppliers s on s.id = p.supplier_id
      where p.restaurant_id = p_restaurant_id),
      '[]'::jsonb) end,
    'movements', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', coalesce(m.client_ref, m.id::text), '_uuid', m.id,
        'stockId', coalesce(i.client_ref, i.id::text),
        'date', m.movement_date, 'type', m.movement_type, 'qty', m.qty,
        'reason', m.reason, 'reasonKey', m.reason_key, 'status', m.status,
        'varianceValue', case when v_costs then m.variance_value end,
        'unitCostAtTime', case when v_costs then m.unit_cost_at_time end,
        'actor', m.actor_name, 'actorRole', m.actor_role,
        'at', m.created_at,
        'purchaseId', case when m.purchase_id is null then null
          else (select coalesce(pp.client_ref, pp.id::text)
                  from public.purchases pp where pp.id = m.purchase_id) end,
        'correctionOf', case when m.correction_of is null then null
          else (select coalesce(cp.client_ref, cp.id::text)
                  from public.purchases cp where cp.id = m.correction_of) end,
        'orderId', m.order_ref, 'kind', m.kind)
        order by m.movement_date desc, m.created_at desc)
      from public.stock_movements m
      join public.stock_items i on i.id = m.stock_item_id
      where m.restaurant_id = p_restaurant_id),
      '[]'::jsonb)
  );
end $$;
revoke all on function public.inventory_json(uuid) from public, anon, authenticated;

create or replace function public.get_inventory(p_restaurant_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not public.can_view_inventory(p_restaurant_id) then
    raise exception 'inventory is not available for your role' using errcode = '42501';
  end if;
  perform public.seed_inventory_defaults(p_restaurant_id);
  return public.inventory_json(p_restaurant_id);
end $$;

-- ------------------------------------------------------------ category RPCs
create or replace function public.upsert_stock_category(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.stock_categories;
begin
  if not public.can_manage_stock(p_restaurant_id) then
    raise exception 'stock categories need owner, manager or stock manager'
      using errcode = '42501';
  end if;
  insert into public.stock_categories (restaurant_id, client_ref, name, name_ar)
  values (p_restaurant_id, nullif(p_payload ->> 'id', ''),
          trim(p_payload ->> 'name'),
          coalesce(nullif(trim(p_payload ->> 'nameAr'), ''), trim(p_payload ->> 'name')))
  on conflict (restaurant_id, client_ref) where client_ref is not null
  do update set name = excluded.name, name_ar = excluded.name_ar
  returning * into v_row;
  perform public.write_audit(p_restaurant_id, 'stock.category_saved',
    'stock_category', v_row.id::text, '{}'::jsonb);
  return jsonb_build_object('id', coalesce(v_row.client_ref, v_row.id::text));
end $$;

create or replace function public.delete_stock_category(
  p_restaurant_id uuid, p_ref text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_cat public.stock_categories; v_other uuid;
begin
  if not public.can_manage_stock(p_restaurant_id) then
    raise exception 'stock categories need owner, manager or stock manager'
      using errcode = '42501';
  end if;
  select * into v_cat from public.stock_categories
   where restaurant_id = p_restaurant_id
     and (client_ref = p_ref or id::text = p_ref);
  if not found then return jsonb_build_object('deleted', false); end if;
  select id into v_other from public.stock_categories
   where restaurant_id = p_restaurant_id and id <> v_cat.id
   order by (client_ref = 'scat-other') desc, sort_order limit 1;
  update public.stock_items set category_id = v_other
   where restaurant_id = p_restaurant_id and category_id = v_cat.id;
  delete from public.stock_categories where id = v_cat.id;
  perform public.write_audit(p_restaurant_id, 'stock.category_deleted',
    'stock_category', v_cat.id::text, '{}'::jsonb);
  return jsonb_build_object('deleted', true);
end $$;

-- ------------------------------------------------------------- supplier RPCs
create or replace function public.upsert_supplier(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.suppliers; v_costs boolean;
begin
  if not public.can_view_inventory(p_restaurant_id) then
    raise exception 'suppliers are not available for your role' using errcode = '42501';
  end if;
  v_costs := public.can_supplier_costs(p_restaurant_id);
  -- Opening balance is a supplier-cost field: only grant holders may set it;
  -- other roles keep the stored value (never zeroed by a redacted client).
  insert into public.suppliers (restaurant_id, client_ref, name, category,
    contact, phone, email, supplier_type, opening_balance)
  values (p_restaurant_id, nullif(p_payload ->> 'id', ''),
    trim(p_payload ->> 'name'), coalesce(p_payload ->> 'category', ''),
    coalesce(p_payload ->> 'contact', ''), coalesce(p_payload ->> 'phone', ''),
    coalesce(p_payload ->> 'email', ''),
    coalesce(nullif(p_payload ->> 'type', ''), 'supplier'),
    case when v_costs then coalesce((p_payload ->> 'opening')::numeric, 0)
         else 0 end)
  on conflict (restaurant_id, client_ref) where client_ref is not null
  do update set name = excluded.name, category = excluded.category,
    contact = excluded.contact, phone = excluded.phone,
    email = excluded.email, supplier_type = excluded.supplier_type,
    opening_balance = case when v_costs then excluded.opening_balance
                           else public.suppliers.opening_balance end
  returning * into v_row;
  perform public.write_audit(p_restaurant_id, 'supplier.saved', 'supplier',
    v_row.id::text, '{}'::jsonb);
  return jsonb_build_object('id', coalesce(v_row.client_ref, v_row.id::text));
end $$;

create or replace function public.delete_supplier(
  p_restaurant_id uuid, p_ref text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_sup public.suppliers;
begin
  if not public.can_supplier_costs(p_restaurant_id) then
    raise exception 'supplier changes need supplier-cost permission'
      using errcode = '42501';
  end if;
  v_sup := public.supplier_by_ref(p_restaurant_id, p_ref);
  if v_sup.id is null then return jsonb_build_object('deleted', false); end if;
  if exists (select 1 from public.purchases where supplier_id = v_sup.id)
     or exists (select 1 from public.stock_items where supplier_id = v_sup.id) then
    raise exception 'this supplier is linked to records or stock and cannot be deleted'
      using errcode = 'P0001';
  end if;
  delete from public.suppliers where id = v_sup.id;
  perform public.write_audit(p_restaurant_id, 'supplier.deleted', 'supplier',
    v_sup.id::text, '{}'::jsonb);
  return jsonb_build_object('deleted', true);
end $$;

-- ------------------------------------------------------------ stock item RPCs
-- Creates at zero qty / zero cost (receiving brings stock in). Edits touch
-- name/unit/threshold/category/supplier only; qty and cost in the payload
-- are ignored on purpose. Unit locks after the first movement.
create or replace function public.upsert_stock_item(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_row public.stock_items; v_cat uuid; v_sup uuid; v_costs boolean;
begin
  if not public.can_manage_stock(p_restaurant_id) then
    raise exception 'stock items need owner, manager or stock manager'
      using errcode = '42501';
  end if;
  v_costs := public.can_supplier_costs(p_restaurant_id);
  select id into v_cat from public.stock_categories
   where restaurant_id = p_restaurant_id
     and (client_ref = p_payload ->> 'categoryId'
          or id::text = p_payload ->> 'categoryId');
  if v_costs and coalesce(p_payload ->> 'supplierId', '') <> '' then
    select id into v_sup from public.suppliers
     where restaurant_id = p_restaurant_id
       and (client_ref = p_payload ->> 'supplierId'
            or id::text = p_payload ->> 'supplierId');
  end if;
  v_row := public.stock_item_by_ref(p_restaurant_id, p_payload ->> 'id');
  if v_row.id is null then
    insert into public.stock_items (restaurant_id, client_ref, category_id,
      supplier_id, name, unit, qty, avg_cost, threshold)
    values (p_restaurant_id, nullif(p_payload ->> 'id', ''), v_cat, v_sup,
      trim(p_payload ->> 'name'),
      coalesce(nullif(p_payload ->> 'unit', ''), 'piece'), 0, 0,
      greatest(0, coalesce((p_payload ->> 'threshold')::numeric, 0)))
    returning * into v_row;
  else
    if coalesce(nullif(p_payload ->> 'unit', ''), v_row.unit) <> v_row.unit
       and exists (select 1 from public.stock_movements
                    where stock_item_id = v_row.id) then
      raise exception 'unit is locked after the first movement' using errcode = 'P0001';
    end if;
    update public.stock_items set
      name = trim(p_payload ->> 'name'),
      unit = coalesce(nullif(p_payload ->> 'unit', ''), unit),
      threshold = greatest(0, coalesce((p_payload ->> 'threshold')::numeric, threshold)),
      category_id = coalesce(v_cat, category_id),
      supplier_id = case when v_costs then v_sup else supplier_id end
     where id = v_row.id returning * into v_row;
  end if;
  perform public.write_audit(p_restaurant_id, 'stock.item_saved', 'stock_item',
    v_row.id::text, '{}'::jsonb);
  return jsonb_build_object('id', coalesce(v_row.client_ref, v_row.id::text),
    'qty', v_row.qty, 'cost', case when v_costs then v_row.avg_cost end);
end $$;

create or replace function public.archive_stock_item(
  p_restaurant_id uuid, p_ref text, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.stock_items;
begin
  if not public.can_manage_stock(p_restaurant_id) then
    raise exception 'archiving needs owner, manager or stock manager'
      using errcode = '42501';
  end if;
  if coalesce(trim(p_reason), '') = '' then
    raise exception 'archive reason is required' using errcode = 'P0001';
  end if;
  v_row := public.stock_item_by_ref(p_restaurant_id, p_ref);
  if v_row.id is null then raise exception 'stock item not found' using errcode = 'P0002'; end if;
  if v_row.qty <> 0 then
    raise exception 'cannot archive: item still has a balance; settle it first'
      using errcode = 'P0001';
  end if;
  update public.stock_items set archived_at = now(),
    archived_reason = trim(p_reason), archived_by = auth.uid()
   where id = v_row.id;
  perform public.write_audit(p_restaurant_id, 'stock.item_archived',
    'stock_item', v_row.id::text, jsonb_build_object('reason', trim(p_reason)));
  return jsonb_build_object('archived', true);
end $$;

create or replace function public.restore_stock_item(
  p_restaurant_id uuid, p_ref text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.stock_items;
begin
  if not public.can_manage_stock(p_restaurant_id) then
    raise exception 'restoring needs owner, manager or stock manager'
      using errcode = '42501';
  end if;
  v_row := public.stock_item_by_ref(p_restaurant_id, p_ref);
  if v_row.id is null then raise exception 'stock item not found' using errcode = 'P0002'; end if;
  update public.stock_items set archived_at = null, archived_reason = null,
    archived_by = null where id = v_row.id;
  perform public.write_audit(p_restaurant_id, 'stock.item_restored',
    'stock_item', v_row.id::text, '{}'::jsonb);
  return jsonb_build_object('archived', false);
end $$;

-- ---------------------------------------------------------------- receiving
-- Internal: stock + purchase + movement. Phase 4 replaces the public
-- wrapper to also write the accounting records in the same transaction.
create or replace function public.receive_purchase_internal(
  p_restaurant_id uuid, p_payload jsonb)
returns public.purchases language plpgsql security definer set search_path = '' as $$
declare
  v_item public.stock_items; v_sup public.suppliers; v_purchase public.purchases;
  v_qty numeric := coalesce((p_payload ->> 'qty')::numeric, 0);
  v_cost numeric := coalesce((p_payload ->> 'unitCost')::numeric, 0);
  v_total numeric; v_paid numeric; v_date date;
  v_actor record;
begin
  if not public.can_supplier_costs(p_restaurant_id) then
    raise exception 'receiving needs supplier-cost permission' using errcode = '42501';
  end if;
  if v_qty <= 0 or v_cost < 0 then
    raise exception 'quantity must be above zero and cost cannot be negative'
      using errcode = 'P0001';
  end if;
  v_date := coalesce(nullif(p_payload ->> 'date', '')::date,
                     public.restaurant_today(p_restaurant_id));
  perform public.require_locked_open(p_restaurant_id, v_date);
  v_item := public.stock_item_by_ref(p_restaurant_id, p_payload ->> 'stockId');
  v_sup := public.supplier_by_ref(p_restaurant_id, p_payload ->> 'supplierId');
  if v_item.id is null then raise exception 'stock item not found' using errcode = 'P0002'; end if;
  if v_sup.id is null then raise exception 'supplier not found' using errcode = 'P0002'; end if;
  if v_item.archived_at is not null then
    raise exception 'archived items cannot receive stock; restore it first'
      using errcode = 'P0001';
  end if;
  -- Idempotent retry on the client id.
  v_purchase := public.purchase_by_ref(p_restaurant_id, p_payload ->> 'id');
  if v_purchase.id is not null then return v_purchase; end if;

  v_total := round(v_qty * v_cost, 2);
  v_paid := least(v_total, greatest(0,
    coalesce((p_payload ->> 'paid')::numeric, 0)));

  insert into public.purchases (restaurant_id, client_ref, stock_item_id,
    supplier_id, item_name, supplier_name, unit, qty, unit_cost, total,
    paid_amount, input_vat_amount, source_type, method, purchase_date,
    notes, created_by)
  values (p_restaurant_id, nullif(p_payload ->> 'id', ''), v_item.id, v_sup.id,
    v_item.name, v_sup.name, v_item.unit, v_qty, v_cost, v_total, v_paid,
    greatest(0, coalesce((p_payload ->> 'inputVatAmount')::numeric, 0)),
    coalesce(nullif(p_payload ->> 'sourceType', ''), 'supplier'),
    coalesce(nullif(p_payload ->> 'method', ''), 'bank'), v_date,
    coalesce(p_payload ->> 'notes', ''), auth.uid())
  returning * into v_purchase;

  -- Weighted average cost; quantity by movement only.
  update public.stock_items set
    avg_cost = case when qty + v_qty > 0
      then round((qty * avg_cost + v_qty * v_cost) / (qty + v_qty), 4)
      else v_cost end,
    qty = round(qty + v_qty, 3),
    supplier_id = v_sup.id
   where id = v_item.id;

  select * into v_actor from public.actor_label(p_restaurant_id);
  insert into public.stock_movements (restaurant_id, client_ref, stock_item_id,
    purchase_id, movement_date, movement_type, qty, reason, status,
    unit_cost_at_time, actor_user_id, actor_name, actor_role)
  values (p_restaurant_id, nullif(p_payload ->> 'movementId', ''), v_item.id,
    v_purchase.id, v_date, 'in', v_qty,
    coalesce(nullif(p_payload ->> 'movementReason', ''),
             'Supplier delivery — ' || v_sup.name),
    'applied', v_cost, auth.uid(),
    coalesce(v_actor.actor_name, ''), coalesce(v_actor.actor_role, ''));

  perform public.write_audit(p_restaurant_id, 'stock.received', 'purchase',
    v_purchase.id::text, jsonb_build_object('item', v_item.name));
  return v_purchase;
end $$;
revoke all on function public.receive_purchase_internal(uuid, jsonb)
  from public, anon, authenticated;

create or replace function public.receive_purchase(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_purchase public.purchases;
begin
  v_purchase := public.receive_purchase_internal(p_restaurant_id, p_payload);
  return jsonb_build_object('id', coalesce(v_purchase.client_ref, v_purchase.id::text),
    'total', v_purchase.total, 'paid', v_purchase.paid_amount,
    'remaining', round(v_purchase.total - v_purchase.paid_amount, 2));
end $$;

-- --------------------------------------------------------------- adjustment
create or replace function public.adjust_stock(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_item public.stock_items; v_mv public.stock_movements;
  v_qty numeric := coalesce((p_payload ->> 'qty')::numeric, 0);
  v_reason_key text := p_payload ->> 'reasonKey';
  v_value numeric; v_item_value numeric; v_pending boolean; v_actor record;
  v_date date := public.restaurant_today(p_restaurant_id);
begin
  if not public.can_manage_stock(p_restaurant_id) then
    raise exception 'adjustments need owner, manager or stock manager'
      using errcode = '42501';
  end if;
  if v_reason_key is null or v_reason_key not in
     ('count','waste','damage','hospitality','entryCorrection') then
    raise exception 'adjustment reason is required' using errcode = 'P0001';
  end if;
  if v_qty = 0 then
    raise exception 'adjustment quantity cannot be zero' using errcode = 'P0001';
  end if;
  perform public.require_locked_open(p_restaurant_id, v_date);
  v_item := public.stock_item_by_ref(p_restaurant_id, p_payload ->> 'stockId');
  if v_item.id is null then raise exception 'stock item not found' using errcode = 'P0002'; end if;
  select * into v_mv from public.stock_movements
   where restaurant_id = p_restaurant_id
     and client_ref = nullif(p_payload ->> 'id', '');
  if found then
    return jsonb_build_object('id', coalesce(v_mv.client_ref, v_mv.id::text),
      'status', v_mv.status, 'pending', v_mv.status = 'pendingApproval');
  end if;
  -- Waste/damage/hospitality never take the item below zero (UI rule).
  if v_qty < 0 and v_reason_key in ('waste','damage','hospitality') then
    v_qty := -least(abs(v_qty), greatest(0, v_item.qty));
    if v_qty = 0 then
      return jsonb_build_object('status', 'applied', 'pending', false, 'skipped', true);
    end if;
  end if;
  v_value := round(v_qty * v_item.avg_cost, 2);
  v_item_value := round(v_item.qty * v_item.avg_cost, 2);
  v_pending := v_value > 0
    and (v_item_value <= 0 or v_value > v_item_value * 0.10)
    and public.member_role(p_restaurant_id) <> 'owner';
  select * into v_actor from public.actor_label(p_restaurant_id);
  insert into public.stock_movements (restaurant_id, client_ref, stock_item_id,
    movement_date, movement_type, qty, reason, reason_key, status,
    variance_value, unit_cost_at_time, actor_user_id, actor_name, actor_role)
  values (p_restaurant_id, nullif(p_payload ->> 'id', ''), v_item.id, v_date,
    'adjustment', v_qty, coalesce(p_payload ->> 'reason', v_reason_key),
    v_reason_key, case when v_pending then 'pendingApproval' else 'applied' end,
    v_value, v_item.avg_cost, auth.uid(),
    coalesce(v_actor.actor_name, ''), coalesce(v_actor.actor_role, ''))
  returning * into v_mv;
  if not v_pending then
    update public.stock_items set qty = round(qty + v_qty, 3) where id = v_item.id;
  end if;
  perform public.write_audit(p_restaurant_id,
    case when v_pending then 'stock.adjustment_pending'
         else 'stock.adjustment_applied' end,
    'stock_movement', v_mv.id::text,
    jsonb_build_object('item', v_item.name, 'reason', v_reason_key));
  return jsonb_build_object('id', coalesce(v_mv.client_ref, v_mv.id::text),
    'status', v_mv.status, 'pending', v_pending,
    'varianceValue', case when public.can_supplier_costs(p_restaurant_id)
                          then v_value end);
end $$;

create or replace function public.decide_adjustment(
  p_restaurant_id uuid, p_ref text, p_approve boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_mv public.stock_movements;
begin
  if public.member_role(p_restaurant_id) <> 'owner' then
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

-- ------------------------------------------------------- consumption (orders)
create or replace function public.record_consumption(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_item public.stock_items; v_mv public.stock_movements;
  v_qty numeric := coalesce((p_payload ->> 'qty')::numeric, 0);
  v_actor record; v_date date := public.restaurant_today(p_restaurant_id);
begin
  if public.member_role(p_restaurant_id) not in
     ('owner','manager','stock_manager','cashier') then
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

-- ------------------------------------------------- purchase notes / correction
create or replace function public.update_purchase_notes(
  p_restaurant_id uuid, p_ref text, p_notes text, p_attachments jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_purchase public.purchases;
begin
  if not public.can_supplier_costs(p_restaurant_id) then
    raise exception 'purchase notes need supplier-cost permission'
      using errcode = '42501';
  end if;
  v_purchase := public.purchase_by_ref(p_restaurant_id, p_ref);
  if v_purchase.id is null then
    raise exception 'purchase not found' using errcode = 'P0002';
  end if;
  -- Quantity, price and supplier stay locked after receiving; notes and
  -- attachment names only. Linked accounting notes follow in Phase 4.
  update public.purchases set notes = coalesce(p_notes, notes),
    attachments = coalesce(p_attachments, attachments)
   where id = v_purchase.id;
  perform public.write_audit(p_restaurant_id, 'purchase.notes_updated',
    'purchase', v_purchase.id::text, '{}'::jsonb);
  return jsonb_build_object('saved', true);
end $$;

-- Internal correction: delta purchase(s) + movement, original marked.
-- Payload: purchaseId, qty (target), unitCost (target), supplierId,
-- reason, inputVatDelta. Phase 4 wrapper adds accounting records.
create or replace function public.correct_purchase_internal(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_orig public.purchases; v_item public.stock_items; v_sup public.suppliers;
  v_reason text := trim(coalesce(p_payload ->> 'reason', ''));
  v_qty numeric := coalesce((p_payload ->> 'qty')::numeric, -1);
  v_cost numeric := coalesce((p_payload ->> 'unitCost')::numeric, -1);
  v_eff_qty numeric; v_eff_total numeric; v_new_total numeric;
  v_delta_qty numeric; v_delta_total numeric; v_vat_delta numeric;
  v_date date := public.restaurant_today(p_restaurant_id);
  v_actor record; v_created jsonb := '[]'::jsonb; v_cp public.purchases;
begin
  if not public.can_supplier_costs(p_restaurant_id) then
    raise exception 'correction needs supplier-cost permission' using errcode = '42501';
  end if;
  if v_reason = '' then
    raise exception 'correction reason is required' using errcode = 'P0001';
  end if;
  if v_qty < 0 or v_cost < 0 then
    raise exception 'quantity and cost cannot be negative' using errcode = 'P0001';
  end if;
  perform public.require_locked_open(p_restaurant_id, v_date);
  v_orig := public.purchase_by_ref(p_restaurant_id, p_payload ->> 'purchaseId');
  if v_orig.id is null then raise exception 'purchase not found' using errcode = 'P0002'; end if;
  if v_orig.is_correction then
    raise exception 'correct the original purchase, not a correction entry'
      using errcode = 'P0001';
  end if;
  v_sup := public.supplier_by_ref(p_restaurant_id,
    coalesce(nullif(p_payload ->> 'supplierId', ''), v_orig.supplier_id::text));
  if v_sup.id is null then raise exception 'supplier not found' using errcode = 'P0002'; end if;
  select * into v_item from public.stock_items where id = v_orig.stock_item_id;

  select v_orig.qty + coalesce(sum(qty), 0),
         v_orig.total + coalesce(sum(total), 0)
    into v_eff_qty, v_eff_total
    from public.purchases where correction_of = v_orig.id;
  v_new_total := round(v_qty * v_cost, 2);
  v_delta_qty := round(v_qty - v_eff_qty, 3);
  v_delta_total := round(v_new_total - v_eff_total, 2);
  v_vat_delta := round(coalesce((p_payload ->> 'inputVatDelta')::numeric, 0), 2);
  select * into v_actor from public.actor_label(p_restaurant_id);

  -- Stock quantity/value move by the delta only (counted once).
  update public.stock_items set
    qty = round(qty + v_delta_qty, 3),
    avg_cost = case when qty + v_delta_qty > 0
      then round((qty * avg_cost + v_delta_total) / (qty + v_delta_qty), 4)
      else v_cost end,
    supplier_id = case when v_sup.id <> v_orig.supplier_id then v_sup.id
                       else supplier_id end
   where id = v_item.id;

  if v_sup.id = v_orig.supplier_id then
    insert into public.purchases (restaurant_id, stock_item_id, supplier_id,
      item_name, supplier_name, unit, qty, unit_cost, total, paid_amount,
      input_vat_amount, source_type, method, purchase_date, notes,
      is_correction, correction_of, created_by)
    values (p_restaurant_id, v_item.id, v_sup.id, v_orig.item_name, v_sup.name,
      v_orig.unit, v_delta_qty, v_cost, v_delta_total, 0, v_vat_delta,
      v_orig.source_type, v_orig.method, v_date,
      'Correction of ' || v_orig.purchase_date || ' — ' || v_reason,
      true, v_orig.id, auth.uid())
    returning * into v_cp;
    v_created := v_created || jsonb_build_object('id', v_cp.id,
      'supplierId', v_sup.id, 'total', v_delta_total, 'inputVat', v_vat_delta);
  else
    insert into public.purchases (restaurant_id, stock_item_id, supplier_id,
      item_name, supplier_name, unit, qty, unit_cost, total, paid_amount,
      input_vat_amount, source_type, method, purchase_date, notes,
      is_correction, correction_of, created_by)
    values (p_restaurant_id, v_item.id, v_orig.supplier_id, v_orig.item_name,
      v_orig.supplier_name, v_orig.unit, round(-v_eff_qty, 3), v_cost,
      round(-v_eff_total, 2), 0, 0, v_orig.source_type, v_orig.method, v_date,
      'Correction of ' || v_orig.purchase_date || ' — ' || v_reason,
      true, v_orig.id, auth.uid())
    returning * into v_cp;
    v_created := v_created || jsonb_build_object('id', v_cp.id,
      'supplierId', v_orig.supplier_id, 'total', round(-v_eff_total, 2),
      'inputVat', 0);
    insert into public.purchases (restaurant_id, stock_item_id, supplier_id,
      item_name, supplier_name, unit, qty, unit_cost, total, paid_amount,
      input_vat_amount, source_type, method, purchase_date, notes,
      is_correction, correction_of, created_by)
    values (p_restaurant_id, v_item.id, v_sup.id, v_orig.item_name, v_sup.name,
      v_orig.unit, v_qty, v_cost, v_new_total, 0, v_vat_delta,
      v_orig.source_type, v_orig.method, v_date,
      'Correction of ' || v_orig.purchase_date || ' — ' || v_reason,
      true, v_orig.id, auth.uid())
    returning * into v_cp;
    v_created := v_created || jsonb_build_object('id', v_cp.id,
      'supplierId', v_sup.id, 'total', v_new_total, 'inputVat', v_vat_delta);
  end if;

  if v_delta_qty <> 0 then
    insert into public.stock_movements (restaurant_id, stock_item_id,
      movement_date, movement_type, qty, reason, reason_key, status,
      variance_value, unit_cost_at_time, actor_user_id, actor_name,
      actor_role, correction_of)
    values (p_restaurant_id, v_item.id, v_date, 'adjustment', v_delta_qty,
      'Correction entry: ' || v_reason, 'entryCorrection', 'applied',
      v_delta_total, v_cost, auth.uid(),
      coalesce(v_actor.actor_name, ''), coalesce(v_actor.actor_role, ''),
      v_orig.id);
  end if;

  update public.purchases set corrected_at = now(), corrected_by = auth.uid(),
    correction_reason = v_reason where id = v_orig.id;
  perform public.write_audit(p_restaurant_id, 'purchase.corrected', 'purchase',
    v_orig.id::text, jsonb_build_object('reason', v_reason));
  return jsonb_build_object('originalId', v_orig.id, 'created', v_created,
    'deltaQty', v_delta_qty, 'deltaTotal', v_delta_total, 'date', v_date,
    'itemName', v_orig.item_name, 'method', v_orig.method,
    'reason', v_reason);
end $$;
revoke all on function public.correct_purchase_internal(uuid, jsonb)
  from public, anon, authenticated;

create or replace function public.correct_purchase(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  return public.correct_purchase_internal(p_restaurant_id, p_payload);
end $$;

-- Paying remaining: internal part updates the purchase; Phase 4 wrapper
-- writes the dated repayment record (pending record untouched).
create or replace function public.pay_purchase_remaining_internal(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_purchase public.purchases; v_amount numeric; v_remaining numeric;
  v_date date;
begin
  if not public.can_supplier_costs(p_restaurant_id) then
    raise exception 'payment needs supplier-cost permission' using errcode = '42501';
  end if;
  v_purchase := public.purchase_by_ref(p_restaurant_id, p_payload ->> 'purchaseId');
  if v_purchase.id is null then
    raise exception 'purchase not found' using errcode = 'P0002';
  end if;
  v_remaining := round(v_purchase.total - v_purchase.paid_amount, 2);
  v_amount := least(v_remaining, greatest(0,
    coalesce((p_payload ->> 'amount')::numeric, 0)));
  if v_amount <= 0 then
    raise exception 'nothing remaining to pay on this purchase' using errcode = 'P0001';
  end if;
  v_date := coalesce(nullif(p_payload ->> 'date', '')::date,
                     public.restaurant_today(p_restaurant_id));
  perform public.require_locked_open(p_restaurant_id, v_date);
  update public.purchases set paid_amount = round(paid_amount + v_amount, 2)
   where id = v_purchase.id returning * into v_purchase;
  perform public.write_audit(p_restaurant_id, 'purchase.remaining_paid',
    'purchase', v_purchase.id::text, '{}'::jsonb);
  return jsonb_build_object('purchaseId', v_purchase.id,
    'amount', v_amount, 'date', v_date,
    'method', coalesce(nullif(p_payload ->> 'method', ''), 'bank'),
    'supplierId', v_purchase.supplier_id,
    'itemName', v_purchase.item_name,
    'supplierName', v_purchase.supplier_name,
    'remaining', round(v_purchase.total - v_purchase.paid_amount, 2));
end $$;
revoke all on function public.pay_purchase_remaining_internal(uuid, jsonb)
  from public, anon, authenticated;

create or replace function public.pay_purchase_remaining(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  return public.pay_purchase_remaining_internal(p_restaurant_id, p_payload);
end $$;

revoke all on function public.get_inventory(uuid),
  public.upsert_stock_category(uuid, jsonb),
  public.delete_stock_category(uuid, text),
  public.upsert_supplier(uuid, jsonb), public.delete_supplier(uuid, text),
  public.upsert_stock_item(uuid, jsonb),
  public.archive_stock_item(uuid, text, text),
  public.restore_stock_item(uuid, text),
  public.receive_purchase(uuid, jsonb), public.adjust_stock(uuid, jsonb),
  public.decide_adjustment(uuid, text, boolean),
  public.record_consumption(uuid, jsonb),
  public.update_purchase_notes(uuid, text, text, jsonb),
  public.correct_purchase(uuid, jsonb),
  public.pay_purchase_remaining(uuid, jsonb)
  from public, anon;
grant execute on function public.get_inventory(uuid),
  public.upsert_stock_category(uuid, jsonb),
  public.delete_stock_category(uuid, text),
  public.upsert_supplier(uuid, jsonb), public.delete_supplier(uuid, text),
  public.upsert_stock_item(uuid, jsonb),
  public.archive_stock_item(uuid, text, text),
  public.restore_stock_item(uuid, text),
  public.receive_purchase(uuid, jsonb), public.adjust_stock(uuid, jsonb),
  public.decide_adjustment(uuid, text, boolean),
  public.record_consumption(uuid, jsonb),
  public.update_purchase_notes(uuid, text, text, jsonb),
  public.correct_purchase(uuid, jsonb),
  public.pay_purchase_remaining(uuid, jsonb)
  to authenticated;

commit;
