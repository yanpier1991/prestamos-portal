// Función de Supabase: envía un aviso push al prestamista cuando un cliente manda una captura de Yape.
// Secretos necesarios (Edge Functions → Secrets): VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY.
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2.49.4";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const ok = (body: unknown = { ok: true }) =>
  new Response(JSON.stringify(body), { headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  let body: { id?: string; prueba?: string } = {};
  try { body = await req.json(); } catch { return ok({ ok: false }); }

  const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  webpush.setVapidDetails(
    "https://yanpier1991.github.io/prestamos-portal/",
    Deno.env.get("VAPID_PUBLIC_KEY")!,
    Deno.env.get("VAPID_PRIVATE_KEY")!,
  );

  // deno-lint-ignore no-explicit-any
  let subs: { endpoint: string; subscription: any }[] = [];
  let payload = { title: "", body: "", url: "./index.html" };

  if (body.prueba) {
    // Prueba: solo a una suscripción que ya esté guardada.
    const { data } = await sb.from("push_subs").select("endpoint, subscription").eq("endpoint", body.prueba);
    subs = data ?? [];
    payload = { title: "¡Avisos activados!", body: "Así te llegará cada Yape nuevo.", url: "./index.html" };
  } else if (body.id) {
    const { data: v } = await sb.from("comprobantes").select("id, owner, cliente, monto, avisado, creado").eq("id", body.id).maybeSingle();
    if (!v || v.avisado || Date.now() - new Date(v.creado).getTime() > 10 * 60 * 1000) return ok();
    await sb.from("comprobantes").update({ avisado: true }).eq("id", v.id);
    const { data: c } = await sb.from("clientes").select("nombre").eq("id", v.cliente).maybeSingle();
    const { data } = await sb.from("push_subs").select("endpoint, subscription").eq("owner", v.owner);
    subs = data ?? [];
    const { data: cf } = await sb.from("config").select("data").eq("owner", v.owner).maybeSingle();
    const mon = String(cf?.data?.moneda ?? "S/").trim() || "S/";
    const monto = v.monto ? mon + " " + Number(v.monto).toFixed(2) : "Captura por revisar";
    payload = { title: "Nuevo Yape de " + (c?.nombre ?? "un cliente"), body: monto, url: "./index.html" };
  } else return ok({ ok: false });

  let sent = 0;
  for (const s of subs) {
    try { await webpush.sendNotification(s.subscription, JSON.stringify(payload)); sent++; }
    catch (e) {
      const code = (e as { statusCode?: number }).statusCode;
      if (code === 404 || code === 410) await sb.from("push_subs").delete().eq("endpoint", s.endpoint);
    }
  }
  return ok({ ok: true, sent });
});
