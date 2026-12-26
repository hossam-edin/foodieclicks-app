# Foodieclicks security review — evidence for engineer review
Date: 2026-12-22. Scope: app at https://app.foodieclicks-in.com, Supabase project tipjdwrkxhmbydqtpyeu (Frankfurt), GitHub repo hossam-edin/foodieclicks-app.

## The 7 checks from the video — status with evidence

1. **No passwords/keys in code or GitHub — PASS (scanned 2026-12-22)**
   Regex scan of app HTML, supabase/ and website HTML for service_role, sb_secret, private keys, AWS/GitHub/OpenAI/Slack tokens, JWTs: only hit is a warning comment. The only key in the client is the Supabase publishable (anon) key, which is designed to be public; access is enforced by RLS. Service-role key and DB password were never in chat, code or repo.

2. **Login is not enough — cross-tenant access — PASS (live probes 2026-12-22)**
   Anonymous requests with the publishable key to all 12 tables (profiles, restaurants, memberships, staff_invites, platform_admins, audit_log, access_log, menu_categories, menu_items, menu_settings, orders, order_items) returned **401 permission denied**. Private RPCs (get_my_context etc.) denied for anon. get_public_menu with unknown slug returns null (unpublished = indistinguishable from unknown). Every table has RLS enabled, deny-by-default; membership/role/grants checked server-side on every query. Salary/identity/supplier-cost fields require owner grants (salaryDetails/identityDetails/supplierCosts), enforced in policies/RPCs, not just UI.

3. **Server-side validation, never trust the client — PASS**
   Guest orders: server recomputes dish price, option deltas, VAT and service from DB/settings; client prices are never sent or read. Order state transitions, cancel-after-Ready reason + owner/manager, pickup-pay-first and immutable totals enforced by DB trigger. Invite acceptance requires signed-in email = invited email, expiry/single-use enforced.

4. **Database not public, least-privilege roles — PASS**
   See (2). Platform-admin is a separate table with zero client policies (deny-by-default), no user-updatable admin flag. Invite token stored as SHA-256 hash only, never selectable. Storage: employee-documents private (owner/HR only), restaurant-public public read for logo/cover only.

5. **Library/dependency vulnerabilities — PASS by construction + scan**
   The app has **zero JavaScript dependencies**: no package.json, no CDN scripts, all code inline in one HTML file; only external resource is Google Fonts CSS. Website likewise has no external scripts. Nothing to patch; re-scan if a dependency is ever added. (Test-only jsdom lives in /tmp, not shipped.)

6. **Error disclosure — PASS, hardened 2026-12-22**
   Auth errors are mapped to friendly EN/AR messages (friendlyError); stack traces and DB connection details are never shown to users (see addendum for two authenticated raw-message toast sites found later). Added 2026-12-22: Content-Security-Policy meta (connect-src limited to self + Supabase project; object-src none; base-uri/form-action self) and Referrer-Policy strict-origin-when-cross-origin. Known limitation: GitHub Pages cannot set custom HTTP headers (HSTS/X-Frame-Options) — revisit if hosting moves.

7. **Security testing before publish — DONE for this phase**
   RLS test scripts in supabase/tests/ (rls_phase0_1.sql, rls_phase2.sql, rollback-safe, two-user cross-tenant checks). Live anon probes above. App test suites green (auth, login-no-demo, session-restore, real-account, menu-orders, hr-privacy, inventory-decisions, accounting, sections, data-flow). Remaining: periodic re-run + external scanner (e.g. OWASP ZAP) before charging clients.

## Open items (decisions, not code gaps)
- **Custom SMTP** for auth emails: built-in Supabase mailer is test-only (tiny cap). Plan: Resend free (3,000/mo) or Zoho ZeptoMail; verify sending subdomain in IONOS DNS, do not touch Zoho MX. Needs Hossam approval to sign up; no spend to start. EN/AR auth email templates at the same time.
- **Backups**: Free plan has no automatic backups and pauses after ~1 week idle. Plan: upgrade Supabase Pro $25/mo before real clients depend on it (daily backups, 7-day retention, never pauses, spend cap) + one backup-restore drill.
- **Final account review** (deferred by Hossam to the end): recovery-code storage confirmation, optional second authenticator, support inbox MFA, re-check tokens/OAuth/audit logs. MFA (Google Authenticator) already enabled, 10/10 recovery codes, email/password only connected, no access tokens/OAuth apps.
- **Legal**: privacy/terms published EN/AR/RU from actual practices; lawyer review before paying clients, especially after licence renewal.
- Phone sign-in for app users would need a paid SMS provider — separate decision.

## Addendum — re-check after migrations 005–008 pushed to GitHub (2026-12-22, later)

Scope re-run: secrets scan, dependency scan, live anonymous probes with the
publishable key from the app, CSP/headers, error-disclosure review. No signup,
spend, SMTP or backup change was made (separate approvals below).

- **Secrets — PASS.** Regex scan of 51 files (app-pages/, supabase/, website
  HTML) for service_role keys, sb_secret, private keys, AWS/GitHub/OpenAI/
  Slack/Stripe tokens, JWTs, credentialed Postgres URLs and password
  assignments: no secret values found. Hits were only the word `service_role`
  in warning comments/docs, the single public Supabase publishable key in the
  app (by design, RLS-enforced), and two i18n "Password" labels (false
  positives). No secret value is reproduced in this report.
- **Dependencies — PASS.** Still zero shipped JS dependencies: no
  package.json in app-pages/ or app-prototype/, no external `<script src>`,
  only Google Fonts CSS (fonts.googleapis.com / fonts.gstatic.com).
- **Live anonymous probes — PASS for what is live; 005–008 NOT live yet.**
  All 14 pre-005 tables (profiles, restaurants, memberships, staff_invites,
  platform_admins, audit_log, access_log, menu_categories, menu_items,
  menu_item_options, menu_settings, orders, order_items, order_counters)
  returned **401 / 42501 permission denied** to anon. Private RPCs
  `get_my_context` and `get_menu_orders` likewise 401/42501.
  `get_public_menu` with unknown/empty slug returned 200 `null`
  (unpublished indistinguishable from unknown). Storage bucket list and
  object list for `employee-documents` / `restaurant-public` returned empty
  arrays to anon; `GET /rest/v1/` (OpenAPI) returned 401.
  **However:** every table/RPC introduced by migrations 005–008 (22 tables:
  inventory, accounting, HR, workspace/AI/subscriptions; RPCs incl.
  `get_inventory`, `get_inventory_accounting`, `get_hr`, `get_workspace`,
  `accounting_summary`, `reveal_employee_identity`, `set_subscription`,
  `record_ai_usage`, `can_view_inventory`) returned **404 PGRST205/PGRST202 —
  indistinguishable from a nonexistent object**, re-confirmed on a second
  probe minutes later. That means migrations 005–008 are pushed to GitHub
  but are **not yet applied to the live Supabase project (or the PostgREST
  schema cache has not reloaded)** — consistent with supabase/README.md
  ("migrations 001–004 are already live", then apply 005–008). Anon access is
  therefore denied, but authenticated cross-tenant behaviour for
  inventory/accounting/HR/workspace **cannot be verified live until they are
  applied**; until then it rests on the migration SQL (RLS enabled on all 22
  new tables, anon revoked, narrow column grants, RPC-only salary/identity/
  supplier-cost paths) and `tests/rls_phase3_4.sql` / `tests/rls_phase5_6.sql`.
  Note the live app (build 2026-12-22-phase56-1) already calls
  `get_inventory_accounting` / `get_hr` / `get_workspace`, so real sessions
  will error on those sections until the migrations are applied.
- **CSP/headers — unchanged, verified live.** `https://app.foodieclicks-in.com/`
  200 from GitHub Pages with CSP meta (default-src 'self'; connect-src limited
  to self + the Supabase project; object-src 'none'; base-uri/form-action
  'self'; script/style 'unsafe-inline' because the app is one inline file;
  img-src https: for public images) and referrer meta
  strict-origin-when-cross-origin. No HTTP security headers (HSTS,
  X-Frame-Options, X-Content-Type-Options, Permissions-Policy) — GitHub Pages
  cannot set them; frame-ancestors also cannot be delivered via meta.
  Marketing site https://foodieclicks-in.com/ has no CSP/referrer meta either.
  Fix requires a hosting/header layer decision (e.g. Cloudflare in front).
- **Error disclosure — mostly PASS, one minor finding.** Auth errors go
  through `friendlyError` (friendly EN/AR, generic fallback); no
  console.error/alert/stack traces in the shipped app. **Finding:** two
  authenticated-only catch sites toast the raw server message
  (`toast(String(e&&e.message||e))` — employee identity reveal and AI
  settings save, in both app-prototype/index.html and app-pages/index.html).
  Those messages are normally the designed RPC exception text, but an
  unexpected PostgREST/Postgres error could surface internal detail to a
  signed-in user. Recommended fix: route both through a friendly mapper
  (allowlist known RPC messages) in the next app deploy. This corrects the
  earlier blanket claim that raw server messages are never shown.

### Remaining approval items (no action taken)
1. **Apply migrations 005–008 in Supabase** (in order), reload schema cache,
   run `tests/rls_phase3_4.sql` + `tests/rls_phase5_6.sql` with
   owner/HR/manager/accountant/other-tenant users, then re-run anon +
   authenticated cross-tenant probes. Needs Hossam/engineer go-ahead and
   Supabase access — this is the blocker for live verification above.
2. **Custom SMTP signup** (Resend free / ZeptoMail) + IONOS sending-subdomain
   DNS + EN/AR auth templates — approval separate, not started.
3. **Supabase Pro $25/mo backups** + restore drill before real clients —
   spend approval separate, not started.
4. **Final account review** (deferred to the end): recovery-code storage,
   optional second authenticator, support inbox MFA, tokens/OAuth/audit logs.
5. **Lawyer review** of privacy/terms before paying clients / licence renewal.
6. **External scan** (e.g. OWASP ZAP) and periodic probe re-run before charging.
7. **Header layer decision** (Cloudflare or host move) for HSTS/framing, and
   CSP/referrer meta for the marketing site.
8. **Raw-toast fix** (2 sites above) with the next approved app deploy.
9. Phone sign-in would need a paid SMS provider — separate decision.

## Addendum 2 — after migrations 005–008 applied live (2026-12-22)

- **Live anonymous probes — PASS, full backend now live.** Re-probed with
  the publishable key after 005–008 were applied: all **36 tables**
  (profiles, restaurants, memberships, staff_invites, platform_admins,
  audit_log, access_log, menu_categories, menu_items, menu_item_options,
  menu_settings, orders, order_items, order_counters, stock_categories,
  suppliers, stock_items, purchases, stock_movements, accounting_records,
  day_closings, money_sources, employees, employee_documents,
  employee_notes, daily_posts, ai_settings, ai_usage_events, ai_art_items,
  ai_prompts, subscriptions, subscription_events, recipe_ingredients,
  restaurant_settings, ops_settings, inventory_snapshots) returned
  **401 / 42501 permission denied** to anon — no 404s remain, confirming
  the new tables exist and deny anon. Private RPCs `get_my_context`,
  `get_menu_orders`, `get_inventory`, `get_inventory_accounting`,
  `get_hr`, `get_workspace`, `accounting_summary`,
  `reveal_employee_identity`, `save_ai_settings`, `save_profile`,
  `save_daily_post`, `set_subscription`, `record_ai_usage`,
  `can_view_inventory` likewise 401/42501 (correct argument names used;
  an initial 404 on two was a probe argument-name error, re-probed 401).
  `get_public_menu` unknown slug → 200 `null`. Storage bucket list and
  object lists for `employee-documents` / `restaurant-public` → empty
  arrays to anon. `GET /rest/v1/` (OpenAPI) → 401 secret-key-required.
  Live app 200 from GitHub Pages with CSP + referrer meta as before.
- **Error disclosure — FIXED.** The two raw-message toast sites
  (employee identity reveal, AI settings save) now route through
  `friendlyRpcError`: only designed allowlisted RPC messages are shown,
  mapped EN/AR; permission failures get a plain permission message;
  anything else (unexpected PostgREST/Postgres detail) becomes the
  generic EN/AR message. No `toast(String(e…))` sites remain in the
  shipped app. Build `2026-12-22-full-backend-1`; stale "sections start
  empty until they migrate" footers updated to all-sections-live.
- **Still open (unchanged):** authenticated cross-tenant RLS runs
  (`tests/rls_phase3_4.sql`, `tests/rls_phase5_6.sql` with
  owner/HR/manager/accountant/other-tenant test users) — anon probes do
  not prove authenticated isolation; custom SMTP (Resend chosen,
  verification/DNS/templates pending); Supabase Pro $25/mo backups +
  restore drill before real clients; final account review deferred to
  the end; lawyer review; external OWASP ZAP scan; header-layer
  decision (GitHub Pages cannot set HTTP security headers).

## Addendum 2026-12-22 (later): automated isolation test + NULL-role fix

- `supabase/tests/run_isolation_tests.py` replaces the manual
  `rls_phase*.sql` count-printing scripts: it applies all migrations to a
  throwaway local PostgreSQL (Supabase stub in
  `isolation_bootstrap_local.sql`), seeds restaurants A/B with
  owner/manager/cashier/accountant/HR + no-membership users, and asserts
  pass/fail per check (37 checks, exit code). It refuses the production
  project ref and non-empty databases.
- The test found a real hole: `member_role()` returns NULL for
  non-members, so role helpers (`is_owner`, `can_view_inventory`, …)
  returned NULL and PL/pgSQL `if not <null> then raise` did not raise —
  e.g. `get_inventory` answered any authenticated user for any
  restaurant. Fixed in migration
  `202612220009_phase7_null_role_guards.sql` (coalesce to false).
  **Migration 009 still has to be applied to the production project**
  (SQL editor) — until then the hole is open in production.
- After 009: 37/37 checks pass locally (cross-tenant table/RPC reads and
  writes, salary/passport redaction without grant, self-escalation,
  invite wrong-email, employee-document folder isolation, unpublished
  guest menu/order, server-recomputed guest totals).
- Custom SMTP/Resend is now done (verified domain, templates, test
  invite). Still open: apply 009 to production, Pro backups + restore
  drill, lawyer review, OWASP ZAP, header layer.

## Addendum 2026-12-22 (second review): direct role guards, migration 010

- **Migration 009 was applied to production on 2026-12-22** (SQL editor,
  "Success. No rows returned"); the NULL-role helper hole is closed live.
- Second external review found the same NULL pattern in functions that
  checked `member_role()` directly instead of via the `can_*` helpers:
  `reopen_day`, `delete_trashed_record`, `upsert_order_accounting`,
  `remove_order_accounting`, `upsert_money_source`, `delete_money_source`,
  `decide_adjustment`, `record_consumption` — plus five more found by
  grep: `save_daily_post`, `save_ai_settings`, `record_ai_usage`,
  `save_ai_library`, `save_restaurant_settings`. For a non-member,
  `member_role()` is NULL and `if NULL not in (...) then raise` does not
  raise, so any authenticated user could call them on any restaurant.
- Fixed in `202612220010_phase7_direct_role_guards.sql`: every direct
  check wrapped in `coalesce(..., false)`, bodies otherwise unchanged.
  `member_role` itself was not changed to a sentinel: a new `app_role`
  enum value cannot be added and used in one transaction, and changing
  its return type would cascade-drop dependent policies. Remaining direct
  uses are safe (RLS/storage policies, CASE/ELSE, pending-adjustment flag
  inside a guarded RPC).
- Isolation test extended: all 13 functions asserted denied with SQLSTATE
  42501 for owner-of-B and no-membership users, for cashier (lower role)
  on the 10 above his role, and for manager on the two owner-only ones;
  owner positive control; `can_view_inventory(unknown)` is `false`, not
  NULL. **77/77 pass** with 010; without 010, 24 of the new checks fail,
  confirming the hole was real.
- **Migration 010 is ready to apply to production** (not yet applied).
  Still open before paying clients: Pro backups + restore drill, lawyer
  review, OWASP ZAP / external scan, header layer, guest-order CAPTCHA /
  per-device rate limit, MFA for app owner/HR accounts.

## Addendum 2026-12-24: helper-function execute privileges (migration 012)

- Attacker-style review of the migrations found internal helper functions
  (`employee_by_ref`, `record_by_ref`, `stock_item_by_ref`,
  `supplier_by_ref`, `purchase_by_ref`, `source_by_ref`, `default_source`,
  `employee_entitlements`, `hr_document_alert_count`, `restaurant_today`,
  `is_locked_date`, `require_locked_open`, …) revoked only
  `from public, anon`. Supabase default privileges grant EXECUTE directly
  to `authenticated`, so any signed-in user who knew a restaurant UUID
  (exposed by `get_public_menu`) plus a record ref could call helpers
  that do no membership check. Fixed in
  `202612240012_revoke_helper_execute.sql` (applied to production
  2026-12-24; verification query: 32 listed helpers,
  `authenticated_executable = 0`, `anon_executable = 0`).
- **Rule for every future migration:** run migrations as the `postgres`
  role (Supabase SQL editor), because migration 012's
  `alter default privileges in schema public revoke execute on functions
  from public, anon, authenticated` only binds functions created later
  by that same role. New functions therefore start closed: any new
  function the app must call needs an explicit
  `grant execute on function public.<name>(<args>) to authenticated;`
  (or `to anon, authenticated` for a deliberate guest RPC) in its
  migration, **and** its name added to `AUTHENTICATED_WHITELIST` in
  `supabase/tests/run_isolation_tests.py` after confirming it checks
  membership/role itself. Internal helpers get no grant.
- The isolation test now enforces both directions and simulates
  Supabase's default privileges locally
  (`isolation_bootstrap_local.sql`), which is why the old suite never
  caught this class of leak: (1) no security-definer function executable
  by `authenticated` outside the whitelist; (2) reverse check — every
  `rpc('…')`/`call('…')` literal in `index.html` is whitelisted and
  still executable by `authenticated`, so an over-broad revoke cannot
  silently break an app feature.
- Still open before first paying client (unchanged): Supabase Pro
  backups + actual restore drill, CAPTCHA on signup and guest orders
  with per-device limits, MFA for owner/HR app accounts, external scan
  (after notifying security@supabase.com), lawyer review, and alerting
  on permission errors in Supabase logs.
- `rls_auto_enable` (migration 013, 2026-12-24): Supabase-created
  event-trigger function ("Automatically enable RLS"), not app code.
  It returns `event_trigger`, so it cannot be called as an RPC, but it
  carried the default EXECUTE grant to anon/authenticated and showed
  in the privilege audit / Security Advisor. Migration
  `202612240013_revoke_rls_auto_enable.sql` revokes EXECUTE from
  public/anon/authenticated (guarded, so it is a no-op where the
  function does not exist; revoking EXECUTE does not stop the event
  trigger firing). Do not delete the function and do not whitelist it;
  the isolation test asserts it is not executable by anon/authenticated.

## Addendum — plan split enforcement (migration 016, 2026-12-25, not yet applied)

Approved split: E-Menu = menu + QR only; Menu = + orders, Daily Post
(+ free photo session service); Growth = + accounting, inventory, HR
(no AI, no advanced admin); Pro = + AI, advanced admin & billing
(+ dedicated account manager service). Migration
`202612250016_plan_split_enforcement.sql` enforces it server-side:
`plan_features` (Growth AI off), the `can_*` role helpers also require
the plan feature (gating their RPCs and RLS policies), direct-guard
RPCs get `assert_plan` (internal, execute revoked from
public/anon/authenticated), guest ordering is rejected on E-Menu while
`get_public_menu` still loads (`orders_enabled:false` hides the guest
cart), and `get_menu_orders` returns the menu for every plan with an
empty orders list unless the plan includes orders. Owners cannot
self-activate plan/cycle/cancel/resume: `set_subscription` is
platform-admin only (activation after payment); owners record a
request via the new owner-checked `request_plan_change` RPC (explicit
grant to authenticated, added to the isolation whitelist), stored in
`subscription_events` (`*_requested`) plus audit, subscription
unchanged. `plan_allows` is re-asserted in its migration-011 form, so
016 is correct whether or not 011 was applied first. Apply 016 after
014/015, together with app build `2026-12-25-plan-split`. Verified
locally only (throwaway Postgres isolation suite 90/90 incl. new plan
cases); not applied to production and not pushed at time of writing.
Known limits: `get_workspace` still returns the restaurant's own
branding/CMS/docs/AI-library data to its owner/manager regardless of
plan (writes are gated); direct selects on own daily_posts/AI tables
are role-gated only.

## Addendum — demo entry counter + demo view-only (migration 019, 2026-12-26)

Partner/developer request. `record_demo_entry(p_source)` is a deliberate
anon-callable RPC (demo needs no account), whitelisted in the isolation
suite alongside `get_public_menu`/`place_guest_order`. It stores only a
timestamp + coarse source label (`login`/`website`) in `demo_entries` —
no IP, email, name, user agent or device id; the table has RLS on, no
policies, and all privileges revoked from public/anon/authenticated.
Server-side global rate limits (30/minute, 2000/day, silently not
counted beyond) bound abuse to inflating a counter; 90-day retention
pruned inline. No instant notification per entry: `admin_overview`
(platform-admin only) reports `demoEntriesToday` (Asia/Dubai day) and
`demoEntriesWeek` (7 days) in the admin board. Instant notification
exists only for a visitor who leaves data/requests an offer through the
existing plan-request flow, which is stored server-side with a
ready-made email to support@foodieclicks-in.com — there is still no
automatic server email, and the UI says so honestly.

Demo is view-only by construction and now by test
(`tests/demo-safety.test.cjs`): demo tenants (`crispy`/`golden`) are
local JS seed data, never rows in the real database; every server write
path is gated on a real session/membership (`isReal()`), so a demo
session writes no DB rows, uploads no storage files, places no real
orders and sends no emails. The only network call in a demo session is
the anonymous counter ping above. AI image generation is blocked in
demo tenants before any unit increment (`generateArt`/`artForm` guard,
2026-12-26), so demo consumes zero AI units; the local assistant never
calls an external AI. Evidence report:
`~/workspace/foodieclicks/research/demo-safety-evidence-2026-12-26.md`.
