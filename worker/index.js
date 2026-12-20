// Cloudflare Worker: pembayaran Midtrans Snap untuk oshiware.industries
// Rute: POST /api/pay (buat token bayar), POST /api/midtrans-notify (webhook)

const enc = new TextEncoder();
const json = (o, s = 200, h = {}) =>
  new Response(JSON.stringify(o), { status: s, headers: { "content-type": "application/json", ...h } });

async function sha512(str) {
  const b = await crypto.subtle.digest("SHA-512", enc.encode(str));
  return [...new Uint8Array(b)].map((x) => x.toString(16).padStart(2, "0")).join("");
}
function safeEq(a, b) {
  if (a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}
// Akses database dengan service key (melewati RLS, hanya dari server ini)
function sb(env, path, init = {}) {
  return fetch(`${env.SUPABASE_URL}/rest/v1/${path}`, {
    ...init,
    headers: {
      apikey: env.SUPABASE_SERVICE_KEY,
      Authorization: `Bearer ${env.SUPABASE_SERVICE_KEY}`,
      "content-type": "application/json",
      ...(init.headers || {}),
    },
  });
}

async function pay(req, env, cors) {
  const jwt = (req.headers.get("authorization") || "").replace(/^Bearer /, "");
  if (!jwt) return json({ error: "Harus login dulu" }, 401, cors);
  const ur = await fetch(`${env.SUPABASE_URL}/auth/v1/user`, {
    headers: { apikey: env.SUPABASE_ANON_KEY, Authorization: `Bearer ${jwt}` },
  });
  if (!ur.ok) return json({ error: "Sesi tidak valid" }, 401, cors);
  const user = await ur.json();

  const { order_id } = await req.json().catch(() => ({}));
  if (!order_id) return json({ error: "order_id kosong" }, 400, cors);

  const or = await sb(env, `orders?id=eq.${encodeURIComponent(order_id)}&user_id=eq.${user.id}&select=*,order_items(*)`);
  const [order] = await or.json();
  if (!order) return json({ error: "Pesanan tidak ditemukan" }, 404, cors);
  if (order.status !== "pending") return json({ error: "Pesanan tidak menunggu pembayaran" }, 409, cors);
  const base = env.MIDTRANS_PRODUCTION === "true" ? "https://app.midtrans.com" : "https://app.sandbox.midtrans.com";
  if (order.payment_ref) // pakai tagihan yang sama
    return json({ token: order.payment_ref, redirect_url: `${base}/snap/v2/vtweb/${order.payment_ref}` }, 200, cors);

  // Harga selalu dari database, bukan dari browser
  const items = order.order_items.map((i) => ({
    id: String(i.product_id), price: Number(i.price), quantity: i.qty, name: String(i.name).slice(0, 50),
  }));
  if (Number(order.shipping_cost) > 0)
    items.push({ id: "ongkir", price: Number(order.shipping_cost), quantity: 1, name: "Ongkos kirim" });
  const gross = items.reduce((a, i) => a + i.price * i.quantity, 0);

  const [prof] = await (await sb(env, `profiles?id=eq.${user.id}&select=name,phone`)).json();
  const mr = await fetch(`${base}/snap/v1/transactions`, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      accept: "application/json",
      Authorization: "Basic " + btoa(env.MIDTRANS_SERVER_KEY + ":"),
    },
    body: JSON.stringify({
      transaction_details: { order_id: order.id, gross_amount: gross },
      item_details: items,
      customer_details: { first_name: prof?.name || "Pelanggan", email: user.email, phone: prof?.phone || undefined },
    }),
  });
  const m = await mr.json();
  if (!mr.ok) return json({ error: "Gagal membuat pembayaran", detail: m.error_messages }, 502, cors);

  await sb(env, `orders?id=eq.${encodeURIComponent(order.id)}`, {
    method: "PATCH", body: JSON.stringify({ payment_ref: m.token }),
  });
  return json({ token: m.token, redirect_url: m.redirect_url }, 200, cors);
}

async function notify(req, env) {
  const n = await req.json().catch(() => null);
  if (!n || !n.order_id) return json({ error: "bad request" }, 400);

  // Verifikasi bahwa notifikasi benar dari Midtrans
  const expect = await sha512(n.order_id + n.status_code + n.gross_amount + env.MIDTRANS_SIGNATURE_KEY);
  if (!safeEq(expect, String(n.signature_key || ""))) return json({ error: "signature" }, 403);

  const [order] = await (await sb(env, `orders?id=eq.${encodeURIComponent(n.order_id)}&select=id,status,total,shipping_cost`)).json();
  if (!order) return json({ ok: true });
  if (Math.round(Number(n.gross_amount)) !== Number(order.total) + Number(order.shipping_cost))
    return json({ error: "nominal tidak cocok" }, 400);

  const ts = n.transaction_status;
  const paid = ts === "settlement" || (ts === "capture" && n.fraud_status === "accept");
  if (paid && order.status === "pending") {
    await sb(env, `orders?id=eq.${encodeURIComponent(order.id)}&status=eq.pending`, {
      method: "PATCH", body: JSON.stringify({ status: "paid" }),
    });
  } else if (["expire", "cancel", "deny"].includes(ts) && order.status === "pending") {
    await sb(env, "rpc/system_cancel_order", { method: "POST", body: JSON.stringify({ oid: order.id }) });
  }
  return json({ ok: true });
}

export default {
  async fetch(req, env) {
    const url = new URL(req.url);
    const cors = {
      "access-control-allow-origin": env.ALLOWED_ORIGIN,
      "access-control-allow-headers": "authorization, content-type",
      "access-control-allow-methods": "POST, OPTIONS",
      vary: "origin",
    };
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
    if (req.method !== "POST") return json({ error: "not found" }, 404);
    try {
      if (url.pathname === "/api/pay") return await pay(req, env, cors);
      if (url.pathname === "/api/midtrans-notify") return await notify(req, env);
    } catch (e) {
      return json({ error: "server error" }, 500, cors);
    }
    return json({ error: "not found" }, 404);
  },
};
