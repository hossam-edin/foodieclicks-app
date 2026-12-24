-- Foodieclicks accounting accuracy phase 1 (2026-12-24 reviewer plan).
-- Manual revenue must declare VAT treatment. Legacy revenue with no VAT
-- value is treated as VAT-inclusive at the restaurant default rate.
-- Food-cost summary reports dishes without recipes; low stock and sold-out
-- dishes are separate counts. Consumption already snapshots
-- unit_cost_at_time (record_consumption) and summary already sums it.

begin;

alter table public.accounting_records
  add column if not exists vat_treatment text
  check (vat_treatment is null or vat_treatment in ('inclusive','exempt','zero'));

update public.accounting_records r
   set vat_treatment = 'inclusive',
       vat_amount = round((r.amount - r.service_amount)
         * coalesce(ms.vat_rate, 5) / (100 + coalesce(ms.vat_rate, 5)), 2)
  from public.menu_settings ms
 where ms.restaurant_id = r.restaurant_id
   and r.record_type = 'revenue' and r.vat_treatment is null
   and r.vat_amount = 0 and r.order_ref is null;
update public.accounting_records
   set vat_treatment = 'inclusive',
       vat_amount = round((amount - service_amount) * 5 / 105, 2)
 where record_type = 'revenue' and vat_treatment is null
   and vat_amount = 0 and order_ref is null;
update public.accounting_records
   set vat_treatment = 'inclusive'
 where record_type = 'revenue' and vat_treatment is null and vat_amount > 0;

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
    'vatAmount', r.vat_amount, 'vatTreatment', r.vat_treatment, 'serviceAmount', r.service_amount,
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

create or replace function public.accounting_summary(
  p_restaurant_id uuid, p_month text default null, p_float numeric default 0)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_from date; v_to date; v_method text;
  v_in numeric; v_out numeric; v_net_sales numeric; v_expenses numeric;
  v_food numeric; v_labour numeric; v_vat_out numeric; v_vat_in numeric;
  v_service numeric; v_opening numeric; v_closing numeric; v_purchases numeric;
  v_vat_rate numeric; v_no_recipe integer; v_low_stock integer; v_sold_out integer;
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
  select coalesce(vat_rate, 5) into v_vat_rate
    from public.menu_settings where restaurant_id = p_restaurant_id;
  v_vat_rate := coalesce(v_vat_rate, 5);
  select count(*) into v_no_recipe from public.menu_items mi
   where mi.restaurant_id = p_restaurant_id
     and not exists (select 1 from public.recipe_ingredients ri
                      where ri.menu_item_id = mi.id);
  select count(*) into v_low_stock from public.stock_items
   where restaurant_id = p_restaurant_id and archived_at is null
     and qty <= threshold;
  select count(*) into v_sold_out from public.menu_items
   where restaurant_id = p_restaurant_id and not is_available;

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
                      then amount - (case when vat_treatment in ('exempt','zero') then 0 when vat_amount > 0 then vat_amount else round((amount-service_amount)*v_vat_rate/(100+v_vat_rate),2) end) - service_amount else 0 end), 0),
    coalesce(sum(case when record_type = 'expense' then amount else 0 end), 0),
    coalesce(sum(case when record_type in ('salary','bonus') then amount
                      when record_type = 'deduction' then -amount else 0 end), 0),
    coalesce(sum(case when record_type = 'revenue' then (case when vat_treatment in ('exempt','zero') then 0 when vat_amount > 0 then vat_amount else round((amount-service_amount)*v_vat_rate/(100+v_vat_rate),2) end) else 0 end), 0),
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
    'service', round(v_service, 2),
    'foodCostComplete', v_no_recipe = 0,
    'dishesWithoutRecipe', v_no_recipe,
    'lowStockCount', v_low_stock,
    'soldOutCount', v_sold_out);
end $$;

create or replace function public.upsert_accounting_record(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_row public.accounting_records; v_type text := p_payload ->> 'type';
  v_date date := nullif(p_payload ->> 'date', '')::date;
  v_amount numeric := coalesce((p_payload ->> 'amount')::numeric, 0);
  v_source uuid; v_supplier uuid; v_treatment text := nullif(p_payload ->> 'vatTreatment',''); v_vat numeric; v_rate numeric;
begin
  perform public.check_record_permission(p_restaurant_id, v_type);
  if v_type = 'advanceRepayment' then
    raise exception 'advance repayment is recorded from the advance itself'
      using errcode = 'P0001';
  end if;
  if v_date is null or v_amount = 0 then
    raise exception 'date and a non-zero amount are required' using errcode = 'P0001';
  end if;
  if v_type = 'revenue' and v_treatment is null then
    raise exception 'choose VAT treatment: inclusive, exempt or zero' using errcode = 'P0001';
  end if;
  if v_treatment is not null and v_treatment not in ('inclusive','exempt','zero') then
    raise exception 'invalid VAT treatment' using errcode = 'P0001';
  end if;
  select coalesce(vat_rate,5) into v_rate from public.menu_settings where restaurant_id=p_restaurant_id;
  v_rate := coalesce(v_rate,5);
  v_vat := case when v_type <> 'revenue' or v_treatment in ('exempt','zero') then 0
    when coalesce((p_payload ->> 'vatAmount')::numeric,0) > 0 then (p_payload ->> 'vatAmount')::numeric
    else round((abs(v_amount)-coalesce((p_payload ->> 'serviceAmount')::numeric,0))*v_rate/(100+v_rate),2) end;
  if v_vat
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
    service_amount, input_vat_amount, channel, vat_treatment, created_by)
  values (p_restaurant_id, nullif(p_payload ->> 'id', ''), v_type, v_date,
    trim(p_payload ->> 'title'), coalesce(p_payload ->> 'category', ''),
    v_source, v_amount, coalesce(nullif(p_payload ->> 'method', ''), 'bank'),
    coalesce(nullif(p_payload ->> 'status', ''), 'paid'),
    coalesce(p_payload ->> 'notes', ''), v_supplier,
    nullif(p_payload ->> 'employeeId', ''),
    nullif(p_payload ->> 'employeeName', ''),
    greatest(0, v_vat),
    greatest(0, coalesce((p_payload ->> 'serviceAmount')::numeric, 0)),
    coalesce((p_payload ->> 'inputVatAmount')::numeric, 0),
    nullif(p_payload ->> 'channel', ''), v_treatment, auth.uid())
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
    input_vat_amount = excluded.input_vat_amount, channel = excluded.channel,
    vat_treatment = excluded.vat_treatment
  returning * into v_row;
  perform public.write_audit(p_restaurant_id, 'accounting.record_saved',
    'accounting_record', v_row.id::text,
    jsonb_build_object('type', v_type));
  return jsonb_build_object('id', coalesce(v_row.client_ref, v_row.id::text));
end $$;

commit;
