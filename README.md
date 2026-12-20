# oshiware.industries

Toko hobi (figure, Nendoroid, figma, model kit) di Surabaya.
Stack: Cloudflare Pages + Workers, Supabase, Midtrans.

## Isi folder
- `public/index.html`       Halaman toko (satu file, tanpa build). Sudah terhubung ke Supabase.
- `supabase/01-schema.sql`  Tabel, keamanan (RLS), checkout aman, poin otomatis.
- `supabase/02-payment.sql` Tambahan untuk pembayaran. Jalankan setelah 01.
- `supabase/03-social-login.sql` Nama otomatis untuk login Google/Discord/Facebook.
- `worker/index.js`         Cloudflare Worker: buat tagihan Midtrans + webhook.
- `worker/wrangler.toml`    Konfigurasi Worker (URL dan kunci publik Supabase sudah terisi).

## Status
- Halaman sudah memakai Supabase: produk, login (email, Google, Discord, Facebook), profil, wishlist, checkout,
  pesanan, dan Unique Request.
- Tombol bayar memanggil Worker di `/api/pay`. Selama Worker belum aktif, checkout
  tetap membuat pesanan "Menunggu pembayaran" dan muncul pesan "Pembayaran belum aktif".
- Belum diuji di akun sungguhan. Uji dulu semuanya di Sandbox Midtrans.
- Belum ada: ongkir, panel admin, alamat dan jam buka toko, kebijakan retur, produk dan foto asli.

## Langkah pasang
1. **Supabase** (SQL Editor): jalankan `01-schema.sql`, `02-payment.sql`, lalu `03-social-login.sql`.
   Authentication → URL Configuration: isi **Site URL** dengan alamat webmu
   (contoh `https://oshiware.industries`), supaya link masuk di email mengarah ke sana.
   Jadikan dirimu admin: perintahnya ada di akhir `01-schema.sql` (setelah kamu daftar lewat web).
   **Login sosial** (aktifkan yang kamu mau, sisanya biarkan mati): Authentication → Providers.
   Untuk tiap provider, daftarkan aplikasi di konsol pengembangnya (Google Cloud Console,
   Discord Developer Portal, Meta for Developers), isi Redirect/Callback URL:
   `https://ankmessylklcqsusbyke.supabase.co/auth/v1/callback`
   lalu tempel Client ID dan Secret ke Supabase. Di Authentication → URL Configuration,
   tambahkan alamat webmu ke **Redirect URLs**.
2. **Midtrans**: daftar, pakai Sandbox dulu. Payment Notification URL:
   `https://oshiware.industries/api/midtrans-notify`
3. **Worker** (di folder `worker`):
   ```
   npx wrangler secret put SUPABASE_SERVICE_KEY
   npx wrangler secret put MIDTRANS_SERVER_KEY
   npx wrangler secret put MIDTRANS_SIGNATURE_KEY
   npx wrangler deploy
   ```
   `SUPABASE_SERVICE_KEY` = kunci rahasia (secret key) dari Supabase → Settings → API Keys.
   Aktifkan `routes` di `wrangler.toml` setelah domain ada di Cloudflare.
4. **Halaman**: Cloudflare Pages → Direct Upload folder `public`, sambungkan domain.

## Keamanan
- Kunci rahasia Supabase (`sb_secret_...` / service_role), `MIDTRANS_SERVER_KEY`, dan
  `MIDTRANS_SIGNATURE_KEY` hanya boleh lewat `wrangler secret`. Jangan di file, halaman web, atau chat.
- Kunci publik Supabase (`sb_publishable_...`) boleh ada di halaman; data dijaga oleh aturan RLS.
- Midtrans: verifikasi notifikasi memakai Signature Secret Key (bisa beda dari Server Key).
