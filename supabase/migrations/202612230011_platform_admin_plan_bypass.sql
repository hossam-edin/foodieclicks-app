-- Foodieclicks migration 011: platform-admin testing bypass, scoped.
-- A platform admin gets every plan feature ONLY in a restaurant they are
-- themselves an active member of (their own test restaurant). Customer
-- restaurants stay plan-gated for everyone, admin included: plan_allows
-- is also called for guest Daily Post visibility (auth.uid() is null
-- there, so is_platform_admin() is false) and for members of customer
-- restaurants (admin is not a member, so no bypass).

create or replace function public.plan_allows(
  p_restaurant_id uuid, p_feature text)
returns boolean language sql stable security definer set search_path = '' as $$
  select (public.is_platform_admin() and public.is_member(p_restaurant_id))
      or coalesce((public.plan_features(coalesce(
           (select plan_id from public.subscriptions
             where restaurant_id = p_restaurant_id), 'emenu'))
           ->> p_feature)::boolean, false)
$$;

-- Granting platform admin stays a direct-database action by design
-- (platform_admins has no client policies). Run once in the Supabase
-- SQL editor, replacing the email with the admin account's email,
-- AFTER that account has signed up and confirmed its email:
--
--   insert into public.platform_admins (user_id)
--   select id from auth.users
--    where lower(email) = lower('ADMIN_EMAIL_HERE')
--   on conflict (user_id) do nothing;
--
-- Verify:
--   select u.email, pa.created_at
--     from public.platform_admins pa
--     join auth.users u on u.id = pa.user_id;
