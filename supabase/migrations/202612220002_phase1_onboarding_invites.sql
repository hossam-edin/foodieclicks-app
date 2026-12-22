-- Foodieclicks Phase 1: onboarding + staff invites + membership admin RPCs.
-- Every write path that creates tenancy goes through these SECURITY DEFINER
-- functions; each one re-checks auth.uid(), role and grants server-side.
-- Direct table inserts/updates for memberships/invites stay revoked.

begin;

-- ------------------------------------------------------------ audit helper
create or replace function public.write_audit(
  p_restaurant_id uuid, p_action text, p_entity_type text, p_entity_id text,
  p_metadata jsonb default '{}'::jsonb
) returns void language sql security definer set search_path = '' as $$
  insert into public.audit_log (restaurant_id, actor_user_id, action, entity_type, entity_id, metadata)
  values (p_restaurant_id, auth.uid(), p_action, p_entity_type, p_entity_id, coalesce(p_metadata, '{}'::jsonb))
$$;
revoke all on function public.write_audit(uuid, text, text, text, jsonb) from public, anon, authenticated;

-- ------------------------------------------------------- create restaurant
-- Atomic: restaurant + owner membership + audit in one transaction, so an
-- orphan restaurant with no owner can never exist.
create or replace function public.create_restaurant(
  p_name text,
  p_slug text,
  p_name_ar text default null,
  p_slogan text default null,
  p_phone text default null,
  p_address text default null,
  p_city text default null,
  p_country_code text default 'AE',
  p_currency text default 'AED',
  p_timezone text default 'Asia/Dubai'
) returns public.restaurants
language plpgsql security definer set search_path = '' as $$
declare
  v_restaurant public.restaurants;
begin
  if auth.uid() is null then
    raise exception 'authentication required' using errcode = '28000';
  end if;
  if p_name is null or char_length(trim(p_name)) = 0 then
    raise exception 'restaurant name is required' using errcode = '22023';
  end if;

  insert into public.restaurants
    (slug, name, name_ar, slogan, phone, address, city, country_code, currency, timezone, created_by)
  values
    (lower(trim(p_slug)), trim(p_name), nullif(trim(coalesce(p_name_ar,'')),''),
     nullif(trim(coalesce(p_slogan,'')),''), nullif(trim(coalesce(p_phone,'')),''),
     nullif(trim(coalesce(p_address,'')),''), nullif(trim(coalesce(p_city,'')),''),
     upper(coalesce(nullif(trim(p_country_code),''),'AE')),
     upper(coalesce(nullif(trim(p_currency),''),'AED')),
     coalesce(nullif(trim(p_timezone),''),'Asia/Dubai'), auth.uid())
  returning * into v_restaurant;

  insert into public.memberships (restaurant_id, user_id, role, status, grants, invited_by)
  values (v_restaurant.id, auth.uid(), 'owner', 'active', '{}', auth.uid());

  perform public.write_audit(v_restaurant.id, 'restaurant.created', 'restaurant',
                             v_restaurant.id::text, jsonb_build_object('slug', v_restaurant.slug));
  return v_restaurant;
exception
  when unique_violation then
    raise exception 'that restaurant link (slug) is already taken' using errcode = '23505';
end $$;

-- ------------------------------------------------------------- my context
-- One boot call for the app: profile + memberships with restaurant summary
-- + platform-admin flag (server-derived, display only).
create or replace function public.get_my_context()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'user_id', auth.uid(),
    'is_platform_admin', public.is_platform_admin(),
    'profile', (select to_jsonb(p) from public.profiles p where p.id = auth.uid()),
    'memberships', coalesce((
      select jsonb_agg(jsonb_build_object(
        'membership_id', m.id,
        'role', m.role,
        'grants', m.grants,
        'restaurant', jsonb_build_object(
          'id', r.id, 'slug', r.slug, 'name', r.name, 'name_ar', r.name_ar,
          'slogan', r.slogan, 'phone', r.phone, 'address', r.address, 'city', r.city,
          'currency', r.currency, 'timezone', r.timezone,
          'logo_path', r.logo_path, 'cover_path', r.cover_path,
          'is_published', r.is_published
        )
      ) order by m.joined_at)
      from public.memberships m
      join public.restaurants r on r.id = m.restaurant_id
      where m.user_id = auth.uid() and m.status = 'active' and r.archived_at is null
    ), '[]'::jsonb)
  )
$$;

-- ---------------------------------------------------------- create invite
-- Owner only. Returns the raw token ONCE; only its SHA-256 hash is stored.
-- The app builds the accept link and sends it (email sending is a later
-- Edge Function with custom SMTP; until then owner shares the link).
create or replace function public.create_staff_invite(
  p_restaurant_id uuid,
  p_email text,
  p_role public.app_role,
  p_grants text[] default '{}',
  p_expires_in_days int default 7
) returns table (invite_id uuid, invite_token text, expires_at timestamptz)
language plpgsql security definer set search_path = '' as $$
declare
  v_email text := lower(trim(coalesce(p_email, '')));
  v_token text;
  v_invite public.staff_invites;
begin
  if auth.uid() is null then
    raise exception 'authentication required' using errcode = '28000';
  end if;
  if not public.is_owner(p_restaurant_id) then
    raise exception 'only the restaurant owner can invite staff' using errcode = '42501';
  end if;
  if p_role = 'owner' then
    raise exception 'owner cannot be granted by invite; ownership transfer is separate'
      using errcode = '22023';
  end if;
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'a valid email is required' using errcode = '22023';
  end if;
  if not (coalesce(p_grants, '{}') <@ array['salaryDetails','identityDetails','supplierCosts']::text[]) then
    raise exception 'unknown grant' using errcode = '22023';
  end if;
  if exists (
    select 1 from public.memberships m
    join auth.users u on u.id = m.user_id
    where m.restaurant_id = p_restaurant_id and m.status = 'active'
      and lower(u.email) = v_email
  ) then
    raise exception 'that person is already a member of this restaurant' using errcode = '23505';
  end if;

  -- A fresh invite supersedes any still-pending one for the same email.
  update public.staff_invites
     set revoked_at = now()
   where restaurant_id = p_restaurant_id and email = v_email
     and accepted_at is null and revoked_at is null;

  v_token := encode(extensions.gen_random_bytes(32), 'hex');

  insert into public.staff_invites
    (restaurant_id, email, role, grants, token_hash, invited_by, expires_at)
  values
    (p_restaurant_id, v_email, p_role, coalesce(p_grants, '{}'),
     encode(extensions.digest(v_token, 'sha256'), 'hex'), auth.uid(),
     now() + make_interval(days => least(greatest(coalesce(p_expires_in_days, 7), 1), 30)))
  returning * into v_invite;

  perform public.write_audit(p_restaurant_id, 'staff.invite_created', 'staff_invite',
    v_invite.id::text, jsonb_build_object('email', v_email, 'role', p_role, 'grants', coalesce(p_grants, '{}')));

  return query select v_invite.id, v_token, v_invite.expires_at;
end $$;

-- ---------------------------------------------------------- accept invite
-- The signed-in user's confirmed email must match the invited email, so a
-- forwarded link cannot be redeemed by someone else.
create or replace function public.accept_staff_invite(p_token text)
returns public.memberships
language plpgsql security definer set search_path = '' as $$
declare
  v_invite public.staff_invites;
  v_membership public.memberships;
  v_email text;
begin
  if auth.uid() is null then
    raise exception 'authentication required' using errcode = '28000';
  end if;
  select lower(email) into v_email from auth.users where id = auth.uid();

  select * into v_invite from public.staff_invites
   where token_hash = encode(extensions.digest(coalesce(p_token, ''), 'sha256'), 'hex')
   for update;
  if not found then
    raise exception 'invite link is not valid' using errcode = '22023';
  end if;
  if v_invite.revoked_at is not null then
    raise exception 'invite was revoked' using errcode = '22023';
  end if;
  if v_invite.accepted_at is not null then
    raise exception 'invite was already used' using errcode = '22023';
  end if;
  if v_invite.expires_at <= now() then
    raise exception 'invite has expired; ask the owner for a new link' using errcode = '22023';
  end if;
  if v_email is null or v_email <> v_invite.email then
    raise exception 'sign in with the invited email address to accept' using errcode = '42501';
  end if;

  if exists (select 1 from public.memberships
              where restaurant_id = v_invite.restaurant_id and user_id = auth.uid()
                and role = 'owner' and status = 'active') then
    raise exception 'you already own this restaurant' using errcode = '23505';
  end if;

  insert into public.memberships (restaurant_id, user_id, role, status, grants, invited_by)
  values (v_invite.restaurant_id, auth.uid(), v_invite.role, 'active', v_invite.grants, v_invite.invited_by)
  on conflict (restaurant_id, user_id) do update
     set role = excluded.role, status = 'active', grants = excluded.grants,
         invited_by = excluded.invited_by
  returning * into v_membership;

  update public.staff_invites
     set accepted_by = auth.uid(), accepted_at = now()
   where id = v_invite.id;

  perform public.write_audit(v_invite.restaurant_id, 'staff.invite_accepted', 'membership',
    v_membership.id::text, jsonb_build_object('role', v_invite.role));
  return v_membership;
end $$;

-- ---------------------------------------------------------- revoke invite
create or replace function public.revoke_staff_invite(p_invite_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_invite public.staff_invites;
begin
  select * into v_invite from public.staff_invites where id = p_invite_id for update;
  if not found then raise exception 'invite not found' using errcode = '22023'; end if;
  if not public.is_owner(v_invite.restaurant_id) then
    raise exception 'only the restaurant owner can revoke invites' using errcode = '42501';
  end if;
  if v_invite.accepted_at is null and v_invite.revoked_at is null then
    update public.staff_invites set revoked_at = now() where id = p_invite_id;
    perform public.write_audit(v_invite.restaurant_id, 'staff.invite_revoked',
                               'staff_invite', p_invite_id::text, '{}'::jsonb);
  end if;
end $$;

-- ----------------------------------------------- role / grants / suspend
-- Owner only, audited, last-owner protected, no self-demotion/suspension.
create or replace function public.set_membership_access(
  p_membership_id uuid,
  p_role public.app_role,
  p_grants text[] default '{}',
  p_status public.membership_status default 'active'
) returns public.memberships
language plpgsql security definer set search_path = '' as $$
declare
  v_before public.memberships;
  v_after public.memberships;
begin
  select * into v_before from public.memberships where id = p_membership_id for update;
  if not found then raise exception 'member not found' using errcode = '22023'; end if;
  if not public.is_owner(v_before.restaurant_id) then
    raise exception 'only the restaurant owner can change roles and grants' using errcode = '42501';
  end if;
  if not (coalesce(p_grants, '{}') <@ array['salaryDetails','identityDetails','supplierCosts']::text[]) then
    raise exception 'unknown grant' using errcode = '22023';
  end if;
  if v_before.user_id = auth.uid() and (p_role <> 'owner' or p_status <> 'active') then
    raise exception 'you cannot demote or suspend yourself' using errcode = '22023';
  end if;
  if v_before.role = 'owner' and (p_role <> 'owner' or p_status <> 'active')
     and (select count(*) from public.memberships
           where restaurant_id = v_before.restaurant_id and role = 'owner' and status = 'active') <= 1 then
    raise exception 'the only active owner cannot be demoted or suspended' using errcode = '22023';
  end if;

  update public.memberships
     set role = p_role, grants = coalesce(p_grants, '{}'), status = p_status
   where id = p_membership_id
  returning * into v_after;

  perform public.write_audit(v_before.restaurant_id, 'staff.access_changed', 'membership',
    p_membership_id::text, jsonb_build_object(
      'from_role', v_before.role, 'to_role', p_role,
      'from_grants', v_before.grants, 'to_grants', coalesce(p_grants, '{}'),
      'from_status', v_before.status, 'to_status', p_status));
  return v_after;
end $$;

-- ------------------------------------------------------------- team list
-- Owner sees the team with emails; other members see names/roles only.
create or replace function public.list_restaurant_members(p_restaurant_id uuid)
returns table (
  membership_id uuid, user_id uuid, display_name text, email text,
  role public.app_role, grants text[], status public.membership_status, joined_at timestamptz
) language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_member(p_restaurant_id) then
    raise exception 'not a member of this restaurant' using errcode = '42501';
  end if;
  return query
    select m.id, m.user_id, coalesce(p.display_name, ''),
           case when public.is_owner(p_restaurant_id) then u.email else null end,
           m.role, m.grants, m.status, m.joined_at
      from public.memberships m
      join auth.users u on u.id = m.user_id
      left join public.profiles p on p.id = m.user_id
     where m.restaurant_id = p_restaurant_id
     order by (m.role = 'owner') desc, m.joined_at;
end $$;

revoke all on function public.create_restaurant(text, text, text, text, text, text, text, text, text, text),
  public.get_my_context(),
  public.create_staff_invite(uuid, text, public.app_role, text[], int),
  public.accept_staff_invite(text),
  public.revoke_staff_invite(uuid),
  public.set_membership_access(uuid, public.app_role, text[], public.membership_status),
  public.list_restaurant_members(uuid)
  from public, anon;
grant execute on function public.create_restaurant(text, text, text, text, text, text, text, text, text, text),
  public.get_my_context(),
  public.create_staff_invite(uuid, text, public.app_role, text[], int),
  public.accept_staff_invite(text),
  public.revoke_staff_invite(uuid),
  public.set_membership_access(uuid, public.app_role, text[], public.membership_status),
  public.list_restaurant_members(uuid)
  to authenticated;

commit;
