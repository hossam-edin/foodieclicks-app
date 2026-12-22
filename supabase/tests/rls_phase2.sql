-- Phase 2 RLS/RPC verification. Run AFTER 202612220004, with two real
-- auth users (same placeholders as rls_phase0_1.sql):
--   :owner_id — confirmed user, will own the test restaurant
--   :other_id — confirmed user with no membership in it
-- One transaction, rolls back. In the SQL editor replace :'...' literals.
--
-- Expected: owner syncs a menu, publishes, guest (anon) reads the public
-- menu and places a server-priced order (55 + 3 option = 58 total at 5%
-- VAT-inclusive); other user and anon see zero table rows; unpublished
-- menu is invisible to anon.

begin;

select set_config('request.jwt.claims',
  json_build_object('sub', :'owner_id', 'role', 'authenticated')::text, true);
set local role authenticated;

select (public.create_restaurant('Phase2 Kitchen', 'phase2-kitchen')).id
  as restaurant_id \gset

-- Owner syncs one category + dish + option (new rows, category_index).
select public.sync_menu(:'restaurant_id', jsonb_build_object(
  'settings', jsonb_build_object('currency','AED','vat_rate',5,
    'vat_inclusive',true,'service_rate',0,'ordering_enabled',true,
    'table_ordering',true,'pickup_pay_first',false),
  'categories', jsonb_build_array(jsonb_build_object(
    'name_en','Mains','name_ar','الرئيسية','is_active',true,'sort_order',0)),
  'items', jsonb_build_array(jsonb_build_object(
    'category_index',0,'name_en','Grilled fish','name_ar','سمك مشوي',
    'price',55,'is_available',true,
    'options', jsonb_build_array(jsonb_build_object(
      'name_en','Extra sauce','name_ar','صلصة إضافية','price_delta',3))))
)) -> 'items' -> 0 ->> 'id' as item_id \gset

-- Unpublished: public menu must be null even for the owner slug.
select public.get_public_menu('phase2-kitchen') is null as unpublished_hidden; -- t

update public.restaurants set is_published = true where id = :'restaurant_id';
select public.get_public_menu('phase2-kitchen') -> 'restaurant' ->> 'slug'
  as public_slug; -- phase2-kitchen

-- Other user: no table visibility, cannot sync or read workspace.
select set_config('request.jwt.claims',
  json_build_object('sub', :'other_id', 'role', 'authenticated')::text, true);
select count(*) as other_sees_items from public.menu_items
 where restaurant_id = :'restaurant_id'; -- 0
select count(*) as other_sees_orders from public.orders
 where restaurant_id = :'restaurant_id'; -- 0
-- Expect errors:
-- select public.get_menu_orders(:'restaurant_id');
-- select public.sync_menu(:'restaurant_id', '{"categories":[],"items":[]}'::jsonb);

-- Anon guest: no tables, public menu + server-priced order only.
reset role;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
set local role anon;
select count(*) as anon_sees_items from public.menu_items; -- 0 / denied
select public.place_guest_order(
  'phase2-kitchen',
  jsonb_build_array(jsonb_build_object(
    'item_id', :'item_id', 'qty', 1,
    'options', jsonb_build_array(jsonb_build_object('name_en','Extra sauce')))),
  'dine_in', 4, 'Guest', null,
  '99999999-9999-4999-8999-999999999999'::uuid
) as guest_order; -- order_number 1, total 58.00 (client price never sent)
-- Idempotent retry: same key returns duplicate=true, same order_number.
select public.place_guest_order(
  'phase2-kitchen',
  jsonb_build_array(jsonb_build_object('item_id', :'item_id', 'qty', 1)),
  'dine_in', 4, 'Guest', null,
  '99999999-9999-4999-8999-999999999999'::uuid
) ->> 'duplicate' as retry_is_duplicate; -- true

rollback;
