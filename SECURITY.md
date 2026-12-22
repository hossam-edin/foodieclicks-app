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
   Auth errors are mapped to friendly EN/AR messages (friendlyError); raw server messages, stack traces and DB connection details are never shown to users. Added 2026-12-22: Content-Security-Policy meta (connect-src limited to self + Supabase project; object-src none; base-uri/form-action self) and Referrer-Policy strict-origin-when-cross-origin. Known limitation: GitHub Pages cannot set custom HTTP headers (HSTS/X-Frame-Options) — revisit if hosting moves.

7. **Security testing before publish — DONE for this phase**
   RLS test scripts in supabase/tests/ (rls_phase0_1.sql, rls_phase2.sql, rollback-safe, two-user cross-tenant checks). Live anon probes above. App test suites green (auth, login-no-demo, session-restore, real-account, menu-orders, hr-privacy, inventory-decisions, accounting, sections, data-flow). Remaining: periodic re-run + external scanner (e.g. OWASP ZAP) before charging clients.

## Open items (decisions, not code gaps)
- **Custom SMTP** for auth emails: built-in Supabase mailer is test-only (tiny cap). Plan: Resend free (3,000/mo) or Zoho ZeptoMail; verify sending subdomain in IONOS DNS, do not touch Zoho MX. Needs Hossam approval to sign up; no spend to start. EN/AR auth email templates at the same time.
- **Backups**: Free plan has no automatic backups and pauses after ~1 week idle. Plan: upgrade Supabase Pro $25/mo before real clients depend on it (daily backups, 7-day retention, never pauses, spend cap) + one backup-restore drill.
- **Final account review** (deferred by Hossam to the end): recovery-code storage confirmation, optional second authenticator, support inbox MFA, re-check tokens/OAuth/audit logs. MFA (Google Authenticator) already enabled, 10/10 recovery codes, email/password only connected, no access tokens/OAuth apps.
- **Legal**: privacy/terms published EN/AR/RU from actual practices; lawyer review before paying clients, especially after licence renewal.
- Phone sign-in for app users would need a paid SMS provider — separate decision.
