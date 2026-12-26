-- Foodieclicks migration 019: demo entry counter (2026-12-26).
-- Partner/developer request: count demo entries today/this week in the
-- platform admin board. No personal data: timestamp + coarse source
-- only (no IP, email, name, user agent, device id). No instant
-- notification per entry; the board shows the daily/weekly summary.
-- record_demo_entry is deliberately anon-callable (demo needs no
-- account) and therefore rate-limited server-side: global caps of
-- 30/minute and 2000/day, silently returning false beyond them, so
-- abuse can only inflate a bounded counter, never write elsewhere.
-- The table itself is closed: RLS on, no policies, all privileges
-- revoked from public/anon/authenticated; only the security-definer
-- functions below touch it. admin_overview gains demoEntriesToday /
-- demoEntriesWeek (admin-only, assert_platform_admin first).
-- Run as postgres (Supabase SQL editor) AFTER 018.
-- SECURITY.md rule: revoke from public/anon/authenticated, then grant
-- execute explicitly; record_demo_entry is in the isolation test
-- whitelist (run_isolation_tests.py) as the one deliberate anon RPC
-- besides get_public_menu / place_guest_order.

begin;

create table if not exists public.demo_entries (
  id bigint generated always as identity primary key,
  entered_at timestamptz not null default now(),
  source text not null default 'login'
    check (source in ('login','website'))
);
create index if not exists demo_entries_entered_at_idx
  on public.demo_entries (entered_at desc);
alter table public.demo_entries enable row level security;
revoke all on table public.demo_entries from public, anon, authenticated;

create or replace function public.record_demo_entry(p_source text default 'login')
returns boolean language plpgsql security definer
set search_path = '' as $$
declare
  v_source text := case when p_source in ('login','website')
                        then p_source else 'login' end;
begin
  -- Retention: keep 90 days of anonymous timestamps, prune inline.
  delete from public.demo_entries
   where entered_at < now() - interval '90 days';
  -- Global rate limits (no per-visitor identifier exists to key on):
  -- beyond the caps the entry is simply not counted.
  if (select count(*) from public.demo_entries
       where entered_at >= now() - interval '1 minute') >= 30 then
    return false;
  end if;
  if (select count(*) from public.demo_entries
       where entered_at >= now() - interval '1 day') >= 2000 then
    return false;
  end if;
  insert into public.demo_entries (source) values (v_source);
  return true;
end $$;
revoke all on function public.record_demo_entry(text)
  from public, anon, authenticated;
grant execute on function public.record_demo_entry(text)
  to anon, authenticated;

-- Admin counters: same function as 018 plus demo entry counts.
-- "Today" is the Asia/Dubai calendar day; "week" is the last 7 days.
create or replace function public.admin_overview()
returns jsonb language plpgsql stable security definer
set search_path = '' as $$
begin
  perform public.assert_platform_admin();
  return jsonb_build_object(
    'totalRestaurants', (select count(*) from public.restaurants
                          where archived_at is null),
    'publishedRestaurants', (select count(*) from public.restaurants
                              where is_published and archived_at is null
                                and suspended_at is null),
    'suspendedRestaurants', (select count(*) from public.restaurants
                              where suspended_at is not null
                                and archived_at is null),
    'newSignupsWeek', (select count(*) from auth.users
                        where created_at >= now() - interval '7 days'),
    'newRestaurantsWeek', (select count(*) from public.restaurants
                            where created_at >= now() - interval '7 days'),
    'restaurantsWithoutMenu', (
      select count(*) from public.restaurants r
       where r.archived_at is null
         and not exists (select 1 from public.menu_items i
                          where i.restaurant_id = r.id)),
    'pendingRequests', (select count(*) from public.subscription_events
                         where handled_at is null
                           and event_type like '%\_requested'),
    'aiUnitsThisMonth', (select coalesce(sum(units),0)
                          from public.ai_usage_events
                          where usage_month = date_trunc('month',
                            (now() at time zone 'Asia/Dubai'))::date),
    'aiUnitsAllTime', (select coalesce(sum(units),0)
                        from public.ai_usage_events),
    'demoEntriesToday', (select count(*) from public.demo_entries
                          where (entered_at at time zone 'Asia/Dubai')::date
                                = (now() at time zone 'Asia/Dubai')::date),
    'demoEntriesWeek', (select count(*) from public.demo_entries
                         where entered_at >= now() - interval '7 days')
  );
end $$;
revoke all on function public.admin_overview()
  from public, anon, authenticated;
grant execute on function public.admin_overview() to authenticated;

commit;
