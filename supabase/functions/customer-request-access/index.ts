import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { createRemoteJWKSet, jwtVerify } from "https://deno.land/x/jose@v5.9.6/index.ts";

const PROJECT_ID = "sell-my-phone-f9025";
const ADMIN_EMAIL = "kishanbharti438@gmail.com";
const JWKS = createRemoteJWKSet(new URL("https://www.googleapis.com/service_accounts/v1/jwk/securetoken@system.gserviceaccount.com"));
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json"
};
const reply = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: cors });
const supabase = createClient(
  Deno.env.get("SUPABASE_URL")!,
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!
);
const pepper = Deno.env.get("PIN_PEPPER");
if (!pepper) console.error("PIN_PEPPER secret is not configured");

async function verifyFirebase(req: Request) {
  const auth = req.headers.get("Authorization") || "";
  const token = auth.startsWith("Bearer ") ? auth.slice(7) : "";
  if (!token) throw new Error("AUTH_REQUIRED");
  const { payload } = await jwtVerify(token, JWKS, {
    issuer: `https://securetoken.google.com/${PROJECT_ID}`,
    audience: PROJECT_ID
  });
  return payload;
}
async function hashPin(mobile: string, pin: string) {
  const bytes = new TextEncoder().encode(`${pepper}:${mobile}:${pin}`);
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return [...new Uint8Array(digest)].map(x => x.toString(16).padStart(2, "0")).join("");
}
function safePayload(p: Record<string, unknown>) {
  const allowed = ["name","mobile","city","company","model","ram","storage","age","condition","price","details","photoURL","status","offerPrice","inspectionResult"];
  const out: Record<string, unknown> = {};
  for (const key of allowed) if (p[key] !== undefined) out[key] = p[key];
  return out;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply({ error: "Method not allowed" }, 405);
  if (!pepper) return reply({ error: "Server is not configured" }, 500);
  try {
    const body = await req.json();
    const action = body?.action;

    if (action === "register") {
      const user = await verifyFirebase(req);
      // Any valid Firebase account may register its own request; UID ownership is enforced below.
      const requestId = String(body.requestId || "");
      const mobile = String(body.mobile || "");
      const pin = String(body.pin || "");
      if (!/^[A-Za-z0-9_-]{10,150}$/.test(requestId) || !/^\d{10}$/.test(mobile) || !/^\d{6}$/.test(pin))
        return reply({ error: "Invalid request details" }, 400);
      if (String(user.sub) !== String(body.customerUid || "")) return reply({ error: "User mismatch" }, 403);
      const { error } = await supabase.from("customer_requests_private").upsert({
        request_id: requestId, mobile, customer_uid: String(user.sub),
        pin_hash: await hashPin(mobile, pin), safe_payload: safePayload(body.payload && typeof body.payload === "object" ? body.payload : {}), updated_at: new Date().toISOString()
      }, { onConflict: "request_id" });
      if (error) throw error;
      return reply({ ok: true });
    }

    if (action === "sync") {
      const user = await verifyFirebase(req);
      if (user.email !== ADMIN_EMAIL || user.email_verified !== true) return reply({ error: "Admin only" }, 403);
      const requestId = String(body.requestId || "");
      const payload = body.payload && typeof body.payload === "object" ? body.payload : {};
      if (!/^[A-Za-z0-9_-]{10,150}$/.test(requestId)) return reply({ error: "Invalid request ID" }, 400);
      const { error } = await supabase.from("customer_requests_private")
        .update({ safe_payload: safePayload(payload), updated_at: new Date().toISOString() })
        .eq("request_id", requestId);
      if (error) throw error;
      return reply({ ok: true });
    }

    if (action === "lookup") {
      const mobile = String(body.mobile || "");
      const pin = String(body.pin || "");
      if (!/^\d{10}$/.test(mobile) || !/^\d{6}$/.test(pin)) return reply({ error: "मोबाइल नंबर या PIN सही नहीं है।" }, 400);
      const ip = req.headers.get("cf-connecting-ip") || req.headers.get("x-forwarded-for")?.split(",")[0]?.trim() || "unknown";
      const limiterKey = await hashPin(mobile, ip.slice(0, 80));
      const { data: allowed, error: limitError } = await supabase.rpc("consume_customer_lookup", { p_lookup_key: limiterKey });
      if (limitError) throw limitError;
      if (!allowed) return reply({ error: "बहुत प्रयास हो गए। 15 मिनट बाद फिर कोशिश करें।" }, 429);
      const { data, error } = await supabase.from("customer_requests_private")
        .select("request_id,pin_hash,safe_payload").eq("mobile", mobile).limit(20);
      if (error) throw error;
      const wanted = await hashPin(mobile, pin);
      const matches = (data || []).filter(row => row.pin_hash === wanted);
      if (!matches.length) return reply({ error: "मोबाइल नंबर या PIN सही नहीं है।" }, 401);
      return reply({ requests: matches.map(row => ({ requestId: row.request_id, ...(row.safe_payload || {}) })) });
    }
    return reply({ error: "Unknown action" }, 400);
  } catch (error) {
    console.error("customer-request-access:", error);
    const message = error instanceof Error ? error.message : "Request failed";
    const status = message === "AUTH_REQUIRED" ? 401 : 400;
    return reply({ error: status === 401 ? "Login required" : "Request failed" }, status);
  }
});
