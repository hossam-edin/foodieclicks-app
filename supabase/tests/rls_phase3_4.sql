-- Phase 3+4 verification: inventory + accounting.
-- Run AFTER 202612220005 and 202612220006, with four real auth users:
--   :owner_id   — will own the test restaurant
--   :manager_id — manager member (quantities/alerts, no supplierCosts,
--                 no salaryDetails)
--   :acct_id    — accountant member (supplierCosts by role, labour totals
--                 only, no salaryDetails)
--   :other_id   — no membership
-- One transaction, rolls back. In the SQL editor replace :'...' literals.
--
-- Expected highlights: receiving-only stock-in with weighted cost and
-- input VAT split; >10% adjustment waits for owner approval; manager and
-- accountant payloads contain no named salary and (manager) no costs;
-- two numbers cash closing first; locked day refuses edits, correction
-- is a new dated entry; archive blocked with a balance.

begin;

select set_config('request.jwt.claims',
  json_build_object('sub', :'owner_id', 'role', 'authenticated')::text, true);
set local role authenticated;

select (public.create_restaurant('Phase34 Kitchen', 'phase34-kitchen')).id
  as restaurant_id \gset
select (now() at time zone 'Asia/Dubai')::date as today \gset
select ((now() at time zone 'Asia/Dubai')::date - 1) as yesterday \gset
select to_char((now() at time zone 'Asia/Dubai')::date, 'YYYY-MM') as month \gset

-- Seed defaults + supplier + stock item (starts at zero qty/cost).
select public.get_inventory_accounting(:'restaurant_id')
  -> 'inventory' -> 'stockCategories' -> 0 ->> 'id' as first_category;
select public.upsert_supplier(:'restaurant_id', jsonb_build_object(
  'id','sup-1','name','Fresh Poultry Co.','category','Food',
  'type','supplier','opening',1000));
select public.upsert_stock_item(:'restaurant_id', jsonb_build_object(
  'id','stk-1','name','Chicken','unit','kg','threshold',2,
  'categoryId','scat-food','supplierId','sup-1','qty',999,'cost',999));
-- qty/cost in the payload are ignored: still 0 / 0.
select public.get_inventory(:'restaurant_id') -> 'stock' -> 0 ->> 'qty'
  as item_qty_before_receiving; -- 0

-- Receiving only: 10 kg x 20 = 200, paid 120, remaining 80, input VAT 10.
select public.receive_purchase(:'restaurant_id', jsonb_build_object(
  'id','pur-1','stockId','stk-1','supplierId','sup-1','qty',10,
  'unitCost',20,'paid',120,'inputVatAmount',10,'method','bank',
  'sourceType','supplier','date',:'today','sourceId','src-bank'));
select public.get_inventory(:'restaurant_id') -> 'stock' -> 0 as stock_after;
-- qty 10, cost 20; purchases[0] total 200 paid 120 remaining 80

-- Accounting: revenue 1050 (VAT 50), expense 100 (input VAT 5),
-- named salary 500 pending.
select public.upsert_accounting_record(:'restaurant_id', jsonb_build_object(
  'id','rec-rev','type','revenue','date',:'today','title','Cash sales',
  'category','Dine-in','sourceId','src-cash','amount',1050,'method','cash',
  'status','paid','vatAmount',50,'channel','manual'));
select public.upsert_accounting_record(:'restaurant_id', jsonb_build_object(
  'id','rec-exp','type','expense','date',:'today','title','Gas refill',
  'category','Utilities','sourceId','src-bank','amount',100,'method','bank',
  'status','paid','inputVatAmount',5));
select public.upsert_accounting_record(:'restaurant_id', jsonb_build_object(
  'id','rec-sal','type','salary','date',:'today','title','Salary — Sara',
  'category','Salary','sourceId','src-bank','amount',500,'method','bank',
  'status','pending','employeeId','emp-1','employeeName','Sara'));

-- Two numbers: cash closing 1050 - (120 + 100) = 830 first;
-- operating profit 1000 - 100 - 0 food - 500 labour = 400;
-- VAT liability 50 - (5 + 10) = 35.
select public.accounting_summary(:'restaurant_id', :'month', 0) as summary_1;

-- Recipe consumption 2 kg at avg cost 20: qty 8, food 40, profit 360.
select public.record_consumption(:'restaurant_id', jsonb_build_object(
  'id','mv-out-1','stockId','stk-1','qty',2,'reason','Recipe deduction #1',
  'orderId','1','kind','deduction'));
select public.accounting_summary(:'restaurant_id', :'month', 0)
  ->> 'operatingProfit' as profit_after_consumption; -- 360

-- Add manager + accountant memberships (test setup as table owner).
reset role;
insert into public.memberships (restaurant_id, user_id, role)
values (:'restaurant_id', :'manager_id', 'manager'),
       (:'restaurant_id', :'acct_id', 'accountant');
set local role authenticated;

-- Manager: adjustment +5 kg (value 100 > 10% of 160) waits for owner.
select set_config('request.jwt.claims',
  json_build_object('sub', :'manager_id', 'role', 'authenticated')::text, true);
select public.adjust_stock(:'restaurant_id', jsonb_build_object(
  'id','mv-adj-1','stockId','stk-1','qty',5,'reasonKey','count',
  'reason','Stock count')) as manager_adjustment; -- pending true
select public.get_inventory(:'restaurant_id') -> 'stock' -> 0 ->> 'qty'
  as qty_while_pending; -- 8 (unchanged)
-- Manager payload: no costs, no purchases, no named salary, totals stay.
select public.get_inventory_accounting(:'restaurant_id')::text
  like '%Sara%' as manager_sees_salary_name; -- false
select public.get_inventory_accounting(:'restaurant_id')
  -> 'inventory' -> 'stock' -> 0 ->> 'cost' as manager_sees_cost; -- null
select jsonb_array_length(public.get_inventory_accounting(:'restaurant_id')
  -> 'inventory' -> 'purchases') as manager_sees_purchases; -- 0
select public.get_inventory_accounting(:'restaurant_id')::text
  like '%agg-staff-%' as manager_sees_labour_total; -- true
select public.get_inventory_accounting(:'restaurant_id')::text
  like '%agg-supplier-%' as manager_sees_supplier_total; -- true
-- Expect errors for the manager:
-- select public.receive_purchase(:'restaurant_id', '{"stockId":"stk-1","supplierId":"sup-1","qty":1,"unitCost":1}'::jsonb);
-- select public.upsert_accounting_record(:'restaurant_id', '{"type":"salary","date":"2026-01-01","title":"x","amount":1}'::jsonb);
-- select public.decide_adjustment(:'restaurant_id', 'mv-adj-1', true);

-- Accountant: costs visible, named salary still collapsed.
select set_config('request.jwt.claims',
  json_build_object('sub', :'acct_id', 'role', 'authenticated')::text, true);
select public.get_inventory(:'restaurant_id') -> 'stock' -> 0 ->> 'cost'
  as accountant_sees_cost; -- 20
select public.get_inventory_accounting(:'restaurant_id')::text
  like '%Sara%' as accountant_sees_salary_name; -- false

-- Owner approves the adjustment: qty 8 + 5 = 13.
select set_config('request.jwt.claims',
  json_build_object('sub', :'owner_id', 'role', 'authenticated')::text, true);
select public.decide_adjustment(:'restaurant_id', 'mv-adj-1', true);
select public.get_inventory(:'restaurant_id') -> 'stock' -> 0 ->> 'qty'
  as qty_after_approval; -- 13

-- Purchase correction: target 12 kg x 20 (was 10 x 20): delta +2 / +40,
-- original marked corrected, new pending record, qty 15.
select public.correct_purchase(:'restaurant_id', jsonb_build_object(
  'purchaseId','pur-1','qty',12,'unitCost',20,'supplierId','sup-1',
  'reason','Invoice quantity was 12','inputVatDelta',2));
select public.get_inventory(:'restaurant_id') -> 'stock' -> 0 ->> 'qty'
  as qty_after_correction; -- 15

-- Pay remaining 80: new dated repayment event, pending record untouched.
select public.pay_purchase_remaining(:'restaurant_id', jsonb_build_object(
  'purchaseId','pur-1','amount',80,'method','bank','date',:'today',
  'recordId','rec-pay-1'));
select public.get_inventory(:'restaurant_id') -> 'purchases' as purchases_now;

-- Archive blocked while qty is 15 (expect error):
-- select public.archive_stock_item(:'restaurant_id', 'stk-1', 'Discontinued');
select public.adjust_stock(:'restaurant_id', jsonb_build_object(
  'id','mv-adj-2','stockId','stk-1','qty',-15,'reasonKey','entryCorrection',
  'reason','Entry correction — test reset'));
select public.archive_stock_item(:'restaurant_id', 'stk-1', 'Discontinued');
select public.restore_stock_item(:'restaurant_id', 'stk-1');

-- Close yesterday: locks through yesterday. A record dated yesterday is
-- refused (expect error); a correction dated today is the way in.
select public.close_day(:'restaurant_id', jsonb_build_object(
  'date',:'yesterday','float',0,'counted',0));
-- select public.upsert_accounting_record(:'restaurant_id', jsonb_build_object(
--   'id','rec-locked','type','expense','date',:'yesterday','title','Late',
--   'amount',10,'method','cash','status','paid','sourceId','src-cash'));
select public.correct_accounting_record(:'restaurant_id', jsonb_build_object(
  'id','rec-corr-1','recordId','rec-rev','amount',50,
  'reason','Cash sales under-recorded'));
select public.reopen_day(:'restaurant_id', :'yesterday'::date,
  'Test reopen with reason');

-- Other user + anon: nothing.
select set_config('request.jwt.claims',
  json_build_object('sub', :'other_id', 'role', 'authenticated')::text, true);
select count(*) as other_sees_stock from public.stock_items
 where restaurant_id = :'restaurant_id'; -- 0
-- Expect errors:
-- select public.get_inventory_accounting(:'restaurant_id');
-- select count(*) from public.accounting_records;
-- select count(*) from public.purchases;
reset role;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
set local role anon;
-- select count(*) as anon_sees_stock from public.stock_items; -- permission denied

rollback;
