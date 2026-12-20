-- Tambahan untuk pembayaran. Jalankan SETELAH supabase.sql.

-- Dipanggil Worker saat pembayaran kedaluwarsa/ditolak (hanya service_role)
create or replace function public.system_cancel_order(oid text) returns void
language plpgsql security definer set search_path = public as $$
begin
  update orders set status = 'cancelled' where id = oid and status = 'pending';
  if not found then return; end if;
  update products p set stock = p.stock + i.qty
  from order_items i where i.order_id = oid and i.product_id = p.id and p.type = 'ready';
end $$;
revoke execute on function public.system_cancel_order(text) from public, anon, authenticated;
grant execute on function public.system_cancel_order(text) to service_role;

-- Pelanggan tidak bisa membatalkan pesanan yang sudah punya tagihan,
-- supaya tidak terjadi "dibatalkan tapi sudah dibayar".
create or replace function public.cancel_order(oid text) returns void
language plpgsql security definer set search_path = public as $$
begin
  update orders set status = 'cancelled'
  where id = oid and user_id = auth.uid() and status = 'pending' and payment_ref is null;
  if not found then raise exception 'Pesanan tidak bisa dibatalkan'; end if;
  update products p set stock = p.stock + i.qty
  from order_items i where i.order_id = oid and i.product_id = p.id and p.type = 'ready';
end $$;
