-- Phase 0-1 RLS verification. Run in the Supabase SQL editor (or psql as
-- postgres) AFTER the three migrations, with two real auth users:
--   :owner_id  — a confirmed user who will own the test restaurant
--   :other_id  — a confirmed user with no membership in it
-- Everything runs in one transaction and rolls back.
--
-- psql example:
--   psql "$DATABASE_URL" -v owner_id="'<uuid>'" -v other_id="'<uuid>'" \
--        -f supabase/tests/rls_phase0_1.sql
-- In the SQL editor, replace the two :'...' placeholders with literals.

begin;

-- Owner creates a restaurant through the onboarding RPC.
select set_config('request.jwt.claims',
  json_build_object('sub', :'owner_id', 'role', 'authenticated')::text, true);
set local role authenticated;

select (public.create_restaurant('RLS Test Kitchen', 'rls-test-kitchen')).id as restaurant_id \gset
select public.get_my_context() -> 'memberships' -> 0 ->> 'role' as my_role;  -- expect: owner

-- Owner can read own restaurant/membership; direct membership insert denied.
select count(*) as owner_sees_restaurant from public.restaurants where id = :'restaurant_id'; -- 1

-- Other user: no visibility, no writes, no invite creation.
select set_config('request.jwt.claims',
  json_build_object('sub', :'other_id', 'role', 'authenticated')::text, true);
select count(*) as other_sees_restaurant from public.restaurants where id = :'restaurant_id'; -- 0
select count(*) as other_sees_members from public.memberships where restaurant_id = :'restaurant_id'; -- 0
select count(*) as other_sees_invites from public.staff_invites where restaurant_id = :'restaurant_id'; -- 0
-- Expect an error (only the owner can invite staff):
-- select * from public.create_staff_invite(:'restaurant_id', 'x@example.com', 'manager');
-- Expect an error (permission denied / RLS):
-- insert into public.memberships (restaurant_id, user_id, role)
-- values (:'restaurant_id', :'other_id', 'owner');

-- Anon: nothing.
reset role;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
set local role anon;
select count(*) as anon_sees_restaurants from public.restaurants; -- 0 (or permission denied)

rollback;
