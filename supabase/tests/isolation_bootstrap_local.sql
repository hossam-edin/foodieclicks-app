-- Local-only Supabase stub so the eight migrations can run on a plain
-- PostgreSQL (CI / laptop) for the automated isolation test.
-- NEVER run this on a real Supabase project: auth/storage/roles already
-- exist there. The runner refuses non-local databases for this file.
create schema if not exists extensions;
create schema if not exists auth;
create schema if not exists storage;

do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then
    create role anon nologin noinherit;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then
    create role authenticated nologin noinherit;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then
    create role service_role nologin noinherit bypassrls;
  end if;
end $$;

create table if not exists auth.users (
  id uuid primary key,
  email text,
  raw_user_meta_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  last_sign_in_at timestamptz
);

-- Same contract as Supabase: uid comes from the request JWT claims.
create or replace function auth.uid() returns uuid
language sql stable as $$
  select nullif(current_setting('request.jwt.claims', true)::jsonb ->> 'sub', '')::uuid
$$;

create table if not exists storage.buckets (
  id text primary key,
  name text not null,
  public boolean not null default false,
  file_size_limit bigint,
  allowed_mime_types text[]
);
create table if not exists storage.objects (
  id uuid primary key default gen_random_uuid(),
  bucket_id text references storage.buckets(id),
  name text,
  owner uuid,
  metadata jsonb
);
alter table storage.objects enable row level security;

-- pgcrypto stand-ins for local PostgreSQL builds without contrib modules.
-- The runner strips the CREATE EXTENSION line locally; on Supabase the real
-- pgcrypto provides these. digest() must match on both sides of the invite
-- token hash, which it does within one database.
create or replace function extensions.digest(text, text) returns bytea
language sql immutable as $$ select sha256(convert_to($1, 'UTF8')) $$;
create or replace function extensions.gen_random_bytes(int) returns bytea
language sql volatile as $$
  select decode(md5(random()::text || clock_timestamp()::text || i::text), 'hex')
  from generate_series(1, greatest(1, ($1 + 15) / 16)) i limit 1
$$;

-- Simulate Supabase default privileges: new public functions get EXECUTE
-- granted directly to anon/authenticated. Without this the local test
-- cannot catch helpers revoked only "from public, anon" (2026-12-24).
alter default privileges in schema public
  grant execute on functions to anon, authenticated, service_role;

grant usage on schema public, extensions, auth, storage to anon, authenticated, service_role;
grant execute on function auth.uid() to anon, authenticated, service_role;
grant select, insert, update, delete on storage.objects to anon, authenticated;
grant select on storage.buckets to anon, authenticated;
