-- Foodieclicks Phase 0: identity, tenancy, roles/grants, audit foundation.
-- Project: tipjdwrkxhmbydqtpyeu (Frankfurt, Free). Apply with Supabase CLI
-- `supabase db push` after linking, or paste into the SQL editor once.
-- Security model: RLS deny-by-default on every table. The publishable/anon
-- key is safe in the client ONLY because these policies enforce access.
-- The service_role/secret key must never be in the repo or client.

begin;

create extension if not exists pgcrypto with schema extensions;

-- ---------------------------------------------------------------- enums
do $$ begin
  create type public.app_role as enum (
    'owner','hr_manager','accountant','manager','stock_manager','cashier','viewer'
  );
exception when duplicate_object then null; end $$;

do $$ begin
  create type public.membership_status as enum ('active','suspended');
exception when duplicate_object then null; end $$;

-- Grants are owner-grantable per user (permissions-matrix.md). Stored as a
-- validated text[] on the membership; every change is audit-logged by RPC.
--   salaryDetails | identityDetails | supplierCosts

-- ---------------------------------------------------------------- tables
create table if not exists public.profiles (
  id           uuid primary key references auth.users(id) on delete cascade,
  display_name text not null default '' check (char_length(display_name) <= 120),
  phone        text check (phone is null or char_length(phone) <= 32),
  locale       text not null default 'en' check (locale in ('en','ar')),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

create table if not exists public.restaurants (
  id            uuid primary key default gen_random_uuid(),
  slug          text not null unique
                check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' and char_length(slug) between 3 and 63),
  name          text not null check (char_length(trim(name)) between 1 and 160),
  name_ar       text check (name_ar is null or char_length(name_ar) <= 160),
  slogan        text check (slogan is null or char_length(slogan) <= 240),
  phone         text check (phone is null or char_length(phone) <= 32),
  address       text check (address is null or char_length(address) <= 400),
  city          text check (city is null or char_length(city) <= 120),
  country_code  char(2) not null default 'AE' check (country_code ~ '^[A-Z]{2}$'),
  currency      char(3) not null default 'AED' check (currency ~ '^[A-Z]{3}$'),
  timezone      text not null default 'Asia/Dubai' check (char_length(timezone) <= 64),
  logo_path     text,
  cover_path    text,
  is_published  boolean not null default false,
  created_by    uuid not null references auth.users(id),
  archived_at   timestamptz,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

create table if not exists public.memberships (
  id            uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  user_id       uuid not null references auth.users(id) on delete cascade,
  role          public.app_role not null,
  status        public.membership_status not null default 'active',
  grants        text[] not null default '{}'
                check (grants <@ array['salaryDetails','identityDetails','supplierCosts']::text[]),
  invited_by    uuid references auth.users(id),
  joined_at     timestamptz not null default now(),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (restaurant_id, user_id)
);
create index if not exists memberships_user_idx on public.memberships(user_id) where status = 'active';
create index if not exists memberships_restaurant_idx on public.memberships(restaurant_id);

-- Platform admin is a separate server-checked table, never a client flag
-- and never a column the user can update on their own profile.
create table if not exists public.platform_admins (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  granted_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);

create table if not exists public.staff_invites (
  id            uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  email         text not null check (email = lower(email) and email like '%@%.%'),
  role          public.app_role not null check (role <> 'owner'),
  grants        text[] not null default '{}'
                check (grants <@ array['salaryDetails','identityDetails','supplierCosts']::text[]),
  -- Only the SHA-256 hash is stored; the raw token is returned once by the
  -- create RPC and never persisted or logged.
  token_hash    text not null unique,
  invited_by    uuid not null references auth.users(id),
  expires_at    timestamptz not null default (now() + interval '7 days'),
  accepted_by   uuid references auth.users(id),
  accepted_at   timestamptz,
  revoked_at    timestamptz,
  created_at    timestamptz not null default now(),
  check (accepted_at is null or accepted_by is not null),
  check (not (accepted_at is not null and revoked_at is not null))
);
create index if not exists staff_invites_restaurant_idx on public.staff_invites(restaurant_id);
create unique index if not exists staff_invites_one_pending_per_email
  on public.staff_invites(restaurant_id, email)
  where accepted_at is null and revoked_at is null;

-- Audit/access logs never contain amounts, ID numbers, tokens or secrets.
create table if not exists public.audit_log (
  id            bigint generated always as identity primary key,
  restaurant_id uuid references public.restaurants(id) on delete set null,
  actor_user_id uuid references auth.users(id) on delete set null,
  action        text not null check (char_length(action) <= 120),
  entity_type   text check (entity_type is null or char_length(entity_type) <= 80),
  entity_id     text check (entity_id is null or char_length(entity_id) <= 120),
  metadata      jsonb not null default '{}'::jsonb,
  created_at    timestamptz not null default now()
);
create index if not exists audit_log_restaurant_idx on public.audit_log(restaurant_id, created_at desc);

create table if not exists public.access_log (
  id            bigint generated always as identity primary key,
  restaurant_id uuid references public.restaurants(id) on delete set null,
  actor_user_id uuid references auth.users(id) on delete set null,
  surface       text not null check (char_length(surface) <= 120),
  subject_type  text check (subject_type is null or char_length(subject_type) <= 80),
  subject_id    text check (subject_id is null or char_length(subject_id) <= 120),
  created_at    timestamptz not null default now()
);
create index if not exists access_log_restaurant_idx on public.access_log(restaurant_id, created_at desc);

-- ------------------------------------------------------------- updated_at
create or replace function public.touch_updated_at()
returns trigger language plpgsql set search_path = '' as $$
begin new.updated_at := now(); return new; end $$;

drop trigger if exists profiles_touch on public.profiles;
create trigger profiles_touch before update on public.profiles
  for each row execute function public.touch_updated_at();
drop trigger if exists restaurants_touch on public.restaurants;
create trigger restaurants_touch before update on public.restaurants
  for each row execute function public.touch_updated_at();
drop trigger if exists memberships_touch on public.memberships;
create trigger memberships_touch before update on public.memberships
  for each row execute function public.touch_updated_at();

-- ------------------------------------------------- profile on auth signup
-- raw_user_meta_data is user-controlled: read display fields only, never
-- role/grant/admin claims from it.
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.profiles (id, display_name, locale)
  values (
    new.id,
    coalesce(left(new.raw_user_meta_data ->> 'display_name', 120), ''),
    case when new.raw_user_meta_data ->> 'locale' = 'ar' then 'ar' else 'en' end
  )
  on conflict (id) do nothing;
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- Backfill profiles for any auth users created before this migration.
insert into public.profiles (id)
select id from auth.users on conflict (id) do nothing;

-- ------------------------------------------------------- helper functions
-- SECURITY DEFINER so policies can check membership without RLS recursion.
-- Each one answers only about the caller (auth.uid()); none takes a user id.
create or replace function public.is_platform_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.platform_admins where user_id = auth.uid())
$$;

create or replace function public.is_member(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.memberships
    where restaurant_id = p_restaurant_id and user_id = auth.uid() and status = 'active'
  )
$$;

create or replace function public.member_role(p_restaurant_id uuid)
returns public.app_role language sql stable security definer set search_path = '' as $$
  select role from public.memberships
  where restaurant_id = p_restaurant_id and user_id = auth.uid() and status = 'active'
$$;

create or replace function public.is_owner(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.member_role(p_restaurant_id) = 'owner'
$$;

-- Role defaults from permissions-matrix.md, plus owner-granted extras.
-- Owner holds every grant implicitly; HR holds salary/identity by role;
-- accountant and stock manager hold supplierCosts by role.
create or replace function public.has_grant(p_restaurant_id uuid, p_grant text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.memberships m
    where m.restaurant_id = p_restaurant_id and m.user_id = auth.uid() and m.status = 'active'
      and (
        m.role = 'owner'
        or p_grant = any (m.grants)
        or (p_grant in ('salaryDetails','identityDetails') and m.role = 'hr_manager')
        or (p_grant = 'supplierCosts' and m.role in ('accountant','stock_manager'))
      )
  )
$$;

create or replace function public.shares_restaurant_with(p_user_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1
    from public.memberships mine
    join public.memberships theirs on theirs.restaurant_id = mine.restaurant_id
    where mine.user_id = auth.uid() and mine.status = 'active'
      and theirs.user_id = p_user_id and theirs.status = 'active'
  )
$$;

revoke all on function public.is_platform_admin(), public.is_member(uuid),
  public.member_role(uuid), public.is_owner(uuid), public.has_grant(uuid, text),
  public.shares_restaurant_with(uuid), public.handle_new_user(), public.touch_updated_at()
  from public, anon;
grant execute on function public.is_platform_admin(), public.is_member(uuid),
  public.member_role(uuid), public.is_owner(uuid), public.has_grant(uuid, text),
  public.shares_restaurant_with(uuid) to authenticated;

-- ------------------------------------------------------------------- RLS
alter table public.profiles        enable row level security;
alter table public.restaurants     enable row level security;
alter table public.memberships     enable row level security;
alter table public.platform_admins enable row level security;
alter table public.staff_invites   enable row level security;
alter table public.audit_log       enable row level security;
alter table public.access_log      enable row level security;

revoke all on public.profiles, public.restaurants, public.memberships,
  public.platform_admins, public.staff_invites, public.audit_log, public.access_log
  from anon, authenticated;

-- profiles: read own + co-members; update own display fields only.
grant select on public.profiles to authenticated;
grant update (display_name, phone, locale) on public.profiles to authenticated;
drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles for select to authenticated
  using (id = auth.uid() or public.shares_restaurant_with(id) or public.is_platform_admin());
drop policy if exists profiles_update_own on public.profiles;
create policy profiles_update_own on public.profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

-- restaurants: members read; owner updates profile columns only.
-- Insert/delete happen only through RPCs (onboarding / archive later).
grant select on public.restaurants to authenticated;
grant update (name, name_ar, slogan, phone, address, city, country_code,
              currency, timezone, logo_path, cover_path, is_published)
  on public.restaurants to authenticated;
drop policy if exists restaurants_select_member on public.restaurants;
create policy restaurants_select_member on public.restaurants for select to authenticated
  using (public.is_member(id) or public.is_platform_admin());
drop policy if exists restaurants_update_owner on public.restaurants;
create policy restaurants_update_owner on public.restaurants for update to authenticated
  using (public.is_owner(id)) with check (public.is_owner(id));

-- memberships: read own rows; owner reads the whole team. Writes via RPC.
grant select on public.memberships to authenticated;
drop policy if exists memberships_select on public.memberships;
create policy memberships_select on public.memberships for select to authenticated
  using (user_id = auth.uid() or public.is_owner(restaurant_id) or public.is_platform_admin());

-- platform_admins: no client policies at all (deny-by-default).

-- staff_invites: owner can list pending invites (hash column is not
-- granted). Writes via RPC only.
grant select (id, restaurant_id, email, role, grants, invited_by,
              expires_at, accepted_by, accepted_at, revoked_at, created_at)
  on public.staff_invites to authenticated;
drop policy if exists staff_invites_select_owner on public.staff_invites;
create policy staff_invites_select_owner on public.staff_invites for select to authenticated
  using (public.is_owner(restaurant_id));

-- logs: owner (and platform admin for audit) read; writes via RPC/triggers.
grant select on public.audit_log, public.access_log to authenticated;
drop policy if exists audit_log_select on public.audit_log;
create policy audit_log_select on public.audit_log for select to authenticated
  using ((restaurant_id is not null and public.is_owner(restaurant_id)) or public.is_platform_admin());
drop policy if exists access_log_select on public.access_log;
create policy access_log_select on public.access_log for select to authenticated
  using (restaurant_id is not null and public.is_owner(restaurant_id));

commit;
