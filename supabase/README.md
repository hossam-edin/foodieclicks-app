# Foodieclicks backend — Phase 0–2 (Supabase)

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

Apply either way, once, in order:

1. Supabase CLI: `supabase link --project-ref tipjdwrkxhmbydqtpyeu`
   (asks for DB password interactively), then `supabase db push`.
2. Dashboard SQL editor: paste each file in order and run.

Then run `tests/rls_phase0_1.sql` and `tests/rls_phase2.sql` with two
confirmed test users and check the expected counts.

**Phase 2 apply step (2026-12-22):** migrations 001–003 are already live.
Apply only `202612220004_phase2_menu_orders.sql` (SQL editor paste or
`supabase db push`), then run `tests/rls_phase2.sql`. Until it is applied
the app keeps the labelled sample workspace for menu/orders; after it,
real sessions load/sync the real menu and orders, the owner publishes
from the Menu page, and guests use `https://app.foodieclicks-in.com/?menu=<slug>`.
No new dashboard settings, keys, SMTP or spend are needed for Phase 2.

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

Menu + orders landed in Phase 2 (above). Inventory, accounting and HR
records arrive in Phases 3–6 per `../backend-plan.md`, each with `restaurant_id`, RLS
from `../permissions-matrix.md`, and grant-aware views/RPCs so salary and
supplier-cost fields are omitted server-side, not hidden in the UI.

App auth wired 2026-12-22: sign up/in/reset, `get_my_context` boot, onboarding `create_restaurant`, invite accept/create link, demo separate. Phase 2 UI wired same day: real menu/orders load + `sync_menu` on edit, order status/payment PATCH, owner publish toggle, guest `?menu=<slug>` QR menu + `place_guest_order`, demo slugs still open the labelled demo menu. See `../app-prototype/README.md`.
