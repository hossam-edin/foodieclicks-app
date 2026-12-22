# Foodieclicks backend — Phase 0–6 (Supabase)

Project `tipjdwrkxhmbydqtpyeu`, Frankfurt, Free plan, MFA enabled on the
owning Supabase account (support@foodieclicks-in.com). API URL:
`https://tipjdwrkxhmbydqtpyeu.supabase.co`.

**Keys.** The app needs the **publishable (anon) key** from
Dashboard → Project Settings → API Keys. It is safe in the public client
only because RLS enforces access on every table. The
**service_role / secret key and the database password must never** be in
this repo, the client, or chat — Edge Function secrets / Secure Vault only.
The publishable key is wired into the app build (2026-12-22).

## Migrations

| File | Contents |
|---|---|
| `migrations/202612220001_phase0_identity_tenancy.sql` | profiles, restaurants, memberships (role + owner-granted `salaryDetails`/`identityDetails`/`supplierCosts`), platform_admins, staff_invites (hashed tokens), audit/access logs, helper functions, RLS deny-by-default |
| `migrations/202612220002_phase1_onboarding_invites.sql` | RPCs: `create_restaurant` (atomic restaurant + owner), `get_my_context`, `create_staff_invite` (owner-only, raw token returned once), `accept_staff_invite` (email must match), `revoke_staff_invite`, `set_membership_access` (audited, last-owner protected), `list_restaurant_members` |
| `migrations/202612220003_phase1_storage_buckets.sql` | `restaurant-public` (logo/cover, public read, owner/manager write) and `employee-documents` (private, owner/HR only), paths `{restaurant_id}/…` |
| `migrations/202612220004_phase2_menu_orders.sql` | menu_settings/categories/items/options, orders/order_items (snapshotted lines), per-restaurant order numbers, RLS (members read; owner/manager edit menu; owner/manager/cashier work orders, column-limited + transition trigger), RPCs `get_public_menu` (anon, published only), `place_guest_order` (anon/member, server-priced, idempotent), `get_menu_orders`, `sync_menu` (atomic snapshot, owner/manager) |
| `migrations/202612220005_phase3_inventory.sql` | stock_categories/suppliers/stock_items/purchases/stock_movements, RLS (narrow column-granted reads; purchases/movements RPC-only), RPCs `get_inventory` (supplierCosts-aware: costs/totals/balances omitted without the grant), category/supplier/item upserts (qty/cost payload ignored), archive/restore (reason, balance block), `receive_purchase` (receiving-only stock-in, weighted-average cost, input VAT separate), `adjust_stock` (mandatory reason, priced at avg cost, >10% increase waits for owner approval), `decide_adjustment`, `record_consumption` (once per order+item), `correct_purchase` (new dated delta entry, original marked), `pay_purchase_remaining` | 
| `migrations/202612220006_phase4_accounting.sql` | money_sources/accounting_records/day_closings/ops_settings/inventory_snapshots, records RPC-only (salaryDetails/supplierCosts collapse staff/supplier rows to month totals, totals exact), RPCs `get_inventory_accounting`, `accounting_summary` (two numbers: cash closing first, operating profit; VAT liability output−input), record upsert/trash/restore, `correct_accounting_record` (new entry today, reason), `repay_advance`/`settle_supplier_record` (new dated events), `close_day`/`reopen_day` (locking, owner+reason reopen), order-accounting upsert; receiving/correction/pay wrappers now write accounting records in the same transaction + backfill |

Apply either way, once, in order:

1. Supabase CLI: `supabase link --project-ref tipjdwrkxhmbydqtpyeu`
   (asks for DB password interactively), then `supabase db push`.
2. Dashboard SQL editor: paste each file in order and run.

| `migrations/202612220007_phase5_hr.sql` | employees/employee_documents/employee_notes, entitlements computed from accounting records (employee_id FK backfilled + resolve trigger), NO direct client SELECT; RPCs `get_hr` (owner/HR only; accountant/manager get document-alert count only, salary omitted without `salaryDetails`, passport masked), `upsert_employee` (masked number never overwrites, salary/identity grant-checked), `archive_employee` (reason, blocked by outstanding advance/unsettled entitlements)/`restore_employee`, document metadata for the private `employee-documents` bucket (tenant path enforced), notes, `reveal_employee_identity` + `log_hr_access` (access_log in the same transaction) |
| `migrations/202612220008_phase6_workspace.sql` | profile columns on restaurants (+ notifications on profiles), subscriptions/subscription_events (owner-only state, amount always 0 `recorded` — NO payment, no card data), daily_posts (current + history, plan-gated publish), ai_settings/ai_usage_events (metering only, assistant 1 / image 5 units, NO video kind, no prompt text stored), ai_prompts/ai_art_items, recipe_ingredients (synced atomically inside `sync_menu`, never in guest/cashier payloads, recipe stock cannot archive), restaurant_settings JSON sections (branding/CMS/portfolio/billing docs/support), RPCs `get_workspace` (role-scoped boot payload incl. members/audit), `save_profile` (owner, slug unique, publicVisible = is_published), `set_subscription`, `save_daily_post`, `save_ai_settings`, `record_ai_usage` (plan/switch/limit enforced), `save_ai_library`, `save_restaurant_settings`; `get_public_menu` gains profile extras + Daily Post hero (published + date arrived + plan) |

Then run `tests/rls_phase0_1.sql`, `tests/rls_phase2.sql`,
`tests/rls_phase3_4.sql` and `tests/rls_phase5_6.sql` with confirmed
test users and check the expected counts.

**Applied (2026-12-22):** migrations 001–008 are all live on the
Supabase project (005–008 applied in order that day). Verified live the
same day with anonymous probes using the publishable key: all 36 tables
(incl. inventory, accounting, HR, workspace/AI/subscriptions) return
401 / 42501 permission denied to anon (previously 404 before apply),
private RPCs incl. `get_inventory_accounting`, `get_hr`, `get_workspace`,
`accounting_summary`, `reveal_employee_identity`, `save_ai_settings`,
`set_subscription`, `record_ai_usage` likewise 401/42501,
`get_public_menu` with an unknown slug returns 200 `null`, storage
bucket/object lists return empty to anon, and OpenAPI requires a secret
key. Real sessions now load/sync every section server-side, grant-aware,
with the approved UI; demo stays separate. Still to do with test users:
run `tests/rls_phase3_4.sql` and `tests/rls_phase5_6.sql` (owner, HR,
manager, accountant, other tenant) for authenticated cross-tenant
verification — anon denial alone does not prove that. Payment provider
and real AI generation are still deliberately not connected
(subscription state + AI metering only, no video).

## Dashboard settings (one-time, signed-in session)

- Authentication → URL configuration: Site URL
  `https://app.foodieclicks-in.com`; redirect allow-list
  `https://app.foodieclicks-in.com/**` (mirrors `config.toml`).
- Authentication → Providers → Email: confirmations **on**, secure
  password change on, minimum password length 10.
- Custom SMTP before friends test at any volume: the built-in mailer is
  test-only (tiny cap). Resend Free or Zoho ZeptoMail; verify a sending
  subdomain in IONOS DNS, never touch Zoho MX. EN/AR email templates.
- Before real clients: Pro $25/mo (daily backups, no pausing), spend cap.

## App integration plan (keep the approved UI, swap the data layer)

The prototype is one 3 MB HTML file with a localStorage demo layer.
Phase 1 wires identity only; sections keep demo data until their phase,
clearly labelled, never mixed with a real restaurant's rows.

1. **Client + config.** Load `@supabase/supabase-js` (CDN module build),
   create the client from `window.FOODIECLICKS_SUPABASE`
   (see `client-config.example.js`). No service key anywhere.
2. **Auth screens on the existing login.** Sign in / create account /
   forgot password tabs in the glass card, EN/AR, same Perfect DINING
   Flow layout. `signUp` with `display_name`/`locale` metadata and
   `emailRedirectTo` = app URL; `signInWithPassword`;
   `resetPasswordForEmail`. Handle the recovery/confirmation hash on
   load, then scrub it from the URL.
3. **Session boot.** `onAuthStateChange` + `getSession`; when signed in,
   call `get_my_context()`. No memberships → onboarding. Memberships →
   restaurant switcher lists real restaurants (replaces the demo tenant
   select for real accounts); role/grants come from the membership, and
   `CURRENT_USER` is derived from it — the client role switcher and demo
   credentials go away for real sessions. Demo mode stays reachable only
   as an explicit "Explore the demo" entry with sample data.
4. **Onboarding.** Existing logo/cover/details/first-dish steps; on
   finish, `create_restaurant(...)` (slug derived from name, editable,
   taken-slug error shown in plain language), then upload logo/cover to
   `restaurant-public/{restaurant_id}/…` and save the paths on the
   restaurant row, then the "Welcome on board" greeting into the real
   dashboard shell.
5. **Staff invites.** Users & roles: owner enters email + role + grants →
   `create_staff_invite` returns the one-time token → app shows the
   accept link (`https://app.foodieclicks-in.com/?invite=<token>`) to
   copy/share until invite email ships via Edge Function + custom SMTP.
   On load with `?invite=`: require sign-in/sign-up with the invited
   email, call `accept_staff_invite`, scrub the token from the URL,
   refresh context. Pending invites list + revoke for the owner;
   role/grant/suspend changes via `set_membership_access`.
6. **Platform admin.** `is_platform_admin` from `get_my_context` only
   controls showing the entry point; every admin action is a future RPC
   that re-checks `platform_admins` server-side. No client flag.
7. **Tests.** Adapt the existing suites: auth-gate rendering, onboarding
   RPC payload, invite accept flow with a mocked Supabase client, plus
   the SQL RLS checks above against the real project with test users
   (cross-tenant read/write must return zero rows / errors).

## Deliberately not in Phase 0–1

Menu + orders landed in Phase 2, inventory + accounting in Phases 3+4,
HR in Phase 5 and Daily Post/AI/plans/profile/recipes in Phase 6
(above). Remaining deliberately out of scope: payment provider (plan
state only, amount 0), real AI generation (metering/settings/library
only, photos only, no video), invite/auth email sending (custom SMTP),
and platform-admin actions beyond the server-checked flag.

App auth wired 2026-12-22: sign up/in/reset, `get_my_context` boot, onboarding `create_restaurant`, invite accept/create link, demo separate. Phase 2 UI wired same day: real menu/orders load + `sync_menu` on edit, order status/payment PATCH, owner publish toggle, guest `?menu=<slug>` QR menu + `place_guest_order`, demo slugs still open the labelled demo menu. Phase 3+4 UI wired same day: real inventory/accounting load via `get_inventory_accounting`; approved-UI mutations are diffed against the last server snapshot and sent to the matching RPC (receiving/adjustment/correction/repayment/closing/record), then reloaded from the server; real ops never write to localStorage; paid orders post order accounting. See `../app-prototype/README.md`.

Phase 5+6 UI wired 2026-12-22: real sessions load HR via `get_hr` and the
remaining sections via `get_workspace`; approved-UI mutations are diffed
against the last server snapshot and sent to the matching RPC (employee/
archive/document/note, profile with logo/cover upload to
`restaurant-public`, plan/cycle/cancel, Daily Post, AI usage metering +
prompt/art library + settings card, branding/CMS/portfolio/docs/support,
member role/grants/status via `set_membership_access`), then reloaded
from the server. Employee documents upload to the private
`employee-documents` bucket and open through 5-minute signed URLs;
identity reveal and salary-file views write access-log rows. Card UI is
disabled in real sessions (no payment connected, nothing stored). Guest
QR menu shows the published Daily Post hero; recipe ingredients load
with the menu for owner/manager/stock roles and sync inside `sync_menu`,
so order completion deducts stock once via `record_consumption`. Demo
tenants stay separate and untouched. See `../app-prototype/README.md`.
