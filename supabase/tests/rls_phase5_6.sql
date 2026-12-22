-- Phase 5+6 verification: HR + Daily Post/AI/plans/profile/recipes.
-- Run AFTER 202612220005, 006, 007, 008 in that order, with five real
-- auth users:
--   :owner_id   — will own the test restaurant
--   :hr_id      — hr_manager member (salary + identity by role)
--   :manager_id — manager member (no HR files, no salary, alert count only)
--   :acct_id    — accountant member (labour totals only, alert count only)
--   :other_id   — no membership
-- One transaction, rolls back. In the SQL editor replace :'...' literals.
--
-- Expected highlights: manager/accountant get zero employee rows and no
-- salary/passport text anywhere; passport masked even for owner/HR until
-- reveal (logged); archive blocked by outstanding advance / unsettled
-- entitlements; plan change records amount 0 'recorded' (no payment);
-- AI video kind rejected, monthly limit enforced; guest menu contains
-- the Daily Post hero only after plan + publish; recipe ingredients
-- never in the guest payload; stock in a recipe cannot be archived.

begin;

select set_config('request.jwt.claims',
  json_build_object('sub', :'owner_id', 'role', 'authenticated')::text, true);
set local role authenticated;

select (public.create_restaurant('Phase56 Kitchen', 'phase56-kitchen')).id
  as restaurant_id \gset
select (now() at time zone 'Asia/Dubai')::date as today \gset

-- HR: employee with salary + passport; documents metadata (private path).
select public.upsert_employee(:'restaurant_id', jsonb_build_object(
  'id','emp-1','name','Sara Test','role','Cashier','phone','+971500000001',
  'joining',:'today','salary',5000,'salaryDay',1,'status','active',
  'passportNo','P1234567','passportExpiry','2028-01-01'));
select public.upsert_employee_document(:'restaurant_id', jsonb_build_object(
  'id','doc-1','employeeId','emp-1','type','passport',
  'name','passport.pdf','expiry','2028-01-01',
  'storagePath',:'restaurant_id' || '/emp-1/doc-1-passport.pdf'));
-- Cross-tenant document path is refused (expect error):
-- select public.upsert_employee_document(:'restaurant_id',
--   '{"id":"doc-x","employeeId":"emp-1","type":"passport","name":"x.pdf",
--     "storagePath":"00000000-0000-0000-0000-000000000000/x.pdf"}'::jsonb);
select public.upsert_employee_note(:'restaurant_id', jsonb_build_object(
  'id','note-1','employeeId','emp-1','type','commendation',
  'date',:'today','text','Great service'));

-- Owner payload: salary visible, passport MASKED (••••67), never full.
select public.get_hr(:'restaurant_id') -> 'employees' -> 0 ->> 'salary'
  as owner_sees_salary; -- 5000
select public.get_hr(:'restaurant_id') -> 'employees' -> 0 ->> 'passportNo'
  as owner_sees_passport_masked; -- ••••67
select public.get_hr(:'restaurant_id')::text like '%P1234567%'
  as full_passport_leaks_in_payload; -- false

-- Entitlements from accounting: pending salary 5000 + bonus 200
-- - deduction 100 - outstanding advance 300 = balance 4800.
select public.upsert_accounting_record(:'restaurant_id', jsonb_build_object(
  'id','sal-1','type','salary','date',:'today','title','Salary — Sara Test',
  'amount',5000,'method','bank','status','pending',
  'employeeId','emp-1','employeeName','Sara Test'));
select public.upsert_accounting_record(:'restaurant_id', jsonb_build_object(
  'id','bon-1','type','bonus','date',:'today','title','Bonus — Sara Test',
  'amount',200,'method','cash','status','pending',
  'employeeId','emp-1','employeeName','Sara Test'));
select public.upsert_accounting_record(:'restaurant_id', jsonb_build_object(
  'id','ded-1','type','deduction','date',:'today','title','Deduction — Sara Test',
  'amount',100,'method','cash','status','pending',
  'employeeId','emp-1','employeeName','Sara Test'));
select public.upsert_accounting_record(:'restaurant_id', jsonb_build_object(
  'id','adv-1','type','advance','date',:'today','title','Advance — Sara Test',
  'amount',300,'method','cash','status','outstanding',
  'employeeId','emp-1','employeeName','Sara Test'));
select public.get_hr(:'restaurant_id') -> 'employees' -> 0
         -> 'entitlements' ->> 'balance' as entitlement_balance; -- 4800

-- Archive blocked while the advance is outstanding (expect error):
-- select public.archive_employee(:'restaurant_id', 'emp-1', 'Left');

-- Reveal is the only full-number path, and it logs access.
select public.reveal_employee_identity(:'restaurant_id', 'emp-1')
  ->> 'passportNo' as revealed_passport; -- P1234567
select public.log_hr_access(:'restaurant_id', 'emp-1', 'employee file');

-- Members for role checks (test setup as table owner).
reset role;
insert into public.memberships (restaurant_id, user_id, role)
values (:'restaurant_id', :'hr_id', 'hr_manager'),
       (:'restaurant_id', :'manager_id', 'manager'),
       (:'restaurant_id', :'acct_id', 'accountant');
set local role authenticated;

-- HR manager: files + salary visible, passport still masked.
select set_config('request.jwt.claims',
  json_build_object('sub', :'hr_id', 'role', 'authenticated')::text, true);
select jsonb_array_length(public.get_hr(:'restaurant_id') -> 'employees')
  as hr_sees_employees; -- 1
select public.get_hr(:'restaurant_id')::text like '%P1234567%'
  as hr_payload_leaks_passport; -- false

-- Manager: no employee rows, no names/amounts, alert COUNT only.
select set_config('request.jwt.claims',
  json_build_object('sub', :'manager_id', 'role', 'authenticated')::text, true);
select jsonb_array_length(public.get_hr(:'restaurant_id') -> 'employees')
  as manager_sees_employees; -- 0
select public.get_hr(:'restaurant_id')::text like '%Sara%'
  as manager_sees_name; -- false
select public.get_hr(:'restaurant_id') ->> 'documentAlertCount'
  as manager_alert_count; -- 3 (idResidence/contract/certificate missing)
-- Expect errors for the manager:
-- select public.upsert_employee(:'restaurant_id', '{"name":"X"}'::jsonb);
-- select public.reveal_employee_identity(:'restaurant_id', 'emp-1');
-- select count(*) from public.employees; -- permission denied

-- Accountant: same HR redaction; labour totals stay in accounting.
select set_config('request.jwt.claims',
  json_build_object('sub', :'acct_id', 'role', 'authenticated')::text, true);
select jsonb_array_length(public.get_hr(:'restaurant_id') -> 'employees')
  as accountant_sees_employees; -- 0
select public.get_inventory_accounting(:'restaurant_id')::text
         like '%Sara%' as accountant_sees_salary_name; -- false

-- Owner again: plans (no payment), profile, daily post, AI, recipes.
select set_config('request.jwt.claims',
  json_build_object('sub', :'owner_id', 'role', 'authenticated')::text, true);
select public.get_workspace(:'restaurant_id') -> 'subscription'
  as default_subscription; -- emenu / monthly / active
-- Daily Post publish is refused on E-Menu (expect error after a dish
-- exists); switch to Growth first — recorded, amount 0, never 'paid'.
select public.set_subscription(:'restaurant_id',
  '{"planId":"growth","cycle":"monthly","cancelAtPeriodEnd":false}'::jsonb);
select public.get_workspace(:'restaurant_id') -> 'billingHistory' -> 0
  as billing_event; -- amount 0, status recorded, "no payment taken"

select public.save_profile(:'restaurant_id', jsonb_build_object(
  'nameEn','Phase56 Kitchen','nameAr','مطبخ الاختبار','slug','phase56-kitchen',
  'tagline',jsonb_build_object('en','Fresh daily','ar','طازج يوميًا'),
  'phone','+971500000002','whatsapp','+971500000002',
  'publicVisible',true,'opening','11:00','closing','23:30'));

-- Menu + stock + recipe ingredient in one atomic sync.
select public.get_inventory_accounting(:'restaurant_id')
  -> 'inventory' -> 'stockCategories' -> 0 ->> 'id' as first_category;
select public.upsert_supplier(:'restaurant_id', jsonb_build_object(
  'id','sup-1','name','Fresh Co.','type','supplier','opening',0));
select public.upsert_stock_item(:'restaurant_id', jsonb_build_object(
  'id','stk-1','name','Chicken','unit','kg','threshold',2,
  'categoryId','scat-food','supplierId','sup-1'));
select public.sync_menu(:'restaurant_id', jsonb_build_object(
  'settings', jsonb_build_object('currency','AED'),
  'categories', jsonb_build_array(jsonb_build_object(
    'name_en','Mains','name_ar','رئيسي','is_active',true)),
  'items', jsonb_build_array(jsonb_build_object(
    'category_index',0,'name_en','Grilled Chicken','name_ar','دجاج مشوي',
    'price',40,'is_available',true,
    'recipe_ingredients', jsonb_build_array(jsonb_build_object(
      'stockId','stk-1','qty',0.25))))))
  -> 'items' -> 0 -> 'recipe_ingredients' as recipe_saved;
-- [{stockId: stk-1, qty: 0.25}]
select public.get_menu_orders(:'restaurant_id') -> 'menu' -> 'items' -> 0
         -> 'recipe_ingredients' as owner_menu_recipe;

-- Stock in a recipe cannot be archived (qty is 0, recipe blocks):
-- select public.archive_stock_item(:'restaurant_id', 'stk-1', 'Discontinued');

-- Daily Post hero: publish, then the guest payload carries it and the
-- recipe never reaches guests.
select (public.get_menu_orders(:'restaurant_id') -> 'menu' -> 'items' -> 0
          ->> 'id') as item_id \gset
select public.save_daily_post(:'restaurant_id', jsonb_build_object(
  'dailyPost', jsonb_build_object(
    'itemId',:'item_id','headline','popular',
    'caption',jsonb_build_object('en','Guest favourite today',
                                 'ar','المفضل لدى الضيوف اليوم'),
    'image','','date',:'today','published',true),
  'posts','[]'::jsonb));
reset role;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
set local role anon;
select public.get_public_menu('phase56-kitchen') -> 'daily_post'
  as guest_daily_post; -- hero object with item_id/headline/captions
select public.get_public_menu('phase56-kitchen')::text like '%recipe_ingredients%'
  as guest_sees_recipe_key; -- true as empty array only
select public.get_public_menu('phase56-kitchen') -> 'menu' -> 'items' -> 0
         -> 'recipe_ingredients' as guest_recipe; -- []
-- Expect error for anon:
-- select public.get_hr(:'restaurant_id');
-- select public.get_workspace(:'restaurant_id');

-- AI metering: assistant 1 + image 5 = 6; video kind rejected; limit hit.
reset role;
set local role authenticated;
select set_config('request.jwt.claims',
  json_build_object('sub', :'owner_id', 'role', 'authenticated')::text, true);
select public.record_ai_usage(:'restaurant_id', 'assistant', 1) as ai_after_1;
select public.record_ai_usage(:'restaurant_id', 'image', 5) as ai_after_6;
-- select public.record_ai_usage(:'restaurant_id', 'video', 5); -- error
select public.save_ai_settings(:'restaurant_id', jsonb_build_object(
  'assistantEnabled',true,'imageStudioEnabled',true,'monthlyLimit',6));
-- select public.record_ai_usage(:'restaurant_id', 'assistant', 1); -- limit
select public.save_ai_library(:'restaurant_id', jsonb_build_object(
  'prompts', jsonb_build_array(jsonb_build_object(
    'id','pr-1','name',jsonb_build_object('en','Hero','ar','رئيسي'),
    'prompt',jsonb_build_object('en','Grilled chicken hero','ar','دجاج مشوي'),
    'style',jsonb_build_object('en','Photorealistic','ar','واقعي'),
    'size','4:5')),
  'art','[]'::jsonb));
select public.save_restaurant_settings(:'restaurant_id', jsonb_build_object(
  'branding', jsonb_build_object('brandName','Phase56 Kitchen'),
  'cms','[]'::jsonb,'portfolio','[]'::jsonb,'docs','[]'::jsonb,
  'supportRequests','[]'::jsonb));

-- Manager workspace: no billing history, no settings sections, no audit.
select set_config('request.jwt.claims',
  json_build_object('sub', :'manager_id', 'role', 'authenticated')::text, true);
select jsonb_array_length(
  public.get_workspace(:'restaurant_id') -> 'billingHistory')
  as manager_billing_rows; -- 0
select public.get_workspace(:'restaurant_id') -> 'settings' -> 'docs'
  as manager_docs; -- []
-- Expect errors for the manager:
-- select public.set_subscription(:'restaurant_id', '{"planId":"pro"}'::jsonb);
-- select public.save_profile(:'restaurant_id', '{"nameEn":"X","slug":"phase56-kitchen"}'::jsonb);

-- Other user: nothing.
select set_config('request.jwt.claims',
  json_build_object('sub', :'other_id', 'role', 'authenticated')::text, true);
select count(*) as other_sees_subscription from public.subscriptions
 where restaurant_id = :'restaurant_id'; -- 0
-- Expect errors:
-- select public.get_workspace(:'restaurant_id');
-- select public.get_hr(:'restaurant_id');

rollback;
