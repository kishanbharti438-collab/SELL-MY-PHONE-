-- Sell My Phone: free Supabase Storage setup
-- Run this in Supabase Dashboard > SQL Editor.
-- Phone photos are stored in a PUBLIC bucket: anyone with a photo URL can view it.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('phone-photos', 'phone-photos', true, 5242880, array['image/jpeg','image/png','image/webp'])
on conflict (id) do update
set public = true,
    file_size_limit = 5242880,
    allowed_mime_types = array['image/jpeg','image/png','image/webp'];

drop policy if exists "Sell My Phone customer photo uploads" on storage.objects;
create policy "Sell My Phone customer photo uploads"
on storage.objects
for insert
to authenticated
with check (
  bucket_id = 'phone-photos'
  and (storage.foldername(name))[1] = auth.uid()::text
);
