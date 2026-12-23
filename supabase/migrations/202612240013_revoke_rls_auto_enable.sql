-- Foodieclicks Phase 8: revoke execute on public.rls_auto_enable()
-- (reviewer follow-up 2026-12-24, after migration 012).
--
-- rls_auto_enable is NOT application code: Supabase creates it when the
-- project's "Automatically enable RLS" option is on. It is an event
-- trigger function (returns event_trigger) that enables RLS on newly
-- created tables. Keep the function -- it is a useful safety net -- but
-- it carried the default EXECUTE grant to public/anon/authenticated
-- (proacl NULL), so it showed up in the pg_proc privilege audit as a
-- security-definer function executable by anon, and Supabase's Security
-- Advisor flags that. An event_trigger function cannot be invoked as a
-- normal RPC (Postgres: "trigger functions can only be called as
-- triggers"; PostgREST does not expose the type), so this was noise,
-- not a data path -- but the grant is still wrong and is removed here.
--
-- Revoking EXECUTE does not affect the event trigger itself: event
-- triggers do not check EXECUTE privilege when they fire.
--
-- Guarded with an existence check so the migration is a no-op on a
-- fresh/local database where Supabase never created the function
-- (the isolation test applies every migration to a throwaway Postgres).
-- Run as the postgres role (Supabase SQL editor), per SECURITY.md.

begin;

do $$
begin
  if exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'rls_auto_enable'
      and p.pronargs = 0
  ) then
    revoke all on function public.rls_auto_enable()
      from public, anon, authenticated;
  end if;
end
$$;

commit;
