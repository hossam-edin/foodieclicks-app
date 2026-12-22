-- Foodieclicks Phase 4: accounting, day closing/locking, two numbers.
-- Apply AFTER 202612220005 (inventory). Approved decisions, server-side:
--   * Two numbers, cash closing FIRST: (1) cash closing = opening float +
--     settled in - settled out; (2) operating profit = revenue ex VAT/
--     service - accrued expenses - food consumption - labour. Purchases,
--     advances and withdrawals are cash/liability, never operating cost.
--   * Input VAT separate from item cost; VAT liability = output - input.
--   * Locked periods: a closed day locks that date and everything through
--     it; locked records are never edited/trashed - correction is a new
--     entry dated today with a reason. Reopening needs owner + reason.
--   * Supplier/advance repayment is a new dated event; the pending record
--     is untouched. Cash counts in the repayment month only.
--   * salaryDetails grant: staff-money records (salary/advance/deduction/
--     bonus/advance repayment) are collapsed to month totals in RPC
--     payloads without it - no name, no individual amount, totals stay.
--     supplierCosts likewise collapses supplier-payment rows. Records
--     table has NO direct SELECT grant; grant-aware RPCs only.
--   * Receiving/correction/pay-remaining wrappers from Phase 3 now also
--     write their accounting records in the same transaction.
-- Employee link is employee_ref text until the HR phase creates employees;
-- employee_name is a display snapshot taken at entry time.

begin;

-- ----------------------------------------------------------------- tables
create table if not exists public.money_sources (
  id            uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  client_ref    text check (client_ref is null or char_length(client_ref) <= 120),
  name          text not null check (char_length(trim(name)) between 1 and 160),
  source_type   text not null default 'expenseSource'
                check (source_type in ('salesChannel','expenseSource','bankAccount','other')),
  is_active     boolean not null default true,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (id, restaurant_id)
);
create unique index if not exists money_sources_client_ref_uidx
  on public.money_sources(restaurant_id, client_ref) where client_ref is not null;

create table if not exists public.accounting_records (
  id               uuid primary key default gen_random_uuid(),
  restaurant_id    uuid not null references public.restaurants(id) on delete cascade,
  client_ref       text check (client_ref is null or char_length(client_ref) <= 120),
  record_type      text not null check (record_type in
    ('revenue','expense','supplierPayment','advance','withdrawal',
     'salary','deduction','bonus','advanceRepayment')),
  record_date      date not null,
  title            text not null check (char_length(trim(title)) between 1 and 300),
  category         text not null default '' check (char_length(category) <= 160),
  source_id        uuid,
  amount           numeric(14,2) not null,
  method           text not null default 'bank'
                   check (method in ('cash','bank','card','salary')),
  status           text not null default 'paid'
                   check (status in ('paid','pending','outstanding','repaid')),
  notes            text not null default '' check (char_length(notes) <= 2000),
  supplier_id      uuid,
  employee_ref     text check (employee_ref is null or char_length(employee_ref) <= 120),
  employee_name    text check (employee_name is null or char_length(employee_name) <= 200),
  purchase_id      uuid,
  vat_amount       numeric(14,2) not null default 0,
  service_amount   numeric(14,2) not null default 0,
  input_vat_amount numeric(14,2) not null default 0,
  channel          text check (channel is null or channel in ('manual','qr')),
  correction_of    uuid,
  repayment_of     uuid,
  settlement_of    uuid,
  order_ref        text check (order_ref is null or char_length(order_ref) <= 120),
  trashed_at       timestamptz,
  trashed_by       uuid references auth.users(id) on delete set null,
  created_by       uuid references auth.users(id) on delete set null,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  unique (id, restaurant_id),
  foreign key (source_id, restaurant_id)
    references public.money_sources(id, restaurant_id) on delete set null,
  foreign key (supplier_id, restaurant_id)
    references public.suppliers(id, restaurant_id) on delete set null,
  foreign key (purchase_id, restaurant_id)
    references public.purchases(id, restaurant_id) on delete set null,
  foreign key (correction_of, restaurant_id)
    references public.accounting_records(id, restaurant_id) on delete set null,
  foreign key (repayment_of, restaurant_id)
    references public.accounting_records(id, restaurant_id) on delete set null,
  foreign key (settlement_of, restaurant_id)
    references public.accounting_records(id, restaurant_id) on delete set null
);
create unique index if not exists accounting_records_client_ref_uidx
  on public.accounting_records(restaurant_id, client_ref) where client_ref is not null;
create unique index if not exists accounting_records_order_uidx
  on public.accounting_records(restaurant_id, order_ref)
  where order_ref is not null and trashed_at is null;
create index if not exists accounting_records_restaurant_idx
  on public.accounting_records(restaurant_id, record_date desc)
  where trashed_at is null;
create index if not exists accounting_records_purchase_idx
  on public.accounting_records(purchase_id) where purchase_id is not null;

create table if not exists public.day_closings (
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  closing_date  date not null,
  opening_float numeric(14,2) not null default 0 check (opening_float >= 0),
  counted       numeric(14,2) not null default 0 check (counted >= 0),
  expected      numeric(14,2) not null default 0,
  variance      numeric(14,2) not null default 0,
  status        text not null default 'closed' check (status in ('closed','review')),
  locked        boolean not null default true,
  closed_by     uuid references auth.users(id) on delete set null,
  closed_at     timestamptz not null default now(),
  reopen_log    jsonb not null default '[]'::jsonb,
  primary key (restaurant_id, closing_date)
);

create table if not exists public.ops_settings (
  restaurant_id    uuid primary key references public.restaurants(id) on delete cascade,
  food_cost_method text not null default 'recipe'
                   check (food_cost_method in ('recipe','equation')),
  locked_through   date,
  acct_categories  jsonb not null default '{}'::jsonb,
  updated_at       timestamptz not null default now()
);

create table if not exists public.inventory_snapshots (
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  month         date not null,
  opening_value numeric(14,2) not null default 0 check (opening_value >= 0),
  closing_value numeric(14,2) not null default 0 check (closing_value >= 0),
  primary key (restaurant_id, month)
);

drop trigger if exists money_sources_touch on public.money_sources;
create trigger money_sources_touch before update on public.money_sources
  for each row execute function public.touch_updated_at();
drop trigger if exists accounting_records_touch on public.accounting_records;
create trigger accounting_records_touch before update on public.accounting_records
  for each row execute function public.touch_updated_at();
drop trigger if exists ops_settings_touch on public.ops_settings;
create trigger ops_settings_touch before update on public.ops_settings
  for each row execute function public.touch_updated_at();

-- ---------------------------------------------------------------- helpers
create or replace function public.can_view_accounting(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.member_role(p_restaurant_id) in ('owner','manager','accountant')
$$;

create or replace function public.can_salary_details(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.has_grant(p_restaurant_id, 'salaryDetails')
$$;

-- Real locked-period rule replaces the Phase 3 stub: a locked closing
-- locks its date; locked_through locks everything up to and including it.
create or replace function public.is_locked_date(p_restaurant_id uuid, p_date date)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.day_closings
                  where restaurant_id = p_restaurant_id
                    and closing_date = p_date and locked)
      or exists (select 1 from public.ops_settings
                  where restaurant_id = p_restaurant_id
                    and locked_through is not null
                    and p_date <= locked_through)
$$;

create or replace function public.record_by_ref(p_restaurant_id uuid, p_ref text)
returns public.accounting_records language sql stable security definer
set search_path = '' as $$
  select * from public.accounting_records
   where restaurant_id = p_restaurant_id
     and (client_ref = p_ref or id::text = p_ref) limit 1
$$;

create or replace function public.source_by_ref(p_restaurant_id uuid, p_ref text)
returns public.money_sources language sql stable security definer
set search_path = '' as $$
  select * from public.money_sources
   where restaurant_id = p_restaurant_id
     and (client_ref = p_ref or id::text = p_ref) limit 1
$$;

-- Pick the money source the UI would pick for a method.
create or replace function public.default_source(
  p_restaurant_id uuid, p_method text, p_kind text)
returns uuid language sql stable security definer set search_path = '' as $$
  select id from public.money_sources
   where restaurant_id = p_restaurant_id and is_active
   order by
     case
       when p_method = 'cash' and name ilike '%cash%' then 0
       when p_method = 'bank' and source_type = 'bankAccount' then 0
       when p_method = 'card' and (name ilike '%card%' or name ilike '%qr%') then 0
       when p_kind = 'revenue' and source_type = 'salesChannel' then 1
       when p_kind = 'expense' and source_type = 'expenseSource' then 1
       else 2 end,
     created_at
   limit 1
$$;

revoke all on function public.can_view_accounting(uuid),
  public.can_salary_details(uuid), public.record_by_ref(uuid, text),
  public.source_by_ref(uuid, text), public.default_source(uuid, text, text)
  from public, anon;
grant execute on function public.can_view_accounting(uuid),
  public.can_salary_details(uuid) to authenticated;

-- -------------------------------------------------------------------- RLS
alter table public.money_sources      enable row level security;
alter table public.accounting_records enable row level security;
alter table public.day_closings       enable row level security;
alter table public.ops_settings       enable row level security;
alter table public.inventory_snapshots enable row level security;

revoke all on public.money_sources, public.accounting_records,
  public.day_closings, public.ops_settings, public.inventory_snapshots
  from anon, authenticated;

grant select on public.money_sources, public.day_closings, public.ops_settings
  to authenticated;
-- inventory_snapshots values are supplier-cost territory.
grant select on public.inventory_snapshots to authenticated;

drop policy if exists money_sources_select on public.money_sources;
create policy money_sources_select on public.money_sources
  for select to authenticated using (public.can_view_accounting(restaurant_id));
drop policy if exists day_closings_select on public.day_closings;
create policy day_closings_select on public.day_closings
  for select to authenticated using (public.can_view_accounting(restaurant_id));
drop policy if exists ops_settings_select on public.ops_settings;
create policy ops_settings_select on public.ops_settings
  for select to authenticated using (public.can_view_accounting(restaurant_id));
drop policy if exists inventory_snapshots_select on public.inventory_snapshots;
create policy inventory_snapshots_select on public.inventory_snapshots
  for select to authenticated using (public.can_supplier_costs(restaurant_id));
-- accounting_records: no client policies (deny-by-default, RPC only).

-- ------------------------------------------------------------- seed defaults
create or replace function public.seed_accounting_defaults(p_restaurant_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  insert into public.ops_settings (restaurant_id) values (p_restaurant_id)
  on conflict do nothing;
  if not exists (select 1 from public.money_sources
                  where restaurant_id = p_restaurant_id) then
    insert into public.money_sources
      (restaurant_id, client_ref, name, source_type, is_active)
    values
      (p_restaurant_id,'src-qr','QR orders','salesChannel',true),
      (p_restaurant_id,'src-cash','Cash register','salesChannel',true),
      (p_restaurant_id,'src-bank','Main bank account','bankAccount',true),
      (p_restaurant_id,'src-ops','Operations','expenseSource',true)
    on conflict do nothing;
  end if;
end $$;
revoke all on function public.seed_accounting_defaults(uuid)
  from public, anon, authenticated;

-- ------------------------------------------------------- record JSON (shape)
create or replace function public.record_json(r public.accounting_records)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'id', coalesce(r.client_ref, r.id::text), '_uuid', r.id,
    'type', r.record_type, 'date', r.record_date, 'title', r.title,
    'category', r.category,
    'sourceId', coalesce((select coalesce(s.client_ref, s.id::text)
                            from public.money_sources s where s.id = r.source_id), ''),
    'amount', r.amount, 'method', r.method, 'status', r.status,
    'notes', r.notes,
    'supplierId', coalesce((select coalesce(s.client_ref, s.id::text)
                              from public.suppliers s where s.id = r.supplier_id), ''),
    'employeeId', coalesce(r.employee_ref, ''),
    'employeeName', r.employee_name,
    'purchaseId', (select coalesce(p.client_ref, p.id::text)
                     from public.purchases p where p.id = r.purchase_id),
    'vatAmount', r.vat_amount, 'serviceAmount', r.service_amount,
    'inputVatAmount', r.input_vat_amount, 'channel', r.channel,
    'correctionOf', (select coalesce(c.client_ref, c.id::text)
                       from public.accounting_records c where c.id = r.correction_of),
    'repaymentOf', (select coalesce(c.client_ref, c.id::text)
                      from public.accounting_records c where c.id = r.repayment_of),
    'settlementOf', (select coalesce(c.client_ref, c.id::text)
                       from public.accounting_records c where c.id = r.settlement_of))
$$;
revoke all on function public.record_json(public.accounting_records)
  from public, anon, authenticated;

-- Grant-aware records: staff money collapses without salaryDetails and
-- supplier payments collapse without supplierCosts. Collapsing groups by
-- month + type + status + method so every total (cash closing, labour,
-- operating profit) stays exact while names/individual amounts vanish.
create or replace function public.records_json(p_restaurant_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_salary boolean := public.can_salary_details(p_restaurant_id);
  v_costs  boolean := public.can_supplier_costs(p_restaurant_id);
  v_out jsonb;
begin
  select coalesce(jsonb_agg(x order by x ->> 'date' desc), '[]'::jsonb)
    into v_out
  from (
    select public.record_json(r) as x
      from public.accounting_records r
     where r.restaurant_id = p_restaurant_id and r.trashed_at is null
       and (v_salary or r.record_type not in
            ('salary','advance','deduction','bonus','advanceRepayment'))
       and (v_costs or r.record_type <> 'supplierPayment')
    union all
    select jsonb_build_object(
        'id', 'agg-staff-' || to_char(date_trunc('month', r.record_date), 'YYYY-MM')
              || '-' || r.record_type || '-' || r.status || '-' || r.method,
        'type', r.record_type,
        'date', (date_trunc('month', r.record_date) + interval '1 month'
                 - interval '1 day')::date,
        'title', 'Staff money (total)', 'category', 'Staff money',
        'sourceId', '', 'amount', round(sum(r.amount), 2),
        'method', r.method, 'status', r.status, 'notes', '',
        'supplierId', '', 'employeeId', '', 'employeeName', null,
        'purchaseId', null, 'vatAmount', 0, 'serviceAmount', 0,
        'inputVatAmount', 0, 'channel', null, 'correctionOf', null,
        'repaymentOf', null, 'settlementOf', null, 'redactedTotal', true)
      from public.accounting_records r
     where r.restaurant_id = p_restaurant_id and r.trashed_at is null
       and not v_salary
       and r.record_type in ('salary','advance','deduction','bonus','advanceRepayment')
     group by date_trunc('month', r.record_date), r.record_type, r.status, r.method
    union all
    select jsonb_build_object(
        'id', 'agg-supplier-' || to_char(date_trunc('month', r.record_date), 'YYYY-MM')
              || '-' || r.status || '-' || r.method,
        'type', 'supplierPayment',
        'date', (date_trunc('month', r.record_date) + interval '1 month'
                 - interval '1 day')::date,
        'title', 'Supplier payments (total)', 'category', 'Supplier payments',
        'sourceId', '', 'amount', round(sum(r.amount), 2),
        'method', r.method, 'status', r.status, 'notes', '',
        'supplierId', '', 'employeeId', '', 'employeeName', null,
        'purchaseId', null, 'vatAmount', 0, 'serviceAmount', 0,
        'inputVatAmount', round(sum(r.input_vat_amount), 2),
        'channel', null, 'correctionOf', null,
        'repaymentOf', null, 'settlementOf', null, 'redactedTotal', true)
      from public.accounting_records r
     where r.restaurant_id = p_restaurant_id and r.trashed_at is null
       and not v_costs and r.record_type = 'supplierPayment'
     group by date_trunc('month', r.record_date), r.status, r.method
  ) rows;
  return v_out;
end $$;
revoke all on function public.records_json(uuid) from public, anon, authenticated;

-- ------------------------------------------------------------ two numbers
-- Server formula, one definition for every screen/report:
--   1 cash closing = float + settled in - settled out
--   2 operating profit = net sales ex VAT/service - accrued expenses
--                        - food consumption - labour
create or replace function public.accounting_summary(
  p_restaurant_id uuid, p_month text default null, p_float numeric default 0)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_from date; v_to date; v_method text;
  v_in numeric; v_out numeric; v_net_sales numeric; v_expenses numeric;
  v_food numeric; v_labour numeric; v_vat_out numeric; v_vat_in numeric;
  v_service numeric; v_opening numeric; v_closing numeric; v_purchases numeric;
begin
  if not public.can_view_accounting(p_restaurant_id) then
    raise exception 'accounting is not available for your role' using errcode = '42501';
  end if;
  v_from := coalesce(
    (case when length(nullif(p_month, '')) = 7 then (p_month || '-01')::date
          else nullif(p_month, '')::date end),
                     date_trunc('month', public.restaurant_today(p_restaurant_id))::date);
  v_from := date_trunc('month', v_from)::date;
  v_to := (v_from + interval '1 month')::date;
  select coalesce(food_cost_method, 'recipe') into v_method
    from public.ops_settings where restaurant_id = p_restaurant_id;
  v_method := coalesce(v_method, 'recipe');

  -- Settled cash (signedAmount rules from the approved UI).
  select
    coalesce(sum(case
      when record_type = 'revenue' and status = 'paid' then amount
      when record_type = 'advanceRepayment' and method <> 'salary' then amount
      else 0 end), 0),
    coalesce(sum(case
      when record_type = 'advance' and status = 'outstanding' then amount
      when record_type in ('expense','supplierPayment','withdrawal','salary','bonus')
           and status = 'paid' then amount
      else 0 end), 0),
    coalesce(sum(case when record_type = 'revenue'
                      then amount - vat_amount - service_amount else 0 end), 0),
    coalesce(sum(case when record_type = 'expense' then amount else 0 end), 0),
    coalesce(sum(case when record_type in ('salary','bonus') then amount
                      when record_type = 'deduction' then -amount else 0 end), 0),
    coalesce(sum(case when record_type = 'revenue' then vat_amount else 0 end), 0),
    coalesce(sum(case when record_type in ('expense','supplierPayment')
                      then input_vat_amount else 0 end), 0),
    coalesce(sum(case when record_type = 'revenue' then service_amount else 0 end), 0)
  into v_in, v_out, v_net_sales, v_expenses, v_labour,
       v_vat_out, v_vat_in, v_service
  from public.accounting_records
  where restaurant_id = p_restaurant_id and trashed_at is null
    and record_date >= v_from and record_date < v_to;

  if v_method = 'equation' then
    select coalesce(opening_value, 0), coalesce(closing_value, 0)
      into v_opening, v_closing
      from public.inventory_snapshots
     where restaurant_id = p_restaurant_id and month = v_from;
    select coalesce(sum(total), 0) into v_purchases
      from public.purchases
     where restaurant_id = p_restaurant_id
       and purchase_date >= v_from and purchase_date < v_to;
    v_food := greatest(0, round(coalesce(v_opening, 0) + v_purchases
                                - coalesce(v_closing, 0), 2));
  else
    select coalesce(round(sum(qty * coalesce(unit_cost_at_time, 0)), 2), 0)
      into v_food
      from public.stock_movements
     where restaurant_id = p_restaurant_id and movement_type = 'out'
       and status = 'applied'
       and movement_date >= v_from and movement_date < v_to;
  end if;

  return jsonb_build_object(
    'month', to_char(v_from, 'YYYY-MM'),
    'cashClosing', jsonb_build_object(
      'float', round(coalesce(p_float, 0), 2),
      'moneyIn', round(v_in, 2), 'moneyOut', round(v_out, 2),
      'netCash', round(v_in - v_out, 2),
      'expected', round(coalesce(p_float, 0) + v_in - v_out, 2)),
    'operatingProfit', round(v_net_sales - v_expenses - v_food - v_labour, 2),
    'netSales', round(v_net_sales, 2),
    'accruedExpenses', round(v_expenses, 2),
    'foodCost', round(v_food, 2), 'foodMethod', v_method,
    'labourCost', round(v_labour, 2),
    'foodPct', case when v_net_sales > 0
      then round(v_food / v_net_sales * 1000) / 10 else 0 end,
    'labourPct', case when v_net_sales > 0
      then round(v_labour / v_net_sales * 1000) / 10 else 0 end,
    'primePct', case when v_net_sales > 0
      then round((v_food + v_labour) / v_net_sales * 1000) / 10 else 0 end,
    'outputVat', round(v_vat_out, 2), 'inputVat', round(v_vat_in, 2),
    'vatLiability', round(v_vat_out - v_vat_in, 2),
    'service', round(v_service, 2));
end $$;

-- --------------------------------------------------------------- read model
create or replace function public.get_inventory_accounting(p_restaurant_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_inv boolean := public.can_view_inventory(p_restaurant_id);
  v_acct boolean := public.can_view_accounting(p_restaurant_id);
  v_costs boolean := public.can_supplier_costs(p_restaurant_id);
  v_settings public.ops_settings;
  v_out jsonb;
begin
  if not public.is_member(p_restaurant_id) then
    raise exception 'not a member of this restaurant' using errcode = '42501';
  end if;
  if v_inv then perform public.seed_inventory_defaults(p_restaurant_id); end if;
  if v_acct then perform public.seed_accounting_defaults(p_restaurant_id); end if;
  select * into v_settings from public.ops_settings
   where restaurant_id = p_restaurant_id;

  v_out := jsonb_build_object(
    'permissions', jsonb_build_object(
      'inventory', v_inv, 'accounting', v_acct,
      'supplierCosts', v_costs,
      'salaryDetails', public.can_salary_details(p_restaurant_id),
      'role', public.member_role(p_restaurant_id)),
    'inventory', case when v_inv then public.inventory_json(p_restaurant_id)
                      else null end,
    'accounting', case when not v_acct then null else jsonb_build_object(
      'sources', coalesce((
        select jsonb_agg(jsonb_build_object(
          'id', coalesce(s.client_ref, s.id::text), '_uuid', s.id,
          'name', s.name, 'type', s.source_type, 'active', s.is_active)
          order by s.created_at)
        from public.money_sources s where s.restaurant_id = p_restaurant_id),
        '[]'::jsonb),
      'records', public.records_json(p_restaurant_id),
      'trash', coalesce((
        select jsonb_agg(jsonb_build_object(
          'id', 'trash-' || coalesce(r.client_ref, r.id::text),
          'deletedAt', r.trashed_at::date,
          'record', public.record_json(r)) order by r.trashed_at desc)
        from public.accounting_records r
        where r.restaurant_id = p_restaurant_id and r.trashed_at is not null
          and (public.can_salary_details(p_restaurant_id) or r.record_type not in
               ('salary','advance','deduction','bonus','advanceRepayment'))
          and (v_costs or r.record_type <> 'supplierPayment')),
        '[]'::jsonb),
      'closings', coalesce((
        select jsonb_object_agg(c.closing_date::text, jsonb_build_object(
          'float', c.opening_float, 'counted', c.counted,
          'expected', c.expected, 'variance', c.variance,
          'status', c.status, 'locked', c.locked,
          'closedAt', c.closed_at, 'reopenLog', c.reopen_log))
        from public.day_closings c where c.restaurant_id = p_restaurant_id),
        '{}'::jsonb),
      'lockedThrough', v_settings.locked_through,
      'foodCostMethod', coalesce(v_settings.food_cost_method, 'recipe'),
      'acctCategories', coalesce(v_settings.acct_categories, '{}'::jsonb),
      'inventorySnapshots', case when not v_costs then '{}'::jsonb else coalesce((
        select jsonb_object_agg(to_char(s.month, 'YYYY-MM'),
          jsonb_build_object('opening', s.opening_value, 'closing', s.closing_value))
        from public.inventory_snapshots s
        where s.restaurant_id = p_restaurant_id), '{}'::jsonb) end,
      'summary', public.accounting_summary(p_restaurant_id, null, 0)
    ) end);
  return v_out;
end $$;

-- ------------------------------------------------------------ record writes
create or replace function public.check_record_permission(
  p_restaurant_id uuid, p_type text)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.can_view_accounting(p_restaurant_id) then
    raise exception 'accounting is not available for your role' using errcode = '42501';
  end if;
  if p_type in ('salary','advance','deduction','bonus','advanceRepayment')
     and not public.can_salary_details(p_restaurant_id) then
    raise exception 'named salary details need owner/HR permission or an owner grant'
      using errcode = '42501';
  end if;
  if p_type = 'supplierPayment'
     and not public.can_supplier_costs(p_restaurant_id) then
    raise exception 'supplier payments need supplier-cost permission'
      using errcode = '42501';
  end if;
end $$;
revoke all on function public.check_record_permission(uuid, text)
  from public, anon, authenticated;

create or replace function public.upsert_accounting_record(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_row public.accounting_records; v_type text := p_payload ->> 'type';
  v_date date := nullif(p_payload ->> 'date', '')::date;
  v_amount numeric := coalesce((p_payload ->> 'amount')::numeric, 0);
  v_source uuid; v_supplier uuid;
begin
  perform public.check_record_permission(p_restaurant_id, v_type);
  if v_type = 'advanceRepayment' then
    raise exception 'advance repayment is recorded from the advance itself'
      using errcode = 'P0001';
  end if;
  if v_date is null or v_amount = 0 then
    raise exception 'date and a non-zero amount are required' using errcode = 'P0001';
  end if;
  if coalesce((p_payload ->> 'vatAmount')::numeric, 0)
     + coalesce((p_payload ->> 'serviceAmount')::numeric, 0) > abs(v_amount)
     and v_type = 'revenue' then
    raise exception 'VAT + service cannot exceed the amount' using errcode = 'P0001';
  end if;
  v_row := public.record_by_ref(p_restaurant_id, p_payload ->> 'id');
  if v_row.id is not null then
    if v_row.purchase_id is not null then
      raise exception 'purchase record is locked; use a correction entry'
        using errcode = 'P0001';
    end if;
    perform public.check_record_permission(p_restaurant_id, v_row.record_type);
    perform public.require_locked_open(p_restaurant_id, v_row.record_date);
  end if;
  perform public.require_locked_open(p_restaurant_id, v_date);
  select id into v_source from public.money_sources
   where restaurant_id = p_restaurant_id
     and (client_ref = p_payload ->> 'sourceId'
          or id::text = p_payload ->> 'sourceId');
  if coalesce(p_payload ->> 'supplierId', '') <> '' then
    select id into v_supplier from public.suppliers
     where restaurant_id = p_restaurant_id
       and (client_ref = p_payload ->> 'supplierId'
            or id::text = p_payload ->> 'supplierId');
  end if;
  insert into public.accounting_records (restaurant_id, client_ref,
    record_type, record_date, title, category, source_id, amount, method,
    status, notes, supplier_id, employee_ref, employee_name, vat_amount,
    service_amount, input_vat_amount, channel, created_by)
  values (p_restaurant_id, nullif(p_payload ->> 'id', ''), v_type, v_date,
    trim(p_payload ->> 'title'), coalesce(p_payload ->> 'category', ''),
    v_source, v_amount, coalesce(nullif(p_payload ->> 'method', ''), 'bank'),
    coalesce(nullif(p_payload ->> 'status', ''), 'paid'),
    coalesce(p_payload ->> 'notes', ''), v_supplier,
    nullif(p_payload ->> 'employeeId', ''),
    nullif(p_payload ->> 'employeeName', ''),
    greatest(0, coalesce((p_payload ->> 'vatAmount')::numeric, 0)),
    greatest(0, coalesce((p_payload ->> 'serviceAmount')::numeric, 0)),
    coalesce((p_payload ->> 'inputVatAmount')::numeric, 0),
    nullif(p_payload ->> 'channel', ''), auth.uid())
  on conflict (restaurant_id, client_ref) where client_ref is not null
  do update set record_type = excluded.record_type,
    record_date = excluded.record_date, title = excluded.title,
    category = excluded.category, source_id = excluded.source_id,
    amount = excluded.amount, method = excluded.method,
    status = excluded.status, notes = excluded.notes,
    supplier_id = excluded.supplier_id, employee_ref = excluded.employee_ref,
    employee_name = coalesce(excluded.employee_name,
                             public.accounting_records.employee_name),
    vat_amount = excluded.vat_amount, service_amount = excluded.service_amount,
    input_vat_amount = excluded.input_vat_amount, channel = excluded.channel
  returning * into v_row;
  perform public.write_audit(p_restaurant_id, 'accounting.record_saved',
    'accounting_record', v_row.id::text,
    jsonb_build_object('type', v_type));
  return jsonb_build_object('id', coalesce(v_row.client_ref, v_row.id::text));
end $$;

-- QR order revenue: idempotent per order, gross cash with VAT/service split.
create or replace function public.upsert_order_accounting(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.accounting_records; v_date date;
begin
  if public.member_role(p_restaurant_id) not in ('owner','manager','cashier','accountant') then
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

create or replace function public.remove_order_accounting(
  p_restaurant_id uuid, p_order_ref text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if public.member_role(p_restaurant_id) not in ('owner','manager','cashier','accountant') then
    raise exception 'order accounting needs an operations role' using errcode = '42501';
  end if;
  delete from public.accounting_records
   where restaurant_id = p_restaurant_id and order_ref = p_order_ref
     and not public.is_locked_date(p_restaurant_id, record_date);
  return jsonb_build_object('removed', true);
end $$;

-- Correction entry for a locked (or any) record: new entry dated today,
-- original untouched, reason required. Amount is the signed correction in
-- the record's own direction, exactly as the approved UI computes it.
create or replace function public.correct_accounting_record(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_orig public.accounting_records; v_row public.accounting_records;
  v_amt numeric := coalesce((p_payload ->> 'amount')::numeric, 0);
  v_reason text := trim(coalesce(p_payload ->> 'reason', ''));
  v_sign numeric; v_delta numeric;
  v_date date := public.restaurant_today(p_restaurant_id);
begin
  v_orig := public.record_by_ref(p_restaurant_id, p_payload ->> 'recordId');
  if v_orig.id is null then raise exception 'record not found' using errcode = 'P0002'; end if;
  perform public.check_record_permission(p_restaurant_id, v_orig.record_type);
  if v_orig.purchase_id is not null then
    raise exception 'purchase record is locked; use the purchase correction'
      using errcode = 'P0001';
  end if;
  if v_amt = 0 or v_reason = '' then
    raise exception 'correction amount and reason are required' using errcode = 'P0001';
  end if;
  perform public.require_locked_open(p_restaurant_id, v_date);
  v_sign := case when v_orig.record_type = 'revenue' then 1 else -1 end;
  v_delta := v_sign * v_amt;
  insert into public.accounting_records (restaurant_id, client_ref,
    record_type, record_date, title, category, source_id, amount, method,
    status, notes, supplier_id, employee_ref, employee_name, channel,
    correction_of, created_by)
  values (p_restaurant_id, nullif(p_payload ->> 'id', ''),
    v_orig.record_type, v_date, 'Correction: ' || v_orig.title,
    v_orig.category, v_orig.source_id, abs(v_amt), v_orig.method,
    case when v_delta >= 0
         then case when v_orig.record_type = 'revenue' then 'paid' else 'pending' end
         else 'paid' end,
    'Correction of locked ' || v_orig.record_date || ' — ' || v_reason,
    v_orig.supplier_id, v_orig.employee_ref, v_orig.employee_name,
    v_orig.channel, v_orig.id, auth.uid())
  returning * into v_row;
  perform public.write_audit(p_restaurant_id, 'accounting.correction',
    'accounting_record', v_orig.id::text,
    jsonb_build_object('reason', v_reason));
  return jsonb_build_object('id', coalesce(v_row.client_ref, v_row.id::text));
end $$;

-- Trash / restore / permanent delete (locked and purchase records refuse).
create or replace function public.trash_accounting_record(
  p_restaurant_id uuid, p_ref text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.accounting_records;
begin
  v_row := public.record_by_ref(p_restaurant_id, p_ref);
  if v_row.id is null then return jsonb_build_object('trashed', false); end if;
  perform public.check_record_permission(p_restaurant_id, v_row.record_type);
  if v_row.purchase_id is not null then
    raise exception 'purchase record is locked; use a correction entry'
      using errcode = 'P0001';
  end if;
  perform public.require_locked_open(p_restaurant_id, v_row.record_date);
  update public.accounting_records set trashed_at = now(), trashed_by = auth.uid()
   where id = v_row.id;
  perform public.write_audit(p_restaurant_id, 'accounting.record_trashed',
    'accounting_record', v_row.id::text, '{}'::jsonb);
  return jsonb_build_object('trashed', true);
end $$;

create or replace function public.restore_accounting_record(
  p_restaurant_id uuid, p_ref text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.accounting_records;
begin
  v_row := public.record_by_ref(p_restaurant_id, p_ref);
  if v_row.id is null then return jsonb_build_object('restored', false); end if;
  perform public.check_record_permission(p_restaurant_id, v_row.record_type);
  perform public.require_locked_open(p_restaurant_id, v_row.record_date);
  update public.accounting_records set trashed_at = null, trashed_by = null
   where id = v_row.id;
  perform public.write_audit(p_restaurant_id, 'accounting.record_restored',
    'accounting_record', v_row.id::text, '{}'::jsonb);
  return jsonb_build_object('restored', true);
end $$;

create or replace function public.delete_trashed_record(
  p_restaurant_id uuid, p_ref text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.accounting_records;
begin
  if public.member_role(p_restaurant_id) not in ('owner','accountant') then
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

-- ------------------------------------------------------------ repayments
-- Advance repayment: new dated event; salary-deduction method also writes
-- the pending deduction, exactly as the approved UI does.
create or replace function public.repay_advance(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_adv public.accounting_records; v_row public.accounting_records;
  v_amount numeric; v_date date; v_method text; v_outstanding numeric;
begin
  if not public.can_salary_details(p_restaurant_id) then
    raise exception 'advance repayment by name needs owner/HR permission or an owner grant'
      using errcode = '42501';
  end if;
  v_adv := public.record_by_ref(p_restaurant_id, p_payload ->> 'recordId');
  if v_adv.id is null or v_adv.record_type <> 'advance' then
    raise exception 'advance not found' using errcode = 'P0002';
  end if;
  select coalesce(sum(amount), 0) into v_outstanding
    from public.accounting_records
   where restaurant_id = p_restaurant_id and trashed_at is null
     and employee_ref is not distinct from v_adv.employee_ref
     and record_type = 'advance';
  select v_outstanding - coalesce(sum(amount), 0) into v_outstanding
    from public.accounting_records
   where restaurant_id = p_restaurant_id and trashed_at is null
     and employee_ref is not distinct from v_adv.employee_ref
     and record_type = 'advanceRepayment';
  v_amount := least(greatest(0, v_outstanding), v_adv.amount,
    greatest(0, coalesce((p_payload ->> 'amount')::numeric, 0)));
  if v_amount <= 0 then
    raise exception 'nothing outstanding on this advance' using errcode = 'P0001';
  end if;
  v_date := coalesce(nullif(p_payload ->> 'date', '')::date,
                     public.restaurant_today(p_restaurant_id));
  perform public.require_locked_open(p_restaurant_id, v_date);
  v_method := coalesce(nullif(p_payload ->> 'method', ''), 'cash');
  insert into public.accounting_records (restaurant_id, client_ref,
    record_type, record_date, title, category, source_id, amount, method,
    status, employee_ref, employee_name, repayment_of, created_by)
  values (p_restaurant_id, nullif(p_payload ->> 'id', ''), 'advanceRepayment',
    v_date, 'Advance repayment — ' || coalesce(v_adv.employee_name, ''),
    'Advance repayment',
    public.default_source(p_restaurant_id,
      case when v_method = 'salary' then 'bank' else v_method end, 'revenue'),
    v_amount, v_method, 'paid', v_adv.employee_ref, v_adv.employee_name,
    v_adv.id, auth.uid())
  returning * into v_row;
  if v_method = 'salary' then
    insert into public.accounting_records (restaurant_id, record_type,
      record_date, title, category, source_id, amount, method, status,
      employee_ref, employee_name, repayment_of, created_by)
    values (p_restaurant_id, 'deduction', v_date,
      'Advance repayment deduction — ' || coalesce(v_adv.employee_name, ''),
      'Advance repayment',
      public.default_source(p_restaurant_id, 'bank', 'expense'),
      v_amount, 'bank', 'pending', v_adv.employee_ref, v_adv.employee_name,
      v_adv.id, auth.uid());
  end if;
  perform public.write_audit(p_restaurant_id, 'accounting.advance_repaid',
    'accounting_record', v_adv.id::text, '{}'::jsonb);
  return jsonb_build_object('id', coalesce(v_row.client_ref, v_row.id::text),
    'amount', v_amount);
end $$;

-- Supplier settlement: new dated payment event; pending record untouched.
create or replace function public.settle_supplier_record(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_orig public.accounting_records; v_row public.accounting_records;
  v_amount numeric; v_date date; v_owed numeric; v_method text;
begin
  if not public.can_supplier_costs(p_restaurant_id) then
    raise exception 'supplier payment needs supplier-cost permission'
      using errcode = '42501';
  end if;
  v_orig := public.record_by_ref(p_restaurant_id, p_payload ->> 'recordId');
  if v_orig.id is null or v_orig.record_type <> 'supplierPayment' then
    raise exception 'supplier record not found' using errcode = 'P0002';
  end if;
  select v_orig.amount - coalesce(sum(amount), 0) into v_owed
    from public.accounting_records
   where restaurant_id = p_restaurant_id and trashed_at is null
     and (settlement_of = v_orig.id or repayment_of = v_orig.id)
     and status = 'paid';
  v_amount := least(greatest(0, v_owed),
    greatest(0, coalesce((p_payload ->> 'amount')::numeric, 0)));
  if v_amount <= 0 then
    raise exception 'nothing owed on this record' using errcode = 'P0001';
  end if;
  v_date := coalesce(nullif(p_payload ->> 'date', '')::date,
                     public.restaurant_today(p_restaurant_id));
  perform public.require_locked_open(p_restaurant_id, v_date);
  v_method := coalesce(nullif(p_payload ->> 'method', ''), 'bank');
  insert into public.accounting_records (restaurant_id, client_ref,
    record_type, record_date, title, category, source_id, amount, method,
    status, supplier_id, purchase_id, settlement_of, created_by)
  values (p_restaurant_id, nullif(p_payload ->> 'id', ''), 'supplierPayment',
    v_date,
    'Supplier repayment — ' || coalesce(
      (select name from public.suppliers where id = v_orig.supplier_id), ''),
    'Supplier repayment',
    public.default_source(p_restaurant_id, v_method, 'expense'),
    v_amount, v_method, 'paid', v_orig.supplier_id, v_orig.purchase_id,
    v_orig.id, auth.uid())
  returning * into v_row;
  perform public.write_audit(p_restaurant_id, 'accounting.supplier_settled',
    'accounting_record', v_orig.id::text, '{}'::jsonb);
  return jsonb_build_object('id', coalesce(v_row.client_ref, v_row.id::text),
    'amount', v_amount);
end $$;

-- ------------------------------------------------------------ sources/settings
create or replace function public.upsert_money_source(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.money_sources;
begin
  if public.member_role(p_restaurant_id) not in ('owner','accountant','manager') then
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

create or replace function public.delete_money_source(
  p_restaurant_id uuid, p_ref text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.money_sources;
begin
  if public.member_role(p_restaurant_id) not in ('owner','accountant','manager') then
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

create or replace function public.save_ops_settings(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_snap jsonb; v_month text;
begin
  if not public.can_view_accounting(p_restaurant_id) then
    raise exception 'accounting is not available for your role' using errcode = '42501';
  end if;
  perform public.seed_accounting_defaults(p_restaurant_id);
  update public.ops_settings set
    food_cost_method = coalesce(nullif(p_payload ->> 'foodCostMethod', ''),
                                food_cost_method),
    acct_categories = coalesce(p_payload -> 'acctCategories', acct_categories)
   where restaurant_id = p_restaurant_id;
  -- Inventory value snapshots are supplier-cost territory.
  if p_payload ? 'inventorySnapshots'
     and public.can_supplier_costs(p_restaurant_id) then
    for v_month, v_snap in
      select key, value from jsonb_each(p_payload -> 'inventorySnapshots')
    loop
      insert into public.inventory_snapshots
        (restaurant_id, month, opening_value, closing_value)
      values (p_restaurant_id, (v_month || '-01')::date,
        greatest(0, coalesce((v_snap ->> 'opening')::numeric, 0)),
        greatest(0, coalesce((v_snap ->> 'closing')::numeric, 0)))
      on conflict (restaurant_id, month) do update
        set opening_value = excluded.opening_value,
            closing_value = excluded.closing_value;
    end loop;
  end if;
  return jsonb_build_object('saved', true);
end $$;

-- ------------------------------------------------------------ day closing
-- Expected cash = opening float + cash sales - cash paid out (approved
-- dashDay formula). Closing locks the day and everything through it.
create or replace function public.close_day(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_date date := nullif(p_payload ->> 'date', '')::date;
  v_float numeric := greatest(0, coalesce((p_payload ->> 'float')::numeric, 0));
  v_counted numeric := greatest(0, coalesce((p_payload ->> 'counted')::numeric, 0));
  v_cash_sales numeric; v_cash_out numeric; v_expected numeric;
  v_existing public.day_closings;
begin
  if not public.can_view_accounting(p_restaurant_id) then
    raise exception 'accounting is not available for your role' using errcode = '42501';
  end if;
  if v_date is null then raise exception 'closing date is required' using errcode = 'P0001'; end if;
  select * into v_existing from public.day_closings
   where restaurant_id = p_restaurant_id and closing_date = v_date;
  if found and v_existing.locked then
    raise exception 'day is closed and locked; reopen with a reason first'
      using errcode = 'P0001';
  end if;
  select
    coalesce(sum(case when record_type = 'revenue' and status = 'paid'
                       and method = 'cash' then amount else 0 end), 0),
    coalesce(sum(case
      when method = 'cash' and status = 'paid'
           and record_type in ('expense','supplierPayment','salary','bonus','withdrawal')
        then amount
      when method = 'cash' and record_type = 'advance' and status = 'outstanding'
        then amount else 0 end), 0)
  into v_cash_sales, v_cash_out
  from public.accounting_records
  where restaurant_id = p_restaurant_id and trashed_at is null
    and record_date = v_date;
  v_expected := round(v_float + v_cash_sales - v_cash_out, 2);
  insert into public.day_closings (restaurant_id, closing_date, opening_float,
    counted, expected, variance, status, locked, closed_by, closed_at)
  values (p_restaurant_id, v_date, v_float, v_counted, v_expected,
    round(v_counted - v_expected, 2),
    case when round(v_counted - v_expected, 2) = 0 then 'closed' else 'review' end,
    true, auth.uid(), now())
  on conflict (restaurant_id, closing_date) do update
    set opening_float = excluded.opening_float, counted = excluded.counted,
        expected = excluded.expected, variance = excluded.variance,
        status = excluded.status, locked = true,
        closed_by = auth.uid(), closed_at = now();
  perform public.seed_accounting_defaults(p_restaurant_id);
  update public.ops_settings
     set locked_through = greatest(coalesce(locked_through, v_date), v_date)
   where restaurant_id = p_restaurant_id;
  perform public.write_audit(p_restaurant_id, 'accounting.day_closed',
    'day_closing', v_date::text, '{}'::jsonb);
  return jsonb_build_object('date', v_date, 'float', v_float,
    'counted', v_counted, 'expected', v_expected,
    'variance', round(v_counted - v_expected, 2), 'locked', true);
end $$;

create or replace function public.reopen_day(
  p_restaurant_id uuid, p_date date, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.day_closings;
begin
  if public.member_role(p_restaurant_id) <> 'owner' then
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

-- ------------------------------------------- Phase 3 wrappers + accounting
-- Receiving now writes paid/pending supplier-payment records (input VAT
-- split across them) in the same transaction as stock + purchase.
create or replace function public.receive_purchase(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_purchase public.purchases; v_source uuid; v_category text;
  v_paid_vat numeric; v_pending_vat numeric; v_remaining numeric;
begin
  v_purchase := public.receive_purchase_internal(p_restaurant_id, p_payload);
  if exists (select 1 from public.accounting_records
              where purchase_id = v_purchase.id) then
    return jsonb_build_object(
      'id', coalesce(v_purchase.client_ref, v_purchase.id::text),
      'total', v_purchase.total, 'paid', v_purchase.paid_amount,
      'remaining', round(v_purchase.total - v_purchase.paid_amount, 2),
      'duplicate', true);
  end if;
  perform public.seed_accounting_defaults(p_restaurant_id);
  select id into v_source from public.money_sources
   where restaurant_id = p_restaurant_id
     and (client_ref = p_payload ->> 'sourceId'
          or id::text = p_payload ->> 'sourceId');
  v_source := coalesce(v_source, public.default_source(
    p_restaurant_id, v_purchase.method, 'expense'));
  select coalesce(cat.name, 'Stock purchase') into v_category
    from public.stock_items i
    left join public.stock_categories cat on cat.id = i.category_id
   where i.id = v_purchase.stock_item_id;
  v_remaining := round(v_purchase.total - v_purchase.paid_amount, 2);
  -- Input VAT split proportionally; the last record takes the remainder.
  if v_purchase.total > 0 then
    v_paid_vat := round(v_purchase.input_vat_amount
                        * v_purchase.paid_amount / v_purchase.total, 2);
  else v_paid_vat := 0; end if;
  v_pending_vat := round(v_purchase.input_vat_amount - v_paid_vat, 2);
  if v_purchase.paid_amount > 0 then
    insert into public.accounting_records (restaurant_id, record_type,
      record_date, title, category, source_id, amount, method, status,
      notes, supplier_id, purchase_id, input_vat_amount, created_by)
    values (p_restaurant_id, 'supplierPayment', v_purchase.purchase_date,
      'Stock purchase: ' || v_purchase.item_name || ' — ' || v_purchase.supplier_name,
      v_category, v_source, v_purchase.paid_amount, v_purchase.method, 'paid',
      v_purchase.notes, v_purchase.supplier_id, v_purchase.id,
      case when v_remaining > 0 then v_paid_vat
           else v_purchase.input_vat_amount end, auth.uid());
  end if;
  if v_remaining > 0 then
    insert into public.accounting_records (restaurant_id, record_type,
      record_date, title, category, source_id, amount, method, status,
      notes, supplier_id, purchase_id, input_vat_amount, created_by)
    values (p_restaurant_id, 'supplierPayment', v_purchase.purchase_date,
      'Stock purchase remaining: ' || v_purchase.item_name || ' — '
        || v_purchase.supplier_name,
      v_category, v_source, v_remaining, v_purchase.method, 'pending',
      v_purchase.notes, v_purchase.supplier_id, v_purchase.id,
      case when v_purchase.paid_amount > 0 then v_pending_vat
           else v_purchase.input_vat_amount end, auth.uid());
  end if;
  return jsonb_build_object(
    'id', coalesce(v_purchase.client_ref, v_purchase.id::text),
    'total', v_purchase.total, 'paid', v_purchase.paid_amount,
    'remaining', v_remaining);
end $$;

create or replace function public.correct_purchase(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_result jsonb; v_entry jsonb; v_source uuid; v_supplier_name text;
begin
  v_result := public.correct_purchase_internal(p_restaurant_id, p_payload);
  perform public.seed_accounting_defaults(p_restaurant_id);
  select source_id into v_source from public.accounting_records
   where purchase_id = (v_result ->> 'originalId')::uuid
   order by created_at limit 1;
  v_source := coalesce(v_source, public.default_source(
    p_restaurant_id, v_result ->> 'method', 'expense'));
  for v_entry in select * from jsonb_array_elements(v_result -> 'created')
  loop
    select name into v_supplier_name from public.suppliers
     where id = (v_entry ->> 'supplierId')::uuid;
    insert into public.accounting_records (restaurant_id, record_type,
      record_date, title, category, source_id, amount, method, status,
      notes, supplier_id, purchase_id, input_vat_amount, correction_of,
      created_by)
    values (p_restaurant_id, 'supplierPayment',
      (v_result ->> 'date')::date,
      'Correction: ' || (v_result ->> 'itemName') || ' — '
        || coalesce(v_supplier_name, ''),
      'Stock purchase', v_source, (v_entry ->> 'total')::numeric,
      v_result ->> 'method', 'pending',
      'Correction — ' || (v_result ->> 'reason'),
      (v_entry ->> 'supplierId')::uuid, (v_entry ->> 'id')::uuid,
      coalesce((v_entry ->> 'inputVat')::numeric, 0),
      (select id from public.accounting_records
        where purchase_id = (v_result ->> 'originalId')::uuid
        order by created_at limit 1),
      auth.uid());
  end loop;
  return v_result;
end $$;

create or replace function public.pay_purchase_remaining(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_result jsonb; v_pending uuid; v_source uuid;
begin
  v_result := public.pay_purchase_remaining_internal(p_restaurant_id, p_payload);
  perform public.seed_accounting_defaults(p_restaurant_id);
  select id into v_pending from public.accounting_records
   where purchase_id = (v_result ->> 'purchaseId')::uuid
     and record_type = 'supplierPayment' and status = 'pending'
   order by created_at limit 1;
  v_source := public.default_source(p_restaurant_id,
    v_result ->> 'method', 'expense');
  -- New dated repayment event; the pending record stays untouched.
  insert into public.accounting_records (restaurant_id, client_ref,
    record_type, record_date, title, category, source_id, amount, method,
    status, supplier_id, purchase_id, repayment_of, created_by)
  values (p_restaurant_id, nullif(p_payload ->> 'recordId', ''),
    'supplierPayment', (v_result ->> 'date')::date,
    'Stock remaining payment: ' || (v_result ->> 'itemName') || ' — '
      || (v_result ->> 'supplierName'),
    'Stock purchase', v_source, (v_result ->> 'amount')::numeric,
    v_result ->> 'method', 'paid', (v_result ->> 'supplierId')::uuid,
    (v_result ->> 'purchaseId')::uuid,
    v_pending, auth.uid());
  return v_result;
end $$;

-- Purchase notes follow onto linked accounting records (UI behaviour).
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
  update public.purchases set notes = coalesce(p_notes, notes),
    attachments = coalesce(p_attachments, attachments)
   where id = v_purchase.id;
  if p_notes is not null then
    update public.accounting_records set notes = p_notes
     where purchase_id = v_purchase.id and trashed_at is null;
  end if;
  perform public.write_audit(p_restaurant_id, 'purchase.notes_updated',
    'purchase', v_purchase.id::text, '{}'::jsonb);
  return jsonb_build_object('saved', true);
end $$;

-- Backfill accounting records for purchases received while only Phase 3
-- was applied (paid/pending split, no input VAT known beyond the field).
insert into public.accounting_records (restaurant_id, record_type,
  record_date, title, category, source_id, amount, method, status, notes,
  supplier_id, purchase_id, input_vat_amount, created_by)
select p.restaurant_id, 'supplierPayment', p.purchase_date,
  'Stock purchase: ' || p.item_name || ' — ' || p.supplier_name,
  'Stock purchase', public.default_source(p.restaurant_id, p.method, 'expense'),
  p.paid_amount, p.method, 'paid', p.notes, p.supplier_id, p.id,
  case when p.total - p.paid_amount > 0 and p.total > 0
       then round(p.input_vat_amount * p.paid_amount / p.total, 2)
       else p.input_vat_amount end, p.created_by
from public.purchases p
where p.paid_amount > 0 and not p.is_correction
  and not exists (select 1 from public.accounting_records r
                   where r.purchase_id = p.id);
insert into public.accounting_records (restaurant_id, record_type,
  record_date, title, category, source_id, amount, method, status, notes,
  supplier_id, purchase_id, input_vat_amount, created_by)
select p.restaurant_id, 'supplierPayment', p.purchase_date,
  'Stock purchase remaining: ' || p.item_name || ' — ' || p.supplier_name,
  'Stock purchase', public.default_source(p.restaurant_id, p.method, 'expense'),
  round(p.total - p.paid_amount, 2), p.method, 'pending', p.notes,
  p.supplier_id, p.id,
  case when p.paid_amount > 0 and p.total > 0
       then round(p.input_vat_amount
                  - round(p.input_vat_amount * p.paid_amount / p.total, 2), 2)
       else p.input_vat_amount end, p.created_by
from public.purchases p
where p.total - p.paid_amount > 0 and not p.is_correction
  and not exists (select 1 from public.accounting_records r
                   where r.purchase_id = p.id and r.status = 'pending');

revoke all on function public.accounting_summary(uuid, text, numeric),
  public.get_inventory_accounting(uuid),
  public.upsert_accounting_record(uuid, jsonb),
  public.upsert_order_accounting(uuid, jsonb),
  public.remove_order_accounting(uuid, text),
  public.correct_accounting_record(uuid, jsonb),
  public.trash_accounting_record(uuid, text),
  public.restore_accounting_record(uuid, text),
  public.delete_trashed_record(uuid, text),
  public.repay_advance(uuid, jsonb),
  public.settle_supplier_record(uuid, jsonb),
  public.upsert_money_source(uuid, jsonb),
  public.delete_money_source(uuid, text),
  public.save_ops_settings(uuid, jsonb),
  public.close_day(uuid, jsonb), public.reopen_day(uuid, date, text)
  from public, anon;
grant execute on function public.accounting_summary(uuid, text, numeric),
  public.get_inventory_accounting(uuid),
  public.upsert_accounting_record(uuid, jsonb),
  public.upsert_order_accounting(uuid, jsonb),
  public.remove_order_accounting(uuid, text),
  public.correct_accounting_record(uuid, jsonb),
  public.trash_accounting_record(uuid, text),
  public.restore_accounting_record(uuid, text),
  public.delete_trashed_record(uuid, text),
  public.repay_advance(uuid, jsonb),
  public.settle_supplier_record(uuid, jsonb),
  public.upsert_money_source(uuid, jsonb),
  public.delete_money_source(uuid, text),
  public.save_ops_settings(uuid, jsonb),
  public.close_day(uuid, jsonb), public.reopen_day(uuid, date, text)
  to authenticated;

commit;
