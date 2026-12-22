-- Foodieclicks Phase 1 storage: restaurant logo/cover (public read) and
-- private employee documents (signed URLs only, HR phase). Object paths are
-- always "{restaurant_id}/..." so policies can scope by tenant.
-- Onboarding uploads logo/cover after create_restaurant returns the id;
-- the square logo / 820x312 cover adjustment stays in the app UI.

begin;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values
  ('restaurant-public', 'restaurant-public', true, 5242880,
   array['image/png','image/jpeg','image/webp']),
  ('employee-documents', 'employee-documents', false, 10485760,
   array['image/png','image/jpeg','image/webp','application/pdf'])
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

-- First path segment as uuid, null when the path is malformed.
create or replace function public.storage_restaurant_id(p_name text)
returns uuid language plpgsql immutable set search_path = '' as $$
begin
  return split_part(p_name, '/', 1)::uuid;
exception when invalid_text_representation then
  return null;
end $$;
revoke all on function public.storage_restaurant_id(text) from public;
grant execute on function public.storage_restaurant_id(text) to anon, authenticated;

-- Public bucket: anyone may read (guest menu logo/cover); only owner or
-- manager of that restaurant may write/replace/delete its objects.
drop policy if exists restaurant_public_read on storage.objects;
create policy restaurant_public_read on storage.objects for select
  using (bucket_id = 'restaurant-public');

drop policy if exists restaurant_public_write on storage.objects;
create policy restaurant_public_write on storage.objects for insert to authenticated
  with check (
    bucket_id = 'restaurant-public'
    and public.member_role(public.storage_restaurant_id(name)) in ('owner','manager')
  );

drop policy if exists restaurant_public_update on storage.objects;
create policy restaurant_public_update on storage.objects for update to authenticated
  using (
    bucket_id = 'restaurant-public'
    and public.member_role(public.storage_restaurant_id(name)) in ('owner','manager')
  )
  with check (
    bucket_id = 'restaurant-public'
    and public.member_role(public.storage_restaurant_id(name)) in ('owner','manager')
  );

drop policy if exists restaurant_public_delete on storage.objects;
create policy restaurant_public_delete on storage.objects for delete to authenticated
  using (
    bucket_id = 'restaurant-public'
    and public.member_role(public.storage_restaurant_id(name)) in ('owner','manager')
  );

-- Private bucket: owner + HR manager of that restaurant only. No anon or
-- other-role access; the app serves files through short-lived signed URLs
-- and logs identity reveals in access_log (HR phase).
drop policy if exists employee_documents_all on storage.objects;
create policy employee_documents_all on storage.objects for all to authenticated
  using (
    bucket_id = 'employee-documents'
    and public.member_role(public.storage_restaurant_id(name)) in ('owner','hr_manager')
  )
  with check (
    bucket_id = 'employee-documents'
    and public.member_role(public.storage_restaurant_id(name)) in ('owner','hr_manager')
  );

commit;
