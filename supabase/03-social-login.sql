-- Login Google/Discord/Facebook: ambil nama dari data akun sosial.
-- Jalankan di SQL Editor (aman dijalankan ulang).
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into profiles(id, name)
  values (new.id, coalesce(
    nullif(new.raw_user_meta_data->>'name', ''),
    nullif(new.raw_user_meta_data->>'full_name', ''),
    nullif(split_part(coalesce(new.email, ''), '@', 1), ''),
    'Pelanggan'))
  on conflict (id) do nothing;
  return new;
end $$;
