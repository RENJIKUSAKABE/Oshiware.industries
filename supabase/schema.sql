-- oshiware.industries · Supabase
-- Jalankan di Supabase: SQL Editor → New query → paste → Run
-- Fungsi dan trigger memakai "create or replace", jadi aman kalau ada sisa dari percobaan sebelumnya.
-- Tabel dan aturan akses hanya boleh dibuat SEKALI (kalau tabel sudah ada, jangan jalankan ulang file ini).

-- ========== Profil (terhubung ke akun login) ==========
create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  name text, phone text, address text,
  points int not null default 0,
  is_admin boolean not null default false,
  created_at timestamptz default now()
);

create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into profiles(id, name)
  values (new.id, coalesce(new.raw_user_meta_data->>'name', split_part(new.email,'@',1)));
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
for each row execute function public.handle_new_user();

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select is_admin from profiles where id = auth.uid()), false)
$$;

-- ========== Tabel ==========
create table public.products (
  id bigserial primary key,
  name text not null,
  category text not null,                       -- PVC Figure, Nendoroid, figma, Model Kit
  type text not null check (type in ('ready','pre')),
  price bigint not null check (price >= 0),     -- rupiah
  stock int not null default 0,
  release_date date,
  description text, image_url text,
  active boolean not null default true
);
create table public.wishlist (
  user_id uuid references auth.users(id) on delete cascade,
  product_id bigint references products(id) on delete cascade,
  primary key (user_id, product_id)
);
create table public.orders (
  id text primary key,
  user_id uuid not null references auth.users(id),
  status text not null default 'pending'
    check (status in ('pending','paid','shipped','done','cancelled')),
  total bigint not null default 0,
  shipping_address text not null,
  shipping_cost bigint not null default 0,
  tracking_no text, payment_ref text,
  created_at timestamptz default now()
);
create table public.order_items (
  order_id text references orders(id) on delete cascade,
  product_id bigint references products(id),
  name text not null, price bigint not null,    -- snapshot saat dibeli
  qty int not null check (qty > 0)
);
create table public.unique_requests (
  id bigserial primary key,
  user_id uuid not null references auth.users(id),
  item_name text not null, reference_url text, max_budget bigint,
  status text not null default 'new',
  created_at timestamptz default now()
);
create table public.point_log (
  id bigserial primary key,
  user_id uuid references auth.users(id),
  delta int not null, reason text,
  created_at timestamptz default now()
);

-- ========== Keamanan (Row Level Security) ==========
alter table profiles enable row level security;
alter table products enable row level security;
alter table wishlist enable row level security;
alter table orders enable row level security;
alter table order_items enable row level security;
alter table unique_requests enable row level security;
alter table point_log enable row level security;

create policy "profil: lihat sendiri" on profiles for select using (id = auth.uid() or is_admin());
create policy "profil: ubah sendiri" on profiles for update using (id = auth.uid());
-- pengguna hanya boleh ubah nama, telepon, alamat (bukan poin atau is_admin)
revoke update on profiles from authenticated, anon;
grant update (name, phone, address) on profiles to authenticated;

create policy "produk: semua boleh lihat yang aktif" on products for select using (active or is_admin());
create policy "produk: admin kelola" on products for all using (is_admin()) with check (is_admin());

create policy "wishlist: milik sendiri" on wishlist for all
  using (user_id = auth.uid()) with check (user_id = auth.uid());

create policy "pesanan: lihat milik sendiri" on orders for select using (user_id = auth.uid() or is_admin());
create policy "pesanan: admin ubah status" on orders for update using (is_admin());
create policy "item: lihat milik sendiri" on order_items for select using (
  exists (select 1 from orders o where o.id = order_id and (o.user_id = auth.uid() or is_admin())));

create policy "request: buat sendiri" on unique_requests for insert with check (user_id = auth.uid());
create policy "request: lihat sendiri" on unique_requests for select using (user_id = auth.uid() or is_admin());
create policy "request: admin ubah" on unique_requests for update using (is_admin());

create policy "poin: lihat sendiri" on point_log for select using (user_id = auth.uid() or is_admin());

-- ========== Checkout aman: harga dan stok dihitung di server ==========
create or replace function public.create_order(items jsonb) returns text
language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); addr text; oid text; tot bigint := 0;
  it record; p products%rowtype;
begin
  if uid is null then raise exception 'Harus login dulu'; end if;
  if items is null or jsonb_array_length(items) = 0 then raise exception 'Keranjang kosong'; end if;
  select address into addr from profiles where id = uid;
  if addr is null or addr = '' then raise exception 'Alamat pengiriman belum diisi'; end if;

  oid := 'ORD-' || upper(substr(md5(random()::text || clock_timestamp()::text), 1, 8));
  insert into orders(id, user_id, shipping_address) values (oid, uid, addr);

  for it in select (x->>'product_id')::bigint as pid, (x->>'qty')::int as qty
            from jsonb_array_elements(items) x loop
    if it.qty < 1 then raise exception 'Jumlah tidak valid'; end if;
    select * into p from products where id = it.pid and active for update;
    if not found then raise exception 'Produk tidak ditemukan'; end if;
    if p.type = 'ready' then
      if p.stock < it.qty then raise exception 'Stok % tidak cukup', p.name; end if;
      update products set stock = stock - it.qty where id = p.id;
    end if;
    insert into order_items(order_id, product_id, name, price, qty)
    values (oid, p.id, p.name, p.price, it.qty);
    tot := tot + p.price * it.qty;
  end loop;

  update orders set total = tot where id = oid;
  return oid;
end $$;

create or replace function public.cancel_order(oid text) returns void
language plpgsql security definer set search_path = public as $$
begin
  update orders set status = 'cancelled'
  where id = oid and user_id = auth.uid() and status = 'pending';
  if not found then raise exception 'Pesanan tidak bisa dibatalkan'; end if;
  update products p set stock = p.stock + i.qty
  from order_items i where i.order_id = oid and i.product_id = p.id and p.type = 'ready';
end $$;

revoke execute on function create_order(jsonb), cancel_order(text) from public, anon;
grant execute on function create_order(jsonb), cancel_order(text) to authenticated;

-- ========== Poin otomatis saat pesanan selesai (1 poin per Rp10.000) ==========
create or replace function public.on_order_done() returns trigger
language plpgsql security definer set search_path = public as $$
declare pts int := (new.total / 10000)::int;
begin
  if new.status = 'done' and old.status <> 'done' then
    update profiles set points = points + pts where id = new.user_id;
    insert into point_log(user_id, delta, reason) values (new.user_id, pts, 'Pesanan ' || new.id);
  end if;
  return new;
end $$;
drop trigger if exists orders_done on public.orders;
create trigger orders_done after update on orders
for each row execute function public.on_order_done();

-- ========== Contoh produk (hapus kalau sudah punya data asli) ==========
insert into products(name, category, type, price, stock) values
 ('Figure gadis penyihir 1/7','PVC Figure','ready',1450000,3),
 ('Nendoroid ksatria biru','Nendoroid','ready',820000,5),
 ('figma detektif muda','figma','ready',780000,2),
 ('Model kit robot gadis A','Model Kit','ready',560000,6),
 ('Figure pelayan kafe 1/6','PVC Figure','pre',2150000,0),
 ('Nendoroid idol panggung','Nendoroid','pre',890000,0);

-- Jadikan dirimu admin (ganti email setelah kamu daftar lewat web):
-- update profiles set is_admin = true where id = (select id from auth.users where email = 'emailmu@contoh.com');
