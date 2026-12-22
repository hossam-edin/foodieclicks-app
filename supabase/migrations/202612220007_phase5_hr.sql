-- Foodieclicks Phase 5: HR employees, documents, notes, entitlements.
-- Apply AFTER 202612220005 (inventory) and 202612220006 (accounting),
-- BEFORE 202612220008 (daily post / AI / plans / profile / recipes).
-- Approved decisions enforced server-side (permissions-matrix.md):
--   * HR files: owner + HR manager only. Accountant/manager never receive
--     employee rows, even with a grant; they get a document-alert COUNT.
--   * salaryDetails: salary amount/day and named entitlements are OMITTED
--     from RPC payloads without it. Owner/HR hold it by role; anyone else
--     only by owner grant (and still cannot open HR files).
--   * identityDetails: passport/ID numbers are masked in every payload;
--     the full number is returned only by reveal_employee_identity, which
--     writes an access_log row in the same transaction. Salary-detail
--     views are logged via log_hr_access. Logs never contain amounts/IDs.
--   * Employee documents live in the private employee-documents bucket
--     (migration 003: owner/HR only, paths {restaurant_id}/...); this
--     migration stores metadata + storage_path only, never file bytes.
--   * Archive replaces delete: reason required, blocked while an advance
--     is outstanding or entitlements are unsettled, records stay in the
--     numbers, restore returns the employee as 'left' (approved UI).
--   * Entitlements are computed from accounting_records (Phase 4), linked
--     by employee_ref = employees.client_ref (employee_id FK backfilled).
-- No direct client SELECT on HR tables: grant-aware RPCs only, so a
-- tampered client cannot select salary/identity columns around the RPC.

begin;

-- ----------------------------------------------------------------- tables
create table if not exists public.employees (
  id               uuid primary key default gen_random_uuid(),
  restaurant_id    uuid not null references public.restaurants(id) on delete cascade,
  client_ref       text check (client_ref is null or char_length(client_ref) <= 120),
  name             text not null check (char_length(trim(name)) between 1 and 200),
  initials         text not null default '' check (char_length(initials) <= 8),
  job_title        text not null default '' check (char_length(job_title) <= 200),
  department       text not null default '' check (char_length(department) <= 160),
  location         text not null default '' check (char_length(location) <= 200),
  phone            text not null default '' check (char_length(phone) <= 64),
  phone2           text not null default '' check (char_length(phone2) <= 64),
  email            text not null default '' check (char_length(email) <= 200),
  nationality      text not null default '' check (char_length(nationality) <= 120),
  dob              date,
  address          text not null default '' check (char_length(address) <= 400),
  emergency        text not null default '' check (char_length(emergency) <= 400),
  joining_date     date,
  notice_days      integer not null default 30 check (notice_days between 0 and 365),
  expected_leaving date,
  contract_start   date,
  contract_end     date,
  salary           numeric(14,2) not null default 0 check (salary >= 0),
  salary_day       integer not null default 1 check (salary_day between 1 and 31),
  status           text not null default 'active'
                   check (status in ('active','onLeave','left','archived')),
  leave_entitlement numeric(8,2) not null default 30 check (leave_entitlement >= 0),
  leave_taken       numeric(8,2) not null default 0 check (leave_taken >= 0),
  passport_no      text check (passport_no is null or char_length(passport_no) <= 64),
  passport_expiry  date,
  id_number        text check (id_number is null or char_length(id_number) <= 64),
  id_expiry        date,
  -- Small adjusted avatar (512x512 data URL from the approved UI). Served
  -- only inside the owner/HR payload; documents never use this column.
  photo_data       text check (photo_data is null or char_length(photo_data) <= 2000000),
  archived_at      timestamptz,
  archive_reason   text check (archive_reason is null or char_length(archive_reason) <= 500),
  archived_by      uuid references auth.users(id) on delete set null,
  created_by       uuid references auth.users(id) on delete set null,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  unique (id, restaurant_id)
);
create unique index if not exists employees_client_ref_uidx
  on public.employees(restaurant_id, client_ref) where client_ref is not null;
create index if not exists employees_restaurant_idx
  on public.employees(restaurant_id, status);

create table if not exists public.employee_documents (
  id            uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  employee_id   uuid not null,
  client_ref    text check (client_ref is null or char_length(client_ref) <= 120),
  doc_type      text not null default 'otherDoc'
                check (doc_type in ('passport','idResidence','contract','certificate','otherDoc')),
  file_name     text not null check (char_length(trim(file_name)) between 1 and 300),
  expiry_date   date,
  -- Private bucket object path, always {restaurant_id}/... (migration 003
  -- policies already restrict the bucket to owner/HR of that restaurant).
  storage_path  text check (storage_path is null or char_length(storage_path) <= 600),
  mime_type     text check (mime_type is null or char_length(mime_type) <= 120),
  size_bytes    bigint check (size_bytes is null or size_bytes >= 0),
  uploaded_by   uuid references auth.users(id) on delete set null,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (id, restaurant_id),
  foreign key (employee_id, restaurant_id)
    references public.employees(id, restaurant_id) on delete cascade
);
create unique index if not exists employee_documents_client_ref_uidx
  on public.employee_documents(restaurant_id, client_ref) where client_ref is not null;
create index if not exists employee_documents_employee_idx
  on public.employee_documents(employee_id, doc_type);

create table if not exists public.employee_notes (
  id            uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  employee_id   uuid not null,
  client_ref    text check (client_ref is null or char_length(client_ref) <= 120),
  note_type     text not null default 'note'
                check (note_type in ('note','commendation','warning')),
  note_date     date not null default current_date,
  body          text not null check (char_length(trim(body)) between 1 and 2000),
  created_by    uuid references auth.users(id) on delete set null,
  created_at    timestamptz not null default now(),
  unique (id, restaurant_id),
  foreign key (employee_id, restaurant_id)
    references public.employees(id, restaurant_id) on delete cascade
);
create unique index if not exists employee_notes_client_ref_uidx
  on public.employee_notes(restaurant_id, client_ref) where client_ref is not null;
create index if not exists employee_notes_employee_idx
  on public.employee_notes(employee_id, note_date desc);

drop trigger if exists employees_touch on public.employees;
create trigger employees_touch before update on public.employees
  for each row execute function public.touch_updated_at();
drop trigger if exists employee_documents_touch on public.employee_documents;
create trigger employee_documents_touch before update on public.employee_documents
  for each row execute function public.touch_updated_at();

-- Link Phase 4 staff-money records to real employees (employee_ref was
-- text until this phase). Backfill + keep the FK resolved on write.
alter table public.accounting_records
  add column if not exists employee_id uuid;
do $$ begin
  alter table public.accounting_records
    add constraint accounting_records_employee_fk
    foreign key (employee_id, restaurant_id)
    references public.employees(id, restaurant_id) on delete set null;
exception when duplicate_object then null; end $$;
update public.accounting_records r
   set employee_id = e.id
  from public.employees e
 where r.employee_id is null
   and e.restaurant_id = r.restaurant_id
   and r.employee_ref is not null
   and (e.client_ref = r.employee_ref or e.id::text = r.employee_ref);
create index if not exists accounting_records_employee_idx
  on public.accounting_records(employee_id) where employee_id is not null;

create or replace function public.resolve_record_employee()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.employee_ref is not null then
    select e.id into new.employee_id
      from public.employees e
     where e.restaurant_id = new.restaurant_id
       and (e.client_ref = new.employee_ref or e.id::text = new.employee_ref)
     limit 1;
  end if;
  return new;
end $$;
revoke all on function public.resolve_record_employee()
  from public, anon, authenticated;
drop trigger if exists accounting_records_resolve_employee
  on public.accounting_records;
create trigger accounting_records_resolve_employee
  before insert or update of employee_ref on public.accounting_records
  for each row execute function public.resolve_record_employee();

-- ---------------------------------------------------------------- helpers
create or replace function public.can_view_hr(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.member_role(p_restaurant_id) in ('owner','hr_manager')
$$;

create or replace function public.can_identity_details(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.has_grant(p_restaurant_id, 'identityDetails')
$$;

create or replace function public.employee_by_ref(
  p_restaurant_id uuid, p_ref text)
returns public.employees language sql stable security definer
set search_path = '' as $$
  select * from public.employees
   where restaurant_id = p_restaurant_id
     and (client_ref = p_ref or id::text = p_ref) limit 1
$$;

-- Entitlement balance exactly as the approved UI computes it:
-- pending salary + pending bonuses - pending deductions - outstanding
-- advances. Trashed records never count.
create or replace function public.employee_entitlements(
  p_restaurant_id uuid, p_employee public.employees)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'salaryDue', coalesce(sum(amount) filter
      (where record_type = 'salary' and status = 'pending'), 0),
    'salaryPaid', coalesce(sum(amount) filter
      (where record_type = 'salary' and status = 'paid'), 0),
    'advancesTaken', coalesce(sum(amount) filter
      (where record_type = 'advance'), 0),
    'advancesRepaid', coalesce(sum(amount) filter
      (where record_type = 'advance' and status = 'repaid'), 0),
    'advancesOutstanding', coalesce(sum(amount) filter
      (where record_type = 'advance' and status = 'outstanding'), 0),
    'deductions', coalesce(sum(amount) filter
      (where record_type = 'deduction' and status = 'pending'), 0),
    'bonuses', coalesce(sum(amount) filter
      (where record_type = 'bonus' and status = 'pending'), 0),
    'balance',
      coalesce(sum(amount) filter
        (where record_type = 'salary' and status = 'pending'), 0)
      + coalesce(sum(amount) filter
        (where record_type = 'bonus' and status = 'pending'), 0)
      - coalesce(sum(amount) filter
        (where record_type = 'deduction' and status = 'pending'), 0)
      - coalesce(sum(amount) filter
        (where record_type = 'advance' and status = 'outstanding'), 0))
  from public.accounting_records
 where restaurant_id = p_restaurant_id
   and trashed_at is null
   and (employee_id = p_employee.id
        or employee_ref = p_employee.client_ref
        or employee_ref = p_employee.id::text)
$$;

-- Document-alert count for roles that may see counts but never names
-- (accountant/manager per matrix). Incomplete = required document missing
-- or without expiry; expiring <= 30 days or expired also counts.
create or replace function public.hr_document_alert_count(p_restaurant_id uuid)
returns integer language sql stable security definer set search_path = '' as $$
  select count(*)::integer
    from public.employees e
    cross join unnest(array['passport','idResidence','contract','certificate']) as req(doc_type)
   where e.restaurant_id = p_restaurant_id
     and e.status <> 'archived'
     and not (
       (req.doc_type = 'contract' and e.contract_end is not null
        and e.contract_end > public.restaurant_today(p_restaurant_id) + 30)
       or exists (
       select 1 from public.employee_documents d
        where d.employee_id = e.id and d.doc_type = req.doc_type
          and d.expiry_date is not null
          and d.expiry_date > public.restaurant_today(p_restaurant_id) + 30))
$$;

revoke all on function public.can_view_hr(uuid),
  public.can_identity_details(uuid), public.employee_by_ref(uuid, text),
  public.employee_entitlements(uuid, public.employees),
  public.hr_document_alert_count(uuid)
  from public, anon;
grant execute on function public.can_view_hr(uuid),
  public.can_identity_details(uuid) to authenticated;

-- -------------------------------------------------------------------- RLS
alter table public.employees          enable row level security;
alter table public.employee_documents enable row level security;
alter table public.employee_notes     enable row level security;
revoke all on public.employees, public.employee_documents,
  public.employee_notes from anon, authenticated;
-- No client policies at all (deny-by-default): salary/identity columns
-- must never be selectable around the grant-aware RPCs below.

-- ------------------------------------------------------------- read model
create or replace function public.get_hr(p_restaurant_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_hr boolean := public.can_view_hr(p_restaurant_id);
  v_salary boolean := public.can_salary_details(p_restaurant_id);
  v_identity boolean := public.can_identity_details(p_restaurant_id);
begin
  if auth.uid() is null or not public.is_member(p_restaurant_id) then
    raise exception 'not a member of this restaurant' using errcode = '42501';
  end if;
  if not v_hr then
    -- Counts only, never names (accountant/manager); other roles get zero.
    return jsonb_build_object(
      'employees', '[]'::jsonb,
      'permissions', jsonb_build_object('hr', false,
        'salaryDetails', v_salary, 'identityDetails', v_identity,
        'role', public.member_role(p_restaurant_id)),
      'documentAlertCount', case
        when public.member_role(p_restaurant_id) in ('accountant','manager')
        then public.hr_document_alert_count(p_restaurant_id) else 0 end,
      'entitlementsTotalOwed', null);
  end if;
  return jsonb_build_object(
    'employees', coalesce((
      select jsonb_agg(emp order by emp_name) from (
        select e.name as emp_name, jsonb_build_object(
          'id', coalesce(e.client_ref, e.id::text), '_uuid', e.id,
          'name', e.name, 'initials', e.initials, 'role', e.job_title,
          'department', e.department, 'location', e.location,
          'phone', e.phone, 'phone2', e.phone2, 'email', e.email,
          'nationality', e.nationality, 'dob', e.dob,
          'address', e.address, 'emergency', e.emergency,
          'joining', e.joining_date, 'noticeDays', e.notice_days,
          'expectedLeaving', e.expected_leaving,
          'contractStart', e.contract_start, 'contractEnd', e.contract_end,
          -- Salary fields omitted entirely without salaryDetails.
          'salary', case when v_salary then e.salary else null end,
          'salaryDay', case when v_salary then e.salary_day else null end,
          'status', e.status,
          'leaveEntitlement', e.leave_entitlement,
          'leaveTaken', e.leave_taken,
          -- Identity numbers masked in every payload; reveal is separate.
          'passportNo', case when e.passport_no is null
                              or trim(e.passport_no) = '' then ''
                             else '••••' || right(trim(e.passport_no), 2) end,
          'passportExpiry', e.passport_expiry,
          'idExpiry', e.id_expiry,
          'photo', coalesce(e.photo_data, ''),
          'archivedAt', e.archived_at::date,
          'archiveReason', e.archive_reason,
          'entitlements', case when v_salary
            then public.employee_entitlements(p_restaurant_id, e)
            else null end,
          'documents', coalesce((
            select jsonb_agg(jsonb_build_object(
              'id', coalesce(d.client_ref, d.id::text), '_uuid', d.id,
              'type', d.doc_type, 'name', d.file_name,
              'expiry', d.expiry_date, 'storagePath', d.storage_path,
              'size', d.size_bytes, 'savedAt', d.created_at)
              order by d.created_at)
            from public.employee_documents d where d.employee_id = e.id
          ), '[]'::jsonb),
          'notes', coalesce((
            select jsonb_agg(jsonb_build_object(
              'id', coalesce(n.client_ref, n.id::text), '_uuid', n.id,
              'type', n.note_type, 'date', n.note_date, 'text', n.body)
              order by n.note_date desc, n.created_at desc)
            from public.employee_notes n where n.employee_id = e.id
          ), '[]'::jsonb)
        ) as emp
        from public.employees e
        where e.restaurant_id = p_restaurant_id
      ) rows
    ), '[]'::jsonb),
    'permissions', jsonb_build_object('hr', true,
      'salaryDetails', v_salary, 'identityDetails', v_identity,
      'role', public.member_role(p_restaurant_id)),
    'documentAlertCount', public.hr_document_alert_count(p_restaurant_id),
    'entitlementsTotalOwed', case when v_salary then coalesce((
      select sum(greatest((public.employee_entitlements(
               p_restaurant_id, e) ->> 'balance')::numeric, 0))
        from public.employees e
       where e.restaurant_id = p_restaurant_id and e.status <> 'archived'
    ), 0) else null end);
end $$;

-- --------------------------------------------------------------- writes
create or replace function public.upsert_employee(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_row public.employees;
  v_ref text := nullif(trim(coalesce(p_payload ->> 'id', '')), '');
  v_status text := coalesce(nullif(p_payload ->> 'status', ''), 'active');
  v_passport text := p_payload ->> 'passportNo';
begin
  if not public.can_view_hr(p_restaurant_id) then
    raise exception 'HR files need owner or HR manager' using errcode = '42501';
  end if;
  if coalesce(trim(p_payload ->> 'name'), '') = '' then
    raise exception 'employee name is required' using errcode = '22023';
  end if;
  if v_status not in ('active','onLeave','left','archived') then
    raise exception 'invalid employee status' using errcode = '22023';
  end if;
  if v_ref is not null then
    v_row := public.employee_by_ref(p_restaurant_id, v_ref);
  end if;
  -- Archiving goes through archive_employee (reason + balance block).
  if v_status = 'archived' and (v_row.id is null or v_row.status <> 'archived') then
    raise exception 'archive the employee with a reason instead'
      using errcode = 'P0001';
  end if;
  -- A masked number coming back from the form never overwrites the real
  -- one; changing identity/salary fields needs the matching grant.
  if v_passport like '••••%' then v_passport := null; end if;
  if v_passport is not null and not public.can_identity_details(p_restaurant_id) then
    raise exception 'identity details need owner/HR permission or an owner grant'
      using errcode = '42501';
  end if;
  if p_payload ? 'salary'
     and not public.can_salary_details(p_restaurant_id) then
    raise exception 'salary details need owner/HR permission or an owner grant'
      using errcode = '42501';
  end if;

  if v_row.id is null then
    insert into public.employees (
      restaurant_id, client_ref, name, initials, job_title, department,
      location, phone, phone2, email, nationality, dob, address, emergency,
      joining_date, notice_days, expected_leaving, contract_start,
      contract_end, salary, salary_day, status, leave_entitlement,
      leave_taken, passport_no, passport_expiry, id_number, id_expiry,
      photo_data, created_by)
    values (
      p_restaurant_id, v_ref, trim(p_payload ->> 'name'),
      coalesce(p_payload ->> 'initials', ''),
      coalesce(p_payload ->> 'role', ''),
      coalesce(p_payload ->> 'department', ''),
      coalesce(p_payload ->> 'location', ''),
      coalesce(p_payload ->> 'phone', ''),
      coalesce(p_payload ->> 'phone2', ''),
      coalesce(p_payload ->> 'email', ''),
      coalesce(p_payload ->> 'nationality', ''),
      nullif(p_payload ->> 'dob', '')::date,
      coalesce(p_payload ->> 'address', ''),
      coalesce(p_payload ->> 'emergency', ''),
      nullif(p_payload ->> 'joining', '')::date,
      least(365, greatest(0, coalesce((p_payload ->> 'noticeDays')::integer, 30))),
      nullif(p_payload ->> 'expectedLeaving', '')::date,
      nullif(p_payload ->> 'contractStart', '')::date,
      nullif(p_payload ->> 'contractEnd', '')::date,
      greatest(0, coalesce((p_payload ->> 'salary')::numeric, 0)),
      least(31, greatest(1, coalesce((p_payload ->> 'salaryDay')::integer, 1))),
      v_status,
      greatest(0, coalesce((p_payload ->> 'leaveEntitlement')::numeric, 30)),
      greatest(0, coalesce((p_payload ->> 'leaveTaken')::numeric, 0)),
      nullif(trim(coalesce(v_passport, '')), ''),
      nullif(p_payload ->> 'passportExpiry', '')::date,
      nullif(trim(coalesce(p_payload ->> 'idNumber', '')), ''),
      nullif(p_payload ->> 'idExpiry', '')::date,
      nullif(p_payload ->> 'photo', ''),
      auth.uid())
    returning * into v_row;
  else
    update public.employees set
      name = trim(p_payload ->> 'name'),
      initials = coalesce(p_payload ->> 'initials', initials),
      job_title = coalesce(p_payload ->> 'role', job_title),
      department = coalesce(p_payload ->> 'department', department),
      location = coalesce(p_payload ->> 'location', location),
      phone = coalesce(p_payload ->> 'phone', phone),
      phone2 = coalesce(p_payload ->> 'phone2', phone2),
      email = coalesce(p_payload ->> 'email', email),
      nationality = coalesce(p_payload ->> 'nationality', nationality),
      dob = nullif(p_payload ->> 'dob', '')::date,
      address = coalesce(p_payload ->> 'address', address),
      emergency = coalesce(p_payload ->> 'emergency', emergency),
      joining_date = nullif(p_payload ->> 'joining', '')::date,
      notice_days = least(365, greatest(0,
        coalesce((p_payload ->> 'noticeDays')::integer, notice_days))),
      expected_leaving = nullif(p_payload ->> 'expectedLeaving', '')::date,
      contract_start = nullif(p_payload ->> 'contractStart', '')::date,
      contract_end = nullif(p_payload ->> 'contractEnd', '')::date,
      salary = case when p_payload ? 'salary'
                    then greatest(0, coalesce((p_payload ->> 'salary')::numeric, salary))
                    else salary end,
      salary_day = case when p_payload ? 'salaryDay'
                    then least(31, greatest(1,
                      coalesce((p_payload ->> 'salaryDay')::integer, salary_day)))
                    else salary_day end,
      status = v_status,
      leave_entitlement = greatest(0,
        coalesce((p_payload ->> 'leaveEntitlement')::numeric, leave_entitlement)),
      leave_taken = greatest(0,
        coalesce((p_payload ->> 'leaveTaken')::numeric, leave_taken)),
      passport_no = case when v_passport is null then passport_no
                         else nullif(trim(v_passport), '') end,
      passport_expiry = nullif(p_payload ->> 'passportExpiry', '')::date,
      id_number = case when p_payload ? 'idNumber'
                       then nullif(trim(coalesce(p_payload ->> 'idNumber', '')), '')
                       else id_number end,
      id_expiry = nullif(p_payload ->> 'idExpiry', '')::date,
      photo_data = case when p_payload ? 'photo'
                        then nullif(p_payload ->> 'photo', '')
                        else photo_data end
    where id = v_row.id
    returning * into v_row;
  end if;
  -- Staff-money records entered before this employee existed now link up.
  update public.accounting_records
     set employee_id = v_row.id
   where restaurant_id = p_restaurant_id and employee_id is null
     and (employee_ref = v_row.client_ref
          or employee_ref = v_row.id::text);
  perform public.write_audit(p_restaurant_id, 'hr.employee_saved',
    'employee', v_row.id::text, '{}'::jsonb);
  return jsonb_build_object('id', coalesce(v_row.client_ref, v_row.id::text),
    '_uuid', v_row.id);
end $$;

create or replace function public.archive_employee(
  p_restaurant_id uuid, p_ref text, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_row public.employees;
  v_ent jsonb;
begin
  if not public.can_view_hr(p_restaurant_id) then
    raise exception 'HR files need owner or HR manager' using errcode = '42501';
  end if;
  if coalesce(trim(p_reason), '') = '' then
    raise exception 'archive reason is required' using errcode = 'P0001';
  end if;
  v_row := public.employee_by_ref(p_restaurant_id, p_ref);
  if v_row.id is null then
    raise exception 'employee not found' using errcode = 'P0002';
  end if;
  v_ent := public.employee_entitlements(p_restaurant_id, v_row);
  if coalesce((v_ent ->> 'advancesOutstanding')::numeric, 0) > 0 then
    raise exception 'cannot archive: outstanding advance must be settled first'
      using errcode = 'P0001';
  end if;
  if abs(coalesce((v_ent ->> 'balance')::numeric, 0)) > 0.005 then
    raise exception 'cannot archive: entitlements are not settled yet'
      using errcode = 'P0001';
  end if;
  update public.employees
     set status = 'archived', archived_at = now(),
         archive_reason = trim(p_reason), archived_by = auth.uid()
   where id = v_row.id;
  perform public.write_audit(p_restaurant_id, 'hr.employee_archived',
    'employee', v_row.id::text,
    jsonb_build_object('reason', trim(p_reason)));
  return jsonb_build_object('archived', true);
end $$;

create or replace function public.restore_employee(
  p_restaurant_id uuid, p_ref text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.employees;
begin
  if not public.can_view_hr(p_restaurant_id) then
    raise exception 'HR files need owner or HR manager' using errcode = '42501';
  end if;
  v_row := public.employee_by_ref(p_restaurant_id, p_ref);
  if v_row.id is null then
    raise exception 'employee not found' using errcode = 'P0002';
  end if;
  update public.employees
     set status = 'left', archived_at = null, archive_reason = null,
         archived_by = null
   where id = v_row.id;
  perform public.write_audit(p_restaurant_id, 'hr.employee_restored',
    'employee', v_row.id::text, '{}'::jsonb);
  return jsonb_build_object('archived', false);
end $$;

create or replace function public.upsert_employee_document(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_emp public.employees;
  v_row public.employee_documents;
  v_ref text := nullif(trim(coalesce(p_payload ->> 'id', '')), '');
  v_path text := nullif(trim(coalesce(p_payload ->> 'storagePath', '')), '');
begin
  if not public.can_view_hr(p_restaurant_id) then
    raise exception 'employee documents need owner or HR manager'
      using errcode = '42501';
  end if;
  v_emp := public.employee_by_ref(p_restaurant_id,
             p_payload ->> 'employeeId');
  if v_emp.id is null then
    raise exception 'employee not found' using errcode = 'P0002';
  end if;
  if v_path is not null
     and split_part(v_path, '/', 1) <> p_restaurant_id::text then
    raise exception 'document path must belong to this restaurant'
      using errcode = '22023';
  end if;
  if v_ref is not null then
    select * into v_row from public.employee_documents
     where restaurant_id = p_restaurant_id
       and (client_ref = v_ref or id::text = v_ref) limit 1;
  end if;
  if v_row.id is null then
    insert into public.employee_documents (
      restaurant_id, employee_id, client_ref, doc_type, file_name,
      expiry_date, storage_path, mime_type, size_bytes, uploaded_by)
    values (
      p_restaurant_id, v_emp.id, v_ref,
      coalesce(nullif(p_payload ->> 'type', ''), 'otherDoc'),
      trim(coalesce(p_payload ->> 'name', 'document')),
      nullif(p_payload ->> 'expiry', '')::date,
      v_path,
      nullif(p_payload ->> 'mimeType', ''),
      nullif(p_payload ->> 'size', '')::bigint,
      auth.uid())
    returning * into v_row;
  else
    update public.employee_documents set
      employee_id = v_emp.id,
      doc_type = coalesce(nullif(p_payload ->> 'type', ''), doc_type),
      file_name = coalesce(nullif(trim(p_payload ->> 'name'), ''), file_name),
      expiry_date = nullif(p_payload ->> 'expiry', '')::date,
      storage_path = coalesce(v_path, storage_path),
      mime_type = coalesce(nullif(p_payload ->> 'mimeType', ''), mime_type),
      size_bytes = coalesce(nullif(p_payload ->> 'size', '')::bigint, size_bytes)
    where id = v_row.id
    returning * into v_row;
  end if;
  perform public.write_audit(p_restaurant_id, 'hr.document_saved',
    'employee_document', v_row.id::text,
    jsonb_build_object('employee', v_emp.id::text, 'type', v_row.doc_type));
  return jsonb_build_object('id', coalesce(v_row.client_ref, v_row.id::text),
    '_uuid', v_row.id, 'storagePath', v_row.storage_path);
end $$;

create or replace function public.delete_employee_document(
  p_restaurant_id uuid, p_ref text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.employee_documents;
begin
  if not public.can_view_hr(p_restaurant_id) then
    raise exception 'employee documents need owner or HR manager'
      using errcode = '42501';
  end if;
  select * into v_row from public.employee_documents
   where restaurant_id = p_restaurant_id
     and (client_ref = p_ref or id::text = p_ref) limit 1;
  if v_row.id is null then
    return jsonb_build_object('deleted', false);
  end if;
  delete from public.employee_documents where id = v_row.id;
  perform public.write_audit(p_restaurant_id, 'hr.document_deleted',
    'employee_document', v_row.id::text,
    jsonb_build_object('employee', v_row.employee_id::text));
  -- Client removes the private-bucket object at storagePath as well.
  return jsonb_build_object('deleted', true,
    'storagePath', v_row.storage_path);
end $$;

create or replace function public.upsert_employee_note(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_emp public.employees;
  v_row public.employee_notes;
  v_ref text := nullif(trim(coalesce(p_payload ->> 'id', '')), '');
begin
  if not public.can_view_hr(p_restaurant_id) then
    raise exception 'HR files need owner or HR manager' using errcode = '42501';
  end if;
  v_emp := public.employee_by_ref(p_restaurant_id,
             p_payload ->> 'employeeId');
  if v_emp.id is null then
    raise exception 'employee not found' using errcode = 'P0002';
  end if;
  if v_ref is not null then
    select * into v_row from public.employee_notes
     where restaurant_id = p_restaurant_id
       and (client_ref = v_ref or id::text = v_ref) limit 1;
  end if;
  if v_row.id is null then
    insert into public.employee_notes (
      restaurant_id, employee_id, client_ref, note_type, note_date, body,
      created_by)
    values (
      p_restaurant_id, v_emp.id, v_ref,
      coalesce(nullif(p_payload ->> 'type', ''), 'note'),
      coalesce(nullif(p_payload ->> 'date', '')::date,
               public.restaurant_today(p_restaurant_id)),
      trim(coalesce(p_payload ->> 'text', '')),
      auth.uid())
    returning * into v_row;
  else
    update public.employee_notes set
      note_type = coalesce(nullif(p_payload ->> 'type', ''), note_type),
      note_date = coalesce(nullif(p_payload ->> 'date', '')::date, note_date),
      body = coalesce(nullif(trim(p_payload ->> 'text'), ''), body)
    where id = v_row.id
    returning * into v_row;
  end if;
  return jsonb_build_object('id', coalesce(v_row.client_ref, v_row.id::text),
    '_uuid', v_row.id);
end $$;

create or replace function public.delete_employee_note(
  p_restaurant_id uuid, p_ref text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not public.can_view_hr(p_restaurant_id) then
    raise exception 'HR files need owner or HR manager' using errcode = '42501';
  end if;
  delete from public.employee_notes
   where restaurant_id = p_restaurant_id
     and (client_ref = p_ref or id::text = p_ref);
  return jsonb_build_object('deleted', true);
end $$;

-- Full identity numbers leave the server only here, logged in the same
-- transaction. The AI assistant never calls this (masked only, matrix).
create or replace function public.reveal_employee_identity(
  p_restaurant_id uuid, p_ref text, p_surface text default 'employee file')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.employees;
begin
  if not public.can_view_hr(p_restaurant_id)
     or not public.can_identity_details(p_restaurant_id) then
    raise exception 'identity reveal needs owner/HR permission or an owner grant'
      using errcode = '42501';
  end if;
  v_row := public.employee_by_ref(p_restaurant_id, p_ref);
  if v_row.id is null then
    raise exception 'employee not found' using errcode = 'P0002';
  end if;
  insert into public.access_log
    (restaurant_id, actor_user_id, surface, subject_type, subject_id)
  values (p_restaurant_id, auth.uid(),
          'identity:' || left(coalesce(nullif(trim(p_surface), ''),
                                       'employee file'), 100),
          'employee', v_row.id::text);
  return jsonb_build_object(
    'passportNo', coalesce(v_row.passport_no, ''),
    'idNumber', coalesce(v_row.id_number, ''));
end $$;

-- Salary-detail view logging (employee file / entitlements surfaces).
create or replace function public.log_hr_access(
  p_restaurant_id uuid, p_ref text, p_surface text default 'employee file')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.employees;
begin
  if not public.can_view_hr(p_restaurant_id)
     or not public.can_salary_details(p_restaurant_id) then
    raise exception 'salary details need owner/HR permission or an owner grant'
      using errcode = '42501';
  end if;
  v_row := public.employee_by_ref(p_restaurant_id, p_ref);
  if v_row.id is null then
    raise exception 'employee not found' using errcode = 'P0002';
  end if;
  insert into public.access_log
    (restaurant_id, actor_user_id, surface, subject_type, subject_id)
  values (p_restaurant_id, auth.uid(),
          'salary:' || left(coalesce(nullif(trim(p_surface), ''),
                                     'employee file'), 100),
          'employee', v_row.id::text);
  return jsonb_build_object('logged', true);
end $$;

revoke all on function public.get_hr(uuid),
  public.upsert_employee(uuid, jsonb),
  public.archive_employee(uuid, text, text),
  public.restore_employee(uuid, text),
  public.upsert_employee_document(uuid, jsonb),
  public.delete_employee_document(uuid, text),
  public.upsert_employee_note(uuid, jsonb),
  public.delete_employee_note(uuid, text),
  public.reveal_employee_identity(uuid, text, text),
  public.log_hr_access(uuid, text, text)
  from public, anon;
grant execute on function public.get_hr(uuid),
  public.upsert_employee(uuid, jsonb),
  public.archive_employee(uuid, text, text),
  public.restore_employee(uuid, text),
  public.upsert_employee_document(uuid, jsonb),
  public.delete_employee_document(uuid, text),
  public.upsert_employee_note(uuid, jsonb),
  public.delete_employee_note(uuid, text),
  public.reveal_employee_identity(uuid, text, text),
  public.log_hr_access(uuid, text, text)
  to authenticated;

commit;
