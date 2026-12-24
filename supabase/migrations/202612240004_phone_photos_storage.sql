-- Staging phone photo storage.
-- Public downloads are intentional because the current app uses getPublicUrl().
-- Uploads are limited to each Supabase anonymous/authenticated user's own folder.
begin;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'phone-photos',
  'phone-photos',
  true,
  5242880,
  array['image/jpeg', 'image/png', 'image/webp']
)
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "phone_photos_upload_own_folder" on storage.objects;
create policy "phone_photos_upload_own_folder"
on storage.objects
for insert
to authenticated
with check (
  bucket_id = 'phone-photos'
  and (storage.foldername(name))[1] = (select auth.uid()::text)
);

commit;
