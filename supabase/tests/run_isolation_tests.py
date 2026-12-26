#!/usr/bin/env python3
"""Automated tenant-isolation test for Foodieclicks (replaces the manual
rls_phase*.sql scripts, which only printed counts with 'expect: 0' comments).

Runs all migrations on a throwaway PostgreSQL with a minimal Supabase
stub (auth/storage/roles), seeds restaurants A and B with owner / manager /
cashier / accountant / HR users plus a user with no membership, then asserts
pass/fail per check. Exit code 0 = all passed, 1 = failures listed.

Usage:
  pip install "psycopg[binary]" pgserver
  python3 run_isolation_tests.py            # local throwaway Postgres
  DATABASE_URL=postgres://... python3 run_isolation_tests.py
      # staging only: applies migrations to an EMPTY database.
      # Refuses the production project ref and non-empty databases.
Never point this at production: it creates users/restaurants and rolls
nothing back on a staging database (use a disposable staging project).
"""
import glob
import json
import os
import re
import sys
import uuid

sys.path.insert(0, "/tmp/pgs")  # local tooling fallback; harmless if absent
import psycopg  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
MIGRATIONS = sorted(glob.glob(os.path.join(HERE, "..", "migrations", "*.sql")))
PROD_REF = "tipjdwrkxhmbydqtpyeu"

U = {name: str(uuid.uuid5(uuid.NAMESPACE_DNS, f"fc-iso-{name}"))
     for name in ["ownerA", "managerA", "cashierA", "accountantA", "hrA",
                  "ownerB", "outsider", "invitee"]}
EMAIL = {k: f"{k.lower()}@example.test" for k in U}

results = []


def check(name, fn):
    try:
        ok, detail = fn()
    except Exception as e:  # noqa: BLE001
        ok, detail = False, f"exception: {str(e).splitlines()[0][:200]}"
    results.append((name, ok, detail))
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f"  -- {detail}" if detail else ""))


class DB:
    def __init__(self, conn):
        self.c = conn

    def sql(self, q, params=None):
        if not params and q.lstrip().lower().startswith(("select", "with")) \
                and "%" not in q:
            with self.c.cursor() as cur:
                cur.execute(q)
                return cur.fetchall() if cur.description else []
        if not params:
            # literal SQL via simple-query protocol (migrations contain %
            # operators and multi-statement scripts)
            res = self.c.pgconn.exec_(q.encode())
            if res.status not in (psycopg.pq.ExecStatus.COMMAND_OK,
                                  psycopg.pq.ExecStatus.TUPLES_OK):
                raise psycopg.errors.lookup(res.error_field(
                    psycopg.pq.DiagnosticField.SQLSTATE) or "XX000")(
                    res.error_message.decode(errors="replace"))
            return []
        with self.c.cursor() as cur:
            cur.execute(q, params)
            if cur.description:
                return cur.fetchall()
            return []

    def one(self, q, params=None):
        rows = self.sql(q, params)
        return rows[0][0] if rows else None

    def as_user(self, user):
        """Run subsequent statements as this authenticated user (or anon)."""
        self.c.rollback()
        if user is None:
            self.sql("select set_config('request.jwt.claims', %s, false)",
                     (json.dumps({"role": "anon"}),))
            self.sql("set role anon")
        else:
            self.sql("select set_config('request.jwt.claims', %s, false)",
                     (json.dumps({"sub": U[user], "role": "authenticated"}),))
            self.sql("set role authenticated")

    def as_admin(self):
        self.c.rollback()
        self.sql("reset role")
        self.sql("select set_config('request.jwt.claims', '{}', false)")

    def denied(self, q, params=None):
        """True if statement raises (permission/RLS/RPC guard)."""
        try:
            self.sql(q, params)
            self.c.rollback()
            return False
        except psycopg.Error:
            self.c.rollback()
            return True

    def denied42501(self, q, params=None):
        """True only if statement raises SQLSTATE 42501 (the RPC guard),
        not some later payload/not-found error."""
        try:
            self.sql(q, params)
            self.c.rollback()
            return False
        except psycopg.Error as e:
            self.c.rollback()
            return e.sqlstate == "42501"

    def count(self, q, params=None):
        try:
            n = self.one(q, params)
            self.c.rollback()
            return n
        except psycopg.Error:
            self.c.rollback()
            return -1  # permission denied counts as zero visibility


def main():
    url = os.environ.get("DATABASE_URL")
    server = None
    if url:
        if PROD_REF in url:
            sys.exit("REFUSED: DATABASE_URL points at the production project.")
    else:
        import pgserver
        server = pgserver.get_server("/tmp/fc-isolation-pg")
        url = server.get_uri()
    conn = psycopg.connect(url, autocommit=False)
    db = DB(conn)

    existing = db.one("select count(*) from pg_tables where schemaname='public'")
    if existing and os.environ.get("DATABASE_URL"):
        sys.exit(f"REFUSED: database already has {existing} public tables; "
                 "use an empty staging database.")
    if existing:  # local throwaway: reset
        db.sql("drop schema public cascade; create schema public; "
               "drop schema if exists auth cascade; "
               "drop schema if exists storage cascade; "
               "drop schema if exists extensions cascade")
        conn.commit()

    db.sql(open(os.path.join(HERE, "isolation_bootstrap_local.sql")).read())
    conn.commit()
    for path in MIGRATIONS:
        sql_text = open(path).read()
        if not os.environ.get("DATABASE_URL"):
            # local stub provides pgcrypto functions; see bootstrap file
            sql_text = sql_text.replace(
                "create extension if not exists pgcrypto with schema extensions;",
                "-- pgcrypto stubbed locally")
        db.sql(sql_text)
        conn.commit()
    print(f"applied {len(MIGRATIONS)} migrations")

    # ---- seed users + restaurants A/B through the real RPCs -------------
    for name, uid in U.items():
        db.sql("insert into auth.users (id, email) values (%s, %s)",
               (uid, EMAIL[name]))
    conn.commit()

    def make_restaurant(owner, name, slug):
        db.as_user(owner)
        rid = db.one("select (public.create_restaurant(%s, %s)).id", (name, slug))
        conn.commit()
        return str(rid)

    A = make_restaurant("ownerA", "Isolation A", "iso-a")
    B = make_restaurant("ownerB", "Isolation B", "iso-b")

    db.as_admin()
    db.sql("insert into public.subscriptions (restaurant_id, plan_id, cycle, status) "
           "values (%s, 'pro', 'monthly', 'active') "
           "on conflict (restaurant_id) do update set plan_id='pro'", (A,))
    conn.commit()
    db.as_admin()
    for user, role in [("managerA", "manager"), ("cashierA", "cashier"),
                       ("accountantA", "accountant"), ("hrA", "hr_manager")]:
        db.sql("insert into public.memberships (restaurant_id, user_id, role, status) "
               "values (%s, %s, %s, 'active')", (A, U[user], role))
    # employee with salary + passport in A; a stock item + supplier in A
    db.sql("insert into public.employees (restaurant_id, name, salary, passport_no) "
           "values (%s, 'Secret Employee', 7777, 'P-SECRET-1')", (A,))
    emp_id = str(db.one("select id from public.employees where restaurant_id=%s", (A,)))
    db.sql("insert into storage.objects (bucket_id, name) values "
           "('employee-documents', %s)", (f"{A}/{emp_id}/passport.pdf",))
    conn.commit()

    # owner A publishes a menu with one dish (for guest-order checks)
    db.as_user("ownerA")
    menu = db.one(
        "select public.sync_menu(%s, %s::jsonb)", (A, json.dumps({
            "settings": {"currency": "AED", "vat_rate": 5, "vat_inclusive": True,
                         "service_rate": 0, "ordering_enabled": True,
                         "table_ordering": True, "pickup_pay_first": False},
            "categories": [{"name_en": "Mains", "name_ar": "الرئيسية",
                            "is_active": True, "sort_order": 0}],
            "items": [{"category_index": 0, "name_en": "Fish", "name_ar": "سمك",
                       "price": 55, "is_available": True, "options": []}]})))
    item_id = menu["items"][0]["id"]
    conn.commit()

    tables = [r[0] for r in db.sql(
        "select tablename from pg_tables where schemaname='public' order by 1")]
    db.as_admin()
    rls_off = [r[0] for r in db.sql(
        "select tablename from pg_tables where schemaname='public' "
        "and not rowsecurity")]
    check("RLS enabled on every public table",
          lambda: (not rls_off, f"{len(tables)} tables, RLS off: {rls_off}"))

    # ---- cross-tenant table visibility -----------------------------------
    def cross_table(user, rid):
        db.as_user(user)
        leaked = []
        for t in tables:
            n = db.count(f"select count(*) from public.{t} "
                         f"where restaurant_id = %s", (rid,)) \
                if t not in ("restaurants", "profiles", "platform_admins") else \
                db.count(f"select count(*) from public.{t} where id = %s", (rid,)) \
                if t == "restaurants" else 0
            if n and n > 0:
                leaked.append(t)
            db.as_user(user)
        return leaked

    check("owner B sees zero rows of A in every table",
          lambda: (not cross_table("ownerB", A), str(cross_table("ownerB", A))))
    check("user with no membership sees zero rows of A in every table",
          lambda: (not cross_table("outsider", A), ""))
    check("anon sees zero rows of A in every table",
          lambda: (not cross_table(None, A), ""))

    # ---- cross-tenant RPCs ------------------------------------------------
    rpcs = [
        ("get_hr", "select public.get_hr(%s)"),
        ("get_inventory", "select public.get_inventory(%s)"),
        ("get_inventory_accounting", "select public.get_inventory_accounting(%s)"),
        ("get_menu_orders", "select public.get_menu_orders(%s)"),
        ("get_workspace", "select public.get_workspace(%s)"),
        ("list_restaurant_members", "select public.list_restaurant_members(%s)"),
    ]
    for user in ["ownerB", "outsider"]:
        for name, q in rpcs:
            def run(user=user, q=q):
                db.as_user(user)
                try:
                    val = db.one(q, (A,))
                    conn.rollback()
                    empty = val in (None, [], {}) or (
                        isinstance(val, dict) and not any(
                            v for k, v in val.items()
                            if k not in ("permissions", "alerts", "counts")))
                    return empty, f"returned {str(val)[:120]}" if not empty else ""
                except psycopg.Error:
                    conn.rollback()
                    return True, "denied"
            check(f"{user} cannot read A via {name}", run)

    # ---- cross-tenant write RPCs ------------------------------------------
    writes = [
        ("sync_menu", "select public.sync_menu(%s, '{}'::jsonb)"),
        ("upsert_employee", "select public.upsert_employee(%s, '{}'::jsonb)"),
        ("create_staff_invite",
         "select public.create_staff_invite(%s, 'x@example.test', 'manager')"),
    ]
    for user in ["ownerB", "outsider", "cashierA"]:
        for name, q in writes:
            check(f"{user} cannot write A via {name}",
                  lambda u=user, q=q: (db.as_user(u) or db.denied(q, (A,)), ""))

    # ---- salary / identity redaction without grant ------------------------
    def hr_payload(user):
        db.as_user(user)
        val = db.one("select public.get_hr(%s)", (A,))
        conn.rollback()
        return val

    def salary_hidden(user):
        try:
            payload = hr_payload(user)
        except psycopg.Error:
            conn.rollback()
            return True, "denied"
        text = json.dumps(payload or {})
        return ("7777" not in text and "P-SECRET-1" not in text), text[:160]

    for user in ["managerA", "cashierA", "accountantA"]:
        check(f"{user} (no salaryDetails grant) sees no salary/passport",
              lambda u=user: salary_hidden(u))
    check("owner A does see salary (positive control)",
          lambda: ("7777" in json.dumps(hr_payload("ownerA") or {}), ""))
    check("direct select on employees denied for managerA",
          lambda: (db.as_user("managerA") or db.denied(
              "select salary from public.employees"), ""))

    # ---- self role escalation ---------------------------------------------
    def self_escalate():
        db.as_user("cashierA")
        mid = None
        db.as_admin()
        mid = str(db.one("select id from public.memberships "
                         "where restaurant_id=%s and user_id=%s", (A, U["cashierA"])))
        db.as_user("cashierA")
        rpc = db.denied("select public.set_membership_access(%s, 'owner')", (mid,))
        db.as_user("cashierA")
        direct = db.count("update public.memberships set role='owner' "
                          "where id=%s returning 1", (mid,)) in (0, -1)
        db.as_admin()
        role = db.one("select role from public.memberships where id=%s", (mid,))
        return rpc and direct and role == "cashier", f"role now {role}"
    check("cashier cannot promote self to owner (RPC or direct update)",
          self_escalate)

    check("outsider cannot insert own membership into A",
          lambda: (db.as_user("outsider") or db.denied(
              "insert into public.memberships (restaurant_id, user_id, role) "
              "values (%s, %s, 'owner')", (A, U["outsider"])), ""))

    # ---- invite redeemed with wrong email ---------------------------------
    def invite_wrong_email():
        db.as_user("ownerA")
        invite = db.one("select public.create_staff_invite(%s, %s, 'manager')",
                        (A, EMAIL["invitee"]))
        conn.commit()
        token = invite[1] if isinstance(invite, tuple) else None
        if not token:
            db.as_admin()
            return False, f"no token in invite result: {str(invite)[:120]}"
        db.as_user("outsider")
        wrong = db.denied("select public.accept_staff_invite(%s)", (token,))
        db.as_user("invitee")
        try:
            db.one("select (public.accept_staff_invite(%s)).role", (token,))
            conn.commit()
            right = True
        except psycopg.Error:
            conn.rollback()
            right = False
        return wrong and right, f"wrong-email denied={wrong}, invitee ok={right}"
    check("invite cannot be accepted with a different email", invite_wrong_email)

    # ---- employee document in another tenant's folder ----------------------
    def doc_cross():
        db.as_user("ownerB")
        seen = db.count("select count(*) from storage.objects "
                        "where bucket_id='employee-documents' and name like %s",
                        (f"{A}/%",))
        db.as_user("ownerB")
        wrote = not db.denied(
            "insert into storage.objects (bucket_id, name) "
            "values ('employee-documents', %s)", (f"{A}/evil.pdf",))
        conn.rollback()
        return seen in (0, -1) and not wrote, f"seen={seen} wrote={wrote}"
    check("owner B cannot read/write A's employee-document folder", doc_cross)

    def doc_hr_ok():
        db.as_user("hrA")
        seen = db.count("select count(*) from storage.objects "
                        "where bucket_id='employee-documents' and name like %s",
                        (f"{A}/%",))
        return seen == 1, f"hrA sees {seen}"
    check("HR of A can read A's employee documents (positive control)", doc_hr_ok)


    # ---- direct member_role guards (migration 010) ------------------------
    # Functions that checked member_role() directly (not via can_* helpers):
    # NULL for non-members used to slip past "if ... not in (...) then raise".
    direct = [
        ("reopen_day", "select public.reopen_day(%s, date '2026-01-01', 'x')"),
        ("delete_trashed_record", "select public.delete_trashed_record(%s, 'nope')"),
        ("upsert_order_accounting", "select public.upsert_order_accounting(%s, '{}'::jsonb)"),
        ("remove_order_accounting", "select public.remove_order_accounting(%s, 'nope')"),
        ("upsert_money_source", "select public.upsert_money_source(%s, '{}'::jsonb)"),
        ("delete_money_source", "select public.delete_money_source(%s, 'nope')"),
        ("decide_adjustment", "select public.decide_adjustment(%s, 'nope', true)"),
        ("record_consumption", "select public.record_consumption(%s, '{}'::jsonb)"),
        ("save_daily_post", "select public.save_daily_post(%s, '{}'::jsonb)"),
        ("save_ai_settings", "select public.save_ai_settings(%s, '{}'::jsonb)"),
        ("record_ai_usage", "select public.record_ai_usage(%s, 'assistant', 1)"),
        ("save_ai_library", "select public.save_ai_library(%s, '{}'::jsonb)"),
        ("save_restaurant_settings", "select public.save_restaurant_settings(%s, '{}'::jsonb)"),
    ]
    for user in ["ownerB", "outsider"]:
        for name, q in direct:
            check(f"{user} (non-member of A) denied 42501 by {name}",
                  lambda u=user, q=q: (db.as_user(u) or db.denied42501(q, (A,)), ""))
    # lower role inside A: cashier is allowed order-accounting/consumption,
    # so only the functions above his role are asserted denied
    cashier_denied = [d for d in direct if d[0] not in
                      ("upsert_order_accounting", "remove_order_accounting",
                       "record_consumption")]
    for name, q in cashier_denied:
        check(f"cashierA (lower role) denied 42501 by {name}",
              lambda q=q: (db.as_user("cashierA") or db.denied42501(q, (A,)), ""))
    for name, q in [d for d in direct if d[0] in ("reopen_day", "decide_adjustment")]:
        check(f"managerA (not owner) denied 42501 by {name}",
              lambda q=q: (db.as_user("managerA") or db.denied42501(q, (A,)), ""))
    check("ownerA passes reopen_day guard (fails later: no closing)",
          lambda: (db.as_user("ownerA") or not db.denied42501(
              "select public.reopen_day(%s, date '2026-01-01', 'x')", (A,)), ""))
    check("can_view_inventory(unknown restaurant) is false, not null",
          lambda: (db.as_user("outsider") or db.one(
              "select public.can_view_inventory("
              "'00000000-0000-0000-0000-000000000000')") is False, ""))

    # ---- guest order on unpublished menu -----------------------------------
    def guest_unpublished():
        db.as_admin()
        db.sql("update public.restaurants set is_published=false where id=%s", (A,))
        conn.commit()
        db.as_user(None)
        menu_null = db.one("select public.get_public_menu('iso-a') is null")
        conn.rollback()
        db.as_user(None)
        order_denied = db.denied(
            "select public.place_guest_order('iso-a', %s::jsonb)",
            (json.dumps([{"item_id": item_id, "qty": 1}]),))
        return bool(menu_null) and order_denied, \
            f"menu hidden={menu_null}, order denied={order_denied}"
    check("guest cannot see/order from unpublished menu", guest_unpublished)

    def guest_published_priced_by_server():
        db.as_admin()
        db.sql("update public.restaurants set is_published=true where id=%s", (A,))
        conn.commit()
        db.as_user(None)
        order = db.one("select public.place_guest_order('iso-a', %s::jsonb, 'dine_in', 5)",
                       (json.dumps([{"item_id": item_id, "qty": 2,
                                     "price": 1}]),))
        conn.commit()
        total = float((order or {}).get("total", 0))
        return total == 110.0, f"total={total} (client-sent price 1 ignored)"
    check("guest order total recomputed on server", guest_published_priced_by_server)


    # ---- accounting accuracy phase 1: parity + real order -------------
    def accounting_parity():
        import subprocess
        db.as_admin()
        stock_id = str(db.one(
            "insert into public.stock_items (restaurant_id, client_ref, name, unit, qty, avg_cost, threshold) "
            "values (%s,'parity-stock','Parity stock','kg',10,99,20) returning id", (A,)))
        fixture = [
            ("revenue",3580,"paid",0,None,0), ("revenue",1050,"paid",0,"exempt",0),
            ("revenue",1050,"paid",50,"inclusive",0), ("expense",340,"paid",0,None,16.19),
            ("salary",1000,"paid",0,None,0), ("supplierPayment",500,"paid",0,None,23.81),
            ("advance",200,"outstanding",0,None,0), ("advanceRepayment",100,"paid",0,None,0)]
        for i,(typ,amt,status,vat,treat,input_vat) in enumerate(fixture):
            db.sql("insert into public.accounting_records (restaurant_id,client_ref,record_type,record_date,title,amount,method,status,vat_amount,vat_treatment,input_vat_amount) "
                   "values (%s,%s,%s,'2026-11-15','Parity',%s,'cash',%s,%s,%s,%s)",
                   (A,f"parity-{i}",typ,amt,status,vat,treat,input_vat))
        db.sql("insert into public.stock_movements (restaurant_id,client_ref,stock_item_id,movement_date,movement_type,qty,status,unit_cost_at_time) "
               "values (%s,'parity-out',%s,'2026-11-15','out',2,'applied',3.25)", (A,stock_id))
        conn.commit(); db.as_user("ownerA")
        sql = db.one("select public.accounting_summary(%s,'2026-11',100)", (A,))
        conn.commit()
        records=[{"id":f"parity-{i}","type":t,"date":"2026-11-15","amount":a,"status":st,
                  "method":"cash","vatAmount":v,"vatTreatment":tr,"inputVatAmount":iv}
                 for i,(t,a,st,v,tr,iv) in enumerate(fixture)]
        js_records=json.dumps(records)
        script=f"""
const {{T}}=require(process.argv[1]);
T.tenantId='crispy'; T.O().records={js_records};
T.O().stock=[{{id:'parity-stock',qty:10,cost:99,threshold:20}}];
T.O().movements=[{{id:'parity-out',stockId:'parity-stock',date:'2026-11-15',type:'out',qty:2,unitCostAtTime:3.25}}];
T.R().items=[{{id:'dish',available:true,recipeIngredients:[]}}];
T.R().settings.vatRate=5;
const pc=T.primeCost(T.O().records);
console.log(JSON.stringify({{netSales:pc.netSales,foodCost:pc.food,labourCost:pc.labour,
 outputVat:pc.vat,inputVat:pc.inputVat,vatLiability:pc.vatLiability,
 operatingProfit:T.operatingNet(T.O().records),cashClosing:T.cashClosing(T.O().records,100),
 dishesWithoutRecipe:pc.dishesWithoutRecipe,lowStockCount:pc.lowStockCount,soldOutCount:pc.soldOutCount}}));
"""
        harness=None
        for cand in [os.path.join(HERE,"..","..","tests","harness.cjs"),
                     os.path.join(HERE,"..","..","app-pages","tests","harness.cjs")]:
            if os.path.exists(cand): harness=os.path.abspath(cand);break
        env=dict(os.environ)
        if os.path.isdir("/tmp/fc-test-deps/node_modules"):
            env["NODE_PATH"]="/tmp/fc-test-deps/node_modules"
        out=subprocess.run(["node","-e",script,harness],capture_output=True,text=True,env=env,timeout=120)
        if out.returncode: return False, "node parity failed: "+out.stderr[-300:]
        js=json.loads(out.stdout.strip().splitlines()[-1])
        fields=["netSales","foodCost","labourCost","outputVat","inputVat","vatLiability","operatingProfit","dishesWithoutRecipe","lowStockCount","soldOutCount"]
        diffs={f:(sql.get(f),js.get(f)) for f in fields if abs(float(sql.get(f,0))-float(js.get(f,0)))>0.004}
        cash_sql=sql["cashClosing"]; cash_js=js["cashClosing"]
        for f in ["moneyIn","moneyOut","netCash","expected"]:
            if abs(float(cash_sql[f])-float(cash_js[f]))>0.004: diffs[f]=(cash_sql[f],cash_js[f])
        return not diffs, f"diffs={diffs} sql={sql} js={js}"
    check("demo/SQL accounting parity to the cent", accounting_parity)

    def manual_vat_treatment():
        db.as_user("ownerA")
        denied=db.denied("select public.upsert_accounting_record(%s,%s::jsonb)",
            (A,json.dumps({"id":"vat-missing","type":"revenue","date":"2026-11-16","title":"Missing","amount":105,"method":"cash","status":"paid"})))
        conn.commit(); db.as_user("ownerA")
        db.one("select public.upsert_accounting_record(%s,%s::jsonb)",
            (A,json.dumps({"id":"vat-inclusive","type":"revenue","date":"2026-11-16","title":"Inclusive","amount":105,"method":"cash","status":"paid","vatTreatment":"inclusive"})))
        conn.commit(); db.as_admin()
        vat=float(db.one("select vat_amount from public.accounting_records where restaurant_id=%s and client_ref='vat-inclusive'",(A,)))
        return denied and vat==5.0, f"missing denied={denied} computed vat={vat}"
    check("manual revenue requires VAT treatment and defaults inclusive VAT", manual_vat_treatment)

    def real_order_accounting():
        db.as_admin()
        stock_id=str(db.one("select id from public.stock_items where restaurant_id=%s and client_ref='parity-stock'",(A,)))
        before_qty=float(db.one("select qty from public.stock_items where id=%s",(stock_id,)))
        db.as_user(None)
        order=db.one("select public.place_guest_order('iso-a',%s::jsonb,'dine_in',7)",
                     (json.dumps([{"item_id":item_id,"qty":2}]),)); conn.commit()
        db.as_user("ownerA")
        before=db.one("select public.accounting_summary(%s,null,0)",(A,)); month=before["month"]; conn.commit()
        db.as_user("ownerA")
        db.one("select public.upsert_order_accounting(%s,%s::jsonb)",(A,json.dumps({
            "id":f"order-{order['order_number']}","orderRef":order["id"],
            "title":f"QR order #{order['order_number']}","amount":order["total"],
            "vatAmount":order["vat_amount"],"serviceAmount":order["service_amount"],"method":"cash"})))
        db.one("select public.record_consumption(%s,%s::jsonb)",(A,json.dumps({
            "id":f"order-out-{order['order_number']}","stockId":"parity-stock","qty":1,
            "orderId":order["id"],"kind":"deduction"})))
        after=db.one("select public.accounting_summary(%s,%s,0)",(A,month)); conn.commit()
        db.as_admin()
        after_qty=float(db.one("select qty from public.stock_items where id=%s",(stock_id,)))
        snap=float(db.one("select unit_cost_at_time from public.stock_movements where restaurant_id=%s and client_ref=%s",
                          (A,f"order-out-{order['order_number']}")))
        ok=(abs((after["netSales"]-before["netSales"])-(order["total"]-order["vat_amount"]))<0.01
            and abs((after["outputVat"]-before["outputVat"])-order["vat_amount"])<0.01
            and abs((after["foodCost"]-before["foodCost"])-snap)<0.01
            and before_qty-after_qty==1 and snap==99)
        return ok, f"order={order} before={before} after={after} qty {before_qty}->{after_qty} snapshot={snap}"
    check("real order revenue/VAT/stock/accounting agree", real_order_accounting)


    # ---- plan split enforcement (migration 016, approved 2026-12-25) -----
    def set_plan(plan):
        db.as_admin()
        db.sql("update public.subscriptions set plan_id=%s "
               "where restaurant_id=%s", (plan, A))
        conn.commit()

    def plan_case(plan, name, fn):
        def run():
            set_plan(plan)
            try:
                return fn()
            finally:
                set_plan("pro")
        check(f"plan {plan}: {name}", run)

    def emenu_guest():
        db.as_user(None)
        menu = db.one("select public.get_public_menu('iso-a')")
        conn.rollback()
        db.as_user(None)
        denied = db.denied42501(
            "select public.place_guest_order('iso-a', %s::jsonb, 'dine_in', 5)",
            (json.dumps([{"item_id": item_id, "qty": 1}]),))
        return (bool(menu) and menu.get("orders_enabled") is False and denied,
                f"menu loads={bool(menu)} orders_enabled={menu and menu.get('orders_enabled')} order denied={denied}")
    plan_case("emenu", "guest menu loads, ordering off and rejected", emenu_guest)

    def emenu_owner():
        db.as_user("ownerA")
        payload = db.one("select public.get_menu_orders(%s)", (A,))
        conn.rollback()
        checks = [payload.get("orders") == [] and bool(payload.get("menu"))]
        for q in ["select public.accounting_summary(%s, null, 0)",
                  "select public.get_inventory(%s)",
                  "select public.record_ai_usage(%s, 'assistant', 1)"]:
            db.as_user("ownerA")
            checks.append(db.denied42501(q, (A,)))
        db.as_user("ownerA")
        hr = db.one("select public.get_hr(%s)", (A,))
        conn.rollback()
        checks.append(hr.get("employees") == [])
        db.as_user("ownerA")
        checks.append(db.denied42501(
            "select public.save_daily_post(%s, %s::jsonb)",
            (A, json.dumps({"dailyPost": {"published": True,
                                           "headline": "item"}}))))
        return all(checks), f"checks={checks}"
    plan_case("emenu", "owner: menu only, orders/accounting/stock/HR/AI/Daily Post gated",
              emenu_owner)

    def owner_cannot_self_activate():
        db.as_user("ownerA")
        denied = db.denied42501(
            "select public.set_subscription(%s, %s::jsonb)",
            (A, json.dumps({"planId": "pro", "cycle": "yearly",
                            "cancelAtPeriodEnd": False})))
        db.as_user("managerA")
        mgr_denied = db.denied42501(
            "select public.request_plan_change(%s, %s::jsonb)",
            (A, json.dumps({"kind": "plan_change", "planId": "pro",
                            "cycle": "monthly"})))
        db.as_user("ownerA")
        out = db.one("select public.request_plan_change(%s, %s::jsonb)",
                     (A, json.dumps({"kind": "plan_change", "planId": "menu",
                                     "cycle": "yearly"})))
        conn.commit()
        db.as_admin()
        plan_now = db.one("select plan_id from public.subscriptions "
                          "where restaurant_id=%s", (A,))
        events = db.one("select count(*) from public.subscription_events "
                        "where restaurant_id=%s and "
                        "event_type='plan_change_requested' and to_plan='menu'",
                        (A,))
        return (denied and mgr_denied and out.get("requested") is True
                and plan_now == "emenu" and events >= 1,
                f"self-activate denied={denied} manager denied={mgr_denied} "
                f"request={out} plan still={plan_now} events={events}")
    plan_case("emenu", "owner requests only; activation is not self-serve",
              owner_cannot_self_activate)

    def menu_plan():
        db.as_user(None)
        menu = db.one("select public.get_public_menu('iso-a')")
        conn.rollback()
        checks = [menu.get("orders_enabled") is True]
        db.as_user("ownerA")
        checks.append(db.denied42501(
            "select public.accounting_summary(%s, null, 0)", (A,)))
        db.as_user("ownerA")
        checks.append(db.denied42501(
            "select public.record_ai_usage(%s, 'assistant', 1)", (A,)))
        return all(checks), f"checks={checks}"
    plan_case("menu", "orders + Daily Post on, accounting/AI off", menu_plan)

    def growth_plan():
        checks = []
        db.as_user("ownerA")
        checks.append(db.one("select public.accounting_summary(%s, null, 0)",
                             (A,)) is not None)
        conn.rollback()
        db.as_user("ownerA")
        checks.append(db.one("select public.get_inventory(%s)", (A,)) is not None)
        conn.rollback()
        for q in ["select public.record_ai_usage(%s, 'assistant', 1)",
                  "select public.save_ai_settings(%s, '{}'::jsonb)",
                  "select public.save_ai_library(%s, '{}'::jsonb)",
                  "select public.save_restaurant_settings(%s, '{}'::jsonb)"]:
            db.as_user("ownerA")
            checks.append(db.denied42501(q, (A,)))
        return all(checks), f"checks={checks}"
    plan_case("growth", "accounting/stock/HR on, AI + admin off", growth_plan)

    def pro_plan():
        db.as_user("ownerA")
        out = db.one("select public.record_ai_usage(%s, 'assistant', 1)", (A,))
        conn.commit()
        return out is not None and out.get("used", 0) >= 1, f"ai usage={out}"
    plan_case("pro", "AI tools on", pro_plan)

    def admin_activates():
        db.as_admin()
        db.sql("insert into public.platform_admins (user_id) values (%s) "
               "on conflict do nothing", (U["ownerB"],))
        conn.commit()
        try:
            db.as_user("ownerB")  # platform admin, not a member of A
            out = db.one("select public.set_subscription(%s, %s::jsonb)",
                         (A, json.dumps({"planId": "growth",
                                         "cycle": "monthly",
                                         "cancelAtPeriodEnd": False})))
            conn.commit()
            return out.get("planId") == "growth", f"activated={out}"
        finally:
            db.as_admin()
            db.sql("delete from public.platform_admins where user_id=%s",
                   (U["ownerB"],))
            conn.commit()
            set_plan("pro")
    check("platform admin activates a plan change (owner cannot)",
          admin_activates)

    # ---- platform-admin board RPCs (migration 017) ---------------------
    def admin_board():
        # owner A files a fresh request for the board to decide
        db.as_user("ownerA")
        db.one("select public.request_plan_change(%s, %s::jsonb)",
               (A, json.dumps({"kind": "plan_change", "planId": "growth",
                               "cycle": "yearly"})))
        conn.commit()
        # non-admins (owner, outsider) are rejected with 42501 everywhere
        denied = []
        for user in ["ownerA", "outsider"]:
            for q, params in [
                    ("select public.admin_list_restaurants()", None),
                    ("select public.admin_list_plan_requests()", None),
                    ("select public.admin_decide_plan_request(%s, 'approved')",
                     (str(uuid.uuid4()),))]:
                db.as_user(user)
                denied.append(db.denied42501(q, params))
        db.as_admin()
        db.sql("insert into public.platform_admins (user_id) values (%s) "
               "on conflict do nothing", (U["ownerB"],))
        conn.commit()
        try:
            db.as_user("ownerB")  # platform admin
            rests = db.one("select public.admin_list_restaurants()")
            conn.rollback()
            row_a = next((r for r in rests if r["slug"] == "iso-a"), None)
            db.as_user("ownerB")
            reqs = db.one("select public.admin_list_plan_requests()")
            conn.rollback()
            req = next((r for r in reqs
                        if r["restaurantId"] == str(A)
                        and r["kind"] == "plan_change"
                        and r["toPlan"] == "growth"), None)
            ok_list = bool(row_a and row_a["ownerEmail"] == EMAIL["ownerA"]
                           and row_a["planId"] and req
                           and req["currentPlanId"] == "pro")
            # approve: plan activates, request handled, audit written
            db.as_user("ownerB")
            out = db.one(
                "select public.admin_decide_plan_request(%s, 'approved')",
                (req["id"],))
            conn.commit()
            db.as_admin()
            plan_now = db.one("select plan_id from public.subscriptions "
                              "where restaurant_id=%s", (A,))
            handled = db.one(
                "select decision from public.subscription_events "
                "where id=%s", (req["id"],))
            audit_n = db.one(
                "select count(*) from public.audit_log "
                "where restaurant_id=%s "
                "and action='subscription.request_approved'", (A,))
            # deciding twice is refused; pending list no longer shows it
            db.as_user("ownerB")
            twice = db.denied(
                "select public.admin_decide_plan_request(%s, 'approved')",
                (req["id"],))
            db.as_user("ownerB")
            reqs2 = db.one("select public.admin_list_plan_requests()")
            conn.rollback()
            gone = all(r["id"] != req["id"] for r in reqs2)
            # reject flow: cancel request rejected, subscription untouched
            db.as_user("ownerA")
            db.one("select public.request_plan_change(%s, %s::jsonb)",
                   (A, json.dumps({"kind": "cancel"})))
            conn.commit()
            db.as_user("ownerB")
            reqs3 = db.one("select public.admin_list_plan_requests()")
            conn.rollback()
            cancel_req = next((r for r in reqs3
                               if r["restaurantId"] == str(A)
                               and r["kind"] == "cancel"), None)
            db.as_user("ownerB")
            db.one("select public.admin_decide_plan_request(%s, 'rejected')",
                   (cancel_req["id"],))
            conn.commit()
            db.as_admin()
            cancel_flag = db.one(
                "select cancel_at_period_end from public.subscriptions "
                "where restaurant_id=%s", (A,))
            ok = (all(denied) and ok_list
                  and out.get("decision") == "approved"
                  and plan_now == "growth" and handled == "approved"
                  and audit_n >= 1 and twice and gone
                  and cancel_flag is False)
            return ok, (f"denied={denied} list={ok_list} plan={plan_now} "
                        f"handled={handled} audit={audit_n} twice={twice} "
                        f"gone={gone} cancel_flag={cancel_flag}")
        finally:
            db.as_admin()
            db.sql("delete from public.platform_admins where user_id=%s",
                   (U["ownerB"],))
            conn.commit()
            set_plan("pro")
    check("admin board: non-admin 42501, list/approve/reject + audit",
          admin_board)

    # ---- admin board v2 (migration 018) --------------------------------
    def admin_board_v2():
        denied = []
        for user in ["ownerA", "outsider"]:
            for q, params in [
                    ("select public.admin_overview()", None),
                    ("select public.admin_list_new_users(10)", None),
                    ("select public.admin_audit_log(10)", None),
                    ("select public.admin_set_restaurant_suspended"
                     "(%s, true, 'x')", (A,))]:
                db.as_user(user)
                denied.append(db.denied42501(q, params))
        db.as_admin()
        db.sql("insert into public.platform_admins (user_id) values (%s) "
               "on conflict do nothing", (U["ownerB"],))
        db.sql("update public.restaurants set is_published=true "
               "where id=%s", (A,))
        conn.commit()
        try:
            db.as_user("ownerB")  # platform admin
            ov = db.one("select public.admin_overview()")
            conn.rollback()
            db.as_user("ownerB")
            users = db.one("select public.admin_list_new_users(50)")
            conn.rollback()
            db.as_user("ownerB")
            rests = db.one("select public.admin_list_restaurants()")
            conn.rollback()
            row_a = next((r for r in rests if r["slug"] == "iso-a"), None)
            ok_counters = (ov["totalRestaurants"] >= 2
                           and ov["publishedRestaurants"] >= 1
                           and "newSignupsWeek" in ov
                           and "restaurantsWithoutMenu" in ov
                           and "aiUnitsThisMonth" in ov
                           and any(u["email"] == EMAIL["ownerA"]
                                   for u in users)
                           and row_a is not None
                           and "menuItems" in row_a
                           and "lastActivityAt" in row_a
                           and "aiUnitsThisMonth" in row_a)
            # suspend: guest menu + guest order blocked server-side
            db.as_user("ownerB")
            out = db.one("select public.admin_set_restaurant_suspended"
                         "(%s, true, 'test suspension')", (A,))
            conn.commit()
            db.as_user("outsider")
            menu_null = db.one(
                "select public.get_public_menu('iso-a') is null")
            conn.rollback()
            db.as_user("outsider")
            order_denied = db.denied(
                "select public.place_guest_order('iso-a', %s::jsonb)",
                (json.dumps([{"item_id": item_id, "qty": 1}]),))
            # audit log shows the suspension with the admin actor
            db.as_user("ownerB")
            log = db.one("select public.admin_audit_log(50)")
            conn.rollback()
            ok_audit = any(e["action"] == "restaurant.suspended"
                           and e["actorEmail"] == EMAIL["ownerB"]
                           for e in log)
            # reactivate: guest menu back
            db.as_user("ownerB")
            db.one("select public.admin_set_restaurant_suspended"
                   "(%s, false, null)", (A,))
            conn.commit()
            db.as_user("outsider")
            menu_back = db.one(
                "select public.get_public_menu('iso-a') is not null")
            conn.rollback()
            ok = (all(denied) and ok_counters
                  and out.get("suspendedAt") is not None
                  and menu_null and order_denied and ok_audit
                  and menu_back)
            return ok, (f"denied={denied} counters={ok_counters} "
                        f"menu_null={menu_null} order_denied={order_denied} "
                        f"audit={ok_audit} menu_back={menu_back}")
        finally:
            db.as_admin()
            db.sql("update public.restaurants set suspended_at=null, "
                   "suspended_by=null, suspension_reason=null where id=%s",
                   (A,))
            db.sql("delete from public.platform_admins where user_id=%s",
                   (U["ownerB"],))
            conn.commit()
    check("admin board v2: counters/users/audit, suspend blocks guest",
          admin_board_v2)


    # ---- demo entry counter (migration 019) ----------------------------
    # Deliberate anon RPC: counts an anonymous demo entry, stores no
    # personal data, table itself stays closed, rate limit caps abuse,
    # admin_overview reports today/week to platform admins only.
    def demo_counter():
        db.as_admin()
        db.sql("delete from public.demo_entries")
        conn.commit()
        # anon can record; source is coerced to the whitelist
        db.as_user(None)
        ok1 = db.one("select public.record_demo_entry('login')")
        conn.commit()
        db.as_user(None)
        ok2 = db.one("select public.record_demo_entry('evil<script>')")
        conn.commit()
        # table itself: no direct read/write for anon or authenticated
        db.as_user(None)
        anon_read = db.denied("select count(*) from public.demo_entries")
        db.as_user("ownerA")
        auth_read = db.denied("select count(*) from public.demo_entries")
        db.as_user(None)
        anon_insert = db.denied(
            "insert into public.demo_entries (source) values (%s)",
            ("login",))
        # columns carry no personal data
        db.as_admin()
        cols = [r[0] for r in db.sql(
            "select column_name from information_schema.columns "
            "where table_schema='public' and table_name='demo_entries' "
            "order by 1")]
        rows = db.sql("select source from public.demo_entries order by id")
        conn.commit()
        # rate limit: seed 30 entries in the last minute, next is refused
        db.as_admin()
        db.sql("insert into public.demo_entries (source) "
               "select 'login' from generate_series(1,30)")
        conn.commit()
        db.as_user(None)
        capped = db.one("select public.record_demo_entry('login')")
        conn.commit()
        db.as_admin()
        total = db.one("select count(*) from public.demo_entries")
        conn.commit()
        # admin overview counters (platform admin only)
        db.as_admin()
        db.sql("insert into public.platform_admins (user_id) values (%s) "
               "on conflict do nothing", (U["ownerB"],))
        conn.commit()
        try:
            db.as_user("ownerB")
            ov = db.one("select public.admin_overview()")
            conn.rollback()
            db.as_user("ownerA")
            non_admin = db.denied42501("select public.admin_overview()")
        finally:
            db.as_admin()
            db.sql("delete from public.platform_admins where user_id=%s",
                   (U["ownerB"],))
            db.sql("delete from public.demo_entries")
            conn.commit()
        ok = (ok1 is True and ok2 is True and anon_read and auth_read
              and anon_insert
              and cols == ["entered_at", "id", "source"]
              and [r[0] for r in rows] == ["login", "login"]
              and capped is False and total == 32
              and ov["demoEntriesToday"] == 32
              and ov["demoEntriesWeek"] == 32 and non_admin)
        return ok, (f"ok={ok1},{ok2} closed={anon_read},{auth_read},"
                    f"{anon_insert} cols={cols} capped={capped} "
                    f"total={total} today={ov.get('demoEntriesToday')} "
                    f"week={ov.get('demoEntriesWeek')}")
    check("demo counter: anon record, closed table, rate limit, admin counts",
          demo_counter)

    # ---- function execute whitelist (2026-12-24 attacker review) --------
    # Supabase default privileges grant EXECUTE to anon/authenticated on
    # every new public function; revoking "from public, anon" leaves the
    # authenticated grant. Internal helpers must not be callable. Any
    # security-definer function executable by authenticated that is not
    # on this whitelist fails the suite. Add new client RPCs here only
    # after confirming they check membership/role themselves.
    AUTHENTICATED_WHITELIST = {
        "accept_staff_invite", "accounting_summary", "adjust_stock",
        "admin_audit_log", "admin_decide_plan_request",
        "admin_list_new_users", "admin_list_plan_requests",
        "admin_list_restaurants", "admin_overview",
        "admin_set_restaurant_suspended",
        "archive_employee", "archive_stock_item", "can_edit_menu",
        "can_identity_details", "can_manage_stock", "can_salary_details",
        "can_supplier_costs", "can_view_accounting", "can_view_hr",
        "can_view_inventory", "can_work_orders", "close_day",
        "correct_accounting_record", "correct_purchase",
        "create_restaurant", "create_staff_invite", "decide_adjustment",
        "delete_employee_document", "delete_employee_note",
        "delete_money_source", "delete_stock_category", "delete_supplier",
        "delete_trashed_record", "get_hr", "get_inventory",
        "get_inventory_accounting", "get_menu_orders", "get_my_context",
        "get_public_menu", "get_workspace", "has_grant", "is_member",
        "is_owner", "is_platform_admin", "list_restaurant_members",
        "log_hr_access", "member_role", "pay_purchase_remaining",
        "place_guest_order", "receive_purchase", "record_ai_usage",
        "record_demo_entry",
        "request_plan_change",
        "record_consumption", "remove_order_accounting", "reopen_day",
        "repay_advance", "restore_accounting_record", "restore_employee",
        "restore_stock_item", "reveal_employee_identity",
        "revoke_staff_invite", "save_ai_library", "save_ai_settings",
        "save_daily_post", "save_menu_theme", "save_ops_settings", "save_profile",
        "save_restaurant_settings", "set_membership_access",
        "set_subscription", "settle_supplier_record",
        "shares_restaurant_with", "storage_restaurant_id", "sync_menu",
        "trash_accounting_record", "update_purchase_notes",
        "upsert_accounting_record", "upsert_employee",
        "upsert_employee_document", "upsert_employee_note",
        "upsert_money_source", "upsert_order_accounting",
        "upsert_stock_category", "upsert_stock_item", "upsert_supplier",
    }

    def function_whitelist():
        db.as_admin()
        rows = db.sql(
            "select p.proname from pg_proc p "
            "join pg_namespace n on n.oid = p.pronamespace "
            "where n.nspname = 'public' and p.prosecdef "
            "and has_function_privilege('authenticated', p.oid, 'execute') "
            "order by 1")
        extra = sorted({r[0] for r in rows} - AUTHENTICATED_WHITELIST)
        return not extra, f"non-whitelisted executable: {extra}"
    check("only whitelisted functions executable by authenticated",
          function_whitelist)

    # rls_auto_enable (migration 013): Supabase-created event-trigger
    # function, not app code. It must never be executable by anon or
    # authenticated (it is deliberately NOT whitelisted above; this
    # explicit check also covers anon, which the whitelist check does
    # not). Absent on a fresh/local database = pass.
    def rls_auto_enable_not_executable():
        db.as_admin()
        rows = db.sql(
            "select has_function_privilege('anon', p.oid, 'execute'), "
            "has_function_privilege('authenticated', p.oid, 'execute') "
            "from pg_proc p "
            "join pg_namespace n on n.oid = p.pronamespace "
            "where n.nspname = 'public' "
            "and p.proname = 'rls_auto_enable'")
        if not rows:
            return True, "absent (local/fresh database)"
        bad = [r for r in rows if r[0] or r[1]]
        return not bad, f"anon/authenticated executable rows: {bad}"
    check("rls_auto_enable not executable by anon/authenticated",
          rls_auto_enable_not_executable)

    # Reverse check (2026-12-24 reviewer follow-up): every RPC the app
    # actually calls must be whitelisted AND still executable by
    # authenticated, so an over-broad revoke cannot silently break a
    # feature. The app calls RPCs two ways in index.html: rpc('name', ...)
    # directly and call('name', ...) via the per-restaurant wrapper that
    # forwards to rpc(name, {p_restaurant_id, ...}). Both literal forms
    # are extracted; the only non-literal rpc(...) sites are the wrapper
    # definitions themselves.
    def app_rpcs_whitelisted_and_executable():
        index_html = os.path.join(HERE, "..", "..", "index.html")
        html = open(index_html, encoding="utf-8", errors="ignore").read()
        called = set(re.findall(
            r"""\b(?:rpc|call)\(\s*['"]([a-z_][a-z0-9_]*)['"]""", html))
        if not called:
            return False, "no rpc()/call() literals found in index.html"
        not_whitelisted = sorted(called - AUTHENTICATED_WHITELIST)
        db.as_admin()
        rows = db.sql(
            "select p.proname from pg_proc p "
            "join pg_namespace n on n.oid = p.pronamespace "
            "where n.nspname = 'public' "
            "and has_function_privilege('authenticated', p.oid, 'execute')")
        executable = {r[0] for r in rows}
        not_executable = sorted(called - executable)
        ok = not not_whitelisted and not not_executable
        detail = (f"{len(called)} app RPCs; not whitelisted: "
                  f"{not_whitelisted}; not executable by authenticated: "
                  f"{not_executable}")
        return ok, detail
    check("every index.html rpc()/call() is whitelisted and executable "
          "by authenticated (reverse check)",
          app_rpcs_whitelisted_and_executable)

    failed = [r for r in results if not r[1]]
    print(f"\n{len(results) - len(failed)}/{len(results)} passed"
          + (f"; FAILED: {[f[0] for f in failed]}" if failed else ""))
    conn.close()
    if server:
        server.cleanup()
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
