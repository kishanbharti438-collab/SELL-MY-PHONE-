import { createClient, type SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";

type Database = {
  public: {
    Tables: {
      customer_requests_private: {
        Row: { request_id: string; mobile: string; customer_uid: string; pin_hash: string; safe_payload: any; updated_at: string };
        Insert: { request_id: string; mobile: string; customer_uid: string; pin_hash: string; safe_payload?: any; updated_at?: string };
        Update: { request_id?: string; mobile?: string; customer_uid?: string; pin_hash?: string; safe_payload?: any; updated_at?: string };
        Relationships: [];
      };
      customer_offers: {
        Row: { id: string; request_id: string; mobile: string; amount_inr: number; currency: string; status: string; expires_at: string; created_by: string; created_at: string; decided_at: string | null; decision_source: string | null };
        Insert: { id?: string; request_id: string; mobile: string; amount_inr: number; currency?: string; status?: string; expires_at: string; created_by: string; created_at?: string; decided_at?: string | null; decision_source?: string | null };
        Update: { id?: string; request_id?: string; mobile?: string; amount_inr?: number; currency?: string; status?: string; expires_at?: string; created_by?: string; created_at?: string; decided_at?: string | null; decision_source?: string | null };
        Relationships: [];
      };
    };
    Views: {};
    Functions: {
      consume_customer_lookup: { Args: { p_lookup_key: string }; Returns: boolean };
      create_customer_offer: { Args: { p_request_id: string; p_mobile: string; p_amount_inr: number; p_expires_at: string; p_admin_email: string }; Returns: string };
      decide_customer_offer: { Args: { p_offer_id: string; p_request_id: string; p_mobile: string; p_pin_hash: string; p_decision: string }; Returns: any };
      expire_customer_offers: { Args: { p_request_id: string }; Returns: number };
    };
    Enums: {};
    CompositeTypes: {};
  };
};

import { createRemoteJWKSet, jwtVerify } from "https://deno.land/x/jose@v5.9.6/index.ts";

const PROJECT_ID = Deno.env.get("FIREBASE_PROJECT_ID") || "";
const ADMIN_EMAIL = "bhumipandit2025@gmail.com";
const JWKS = createRemoteJWKSet(new URL("https://www.googleapis.com/service_accounts/v1/jwk/securetoken@system.gserviceaccount.com"));
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
  "Cache-Control": "no-store"
};
const reply = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: cors });
let supabase: SupabaseClient<Database> | undefined;
function db() {
  const url = Deno.env.get("SUPABASE_URL");
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !key) throw new Error("SERVER_NOT_CONFIGURED");
  if (!supabase) supabase = createClient<Database>(url, key);
  return supabase;
}
const pepper = Deno.env.get("PIN_PEPPER");

async function verifyFirebase(req: Request) {
  if (!PROJECT_ID) throw new Error("SERVER_NOT_CONFIGURED");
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
async function verifyPin(mobile: string, pin: string, ip: string, requestId: string) {
  if (!/^\d{10}$/.test(mobile) || !/^\d{6}$/.test(pin)
      || !/^[A-Za-z0-9_-]{10,150}$/.test(requestId)) throw new Error("INVALID_CREDENTIALS");
  const limiterKey = await hashPin(mobile, ip.slice(0, 80));
  const { data: allowed, error: limitError } = await db().rpc("consume_customer_lookup", { p_lookup_key: limiterKey });
  if (limitError) throw limitError;
  if (!allowed) throw new Error("RATE_LIMITED");
  const wanted = await hashPin(mobile, pin);
  const { data, error } = await db().from("customer_requests_private")
    .select("request_id,mobile").eq("mobile", mobile).eq("request_id", requestId).eq("pin_hash", wanted).limit(1);
  if (error) throw error;
  const match = data?.[0];
  if (!match) throw new Error("INVALID_CREDENTIALS");
  return match;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply({ error: "Method not allowed" }, 405);
  if (!PROJECT_ID || !pepper || pepper.length < 32 || !Deno.env.get("SUPABASE_URL") || !Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"))
    return reply({ error: "Server is not configured" }, 500);
  try {
    const body = await req.json();
    const action = String(body?.action || "");

    if (action === "create_offer") {
      const user = await verifyFirebase(req);
      if (user.email !== ADMIN_EMAIL || user.email_verified !== true) return reply({ error: "Admin only" }, 403);
      const requestId = String(body.requestId || "");
      const mobile = String(body.mobile || "");
      const amount = Number(body.amountInr);
      const days = Number(body.validDays ?? 7);
      if (!/^[A-Za-z0-9_-]{10,150}$/.test(requestId) || !/^\d{10}$/.test(mobile)
          || !Number.isSafeInteger(amount) || amount < 1 || amount > 1000000 || !Number.isInteger(days) || days < 1 || days > 30) {
        return reply({ error: "Invalid offer details" }, 400);
      }
      const expiresAt = new Date(Date.now() + days * 86400000).toISOString();
      const { data, error } = await db().rpc("create_customer_offer", {
        p_request_id: requestId, p_mobile: mobile, p_amount_inr: amount,
        p_expires_at: expiresAt, p_admin_email: String(user.email)
      });
      if (error) throw error;
      return reply({ ok: true, offerId: data, expiresAt });
    }

    if (action === "admin_get_offers") {
      const user = await verifyFirebase(req);
      if (user.email !== ADMIN_EMAIL || user.email_verified !== true) return reply({ error: "Admin only" }, 403);
      const requestId = String(body.requestId || "");
      if (!/^[A-Za-z0-9_-]{10,150}$/.test(requestId)) return reply({ error: "Invalid request ID" }, 400);
      const { error: expiryError } = await db().rpc("expire_customer_offers", { p_request_id: requestId });
      if (expiryError) throw expiryError;
      const { data, error } = await db().from("customer_offers")
        .select("id,amount_inr,status,expires_at,created_at,decided_at")
        .eq("request_id", requestId).order("created_at", { ascending: false }).limit(20);
      if (error) throw error;
      return reply({ offers: data || [] });
    }

    if (action === "get_offers" || action === "decide_offer") {
      const mobile = String(body.mobile || "");
      const pin = String(body.pin || "");
      const ip = req.headers.get("cf-connecting-ip")
        || req.headers.get("x-forwarded-for")?.split(",")[0]?.trim()
        || "unknown";
      const requestId = String(body.requestId || "");
      const request = await verifyPin(mobile, pin, ip, requestId);
      if (requestId !== request.request_id) return reply({ error: "Invalid request" }, 404);

      if (action === "get_offers") {
        const { error: expiryError } = await db().rpc("expire_customer_offers", { p_request_id: requestId });
        if (expiryError) throw expiryError;
        const { data, error } = await db().from("customer_offers")
          .select("id,request_id,amount_inr,currency,status,expires_at,created_at,decided_at")
          .eq("request_id", requestId).order("created_at", { ascending: false }).limit(20);
        if (error) throw error;
        return reply({ offers: data || [] });
      }

      const offerId = String(body.offerId || "");
      const decision = String(body.decision || "");
      if (!/^[0-9a-f-]{36}$/i.test(offerId) || !["accepted","rejected"].includes(decision))
        return reply({ error: "Invalid decision" }, 400);
      const { data, error } = await db().rpc("decide_customer_offer", {
        p_offer_id: offerId, p_request_id: requestId, p_mobile: mobile,
        p_pin_hash: await hashPin(mobile, pin), p_decision: decision
      });
      if (error) throw error;
      return reply({ ok: true, result: data });
    }
    return reply({ error: "Unknown action" }, 400);
  } catch (error) {
    console.error("customer-offers:", error);
    const message = error instanceof Error ? error.message : "";
    if (message === "SERVER_NOT_CONFIGURED") return reply({ error: "Server is not configured" }, 500);
    if (message === "AUTH_REQUIRED") return reply({ error: "Login required" }, 401);
    if (message === "RATE_LIMITED") return reply({ error: "बहुत प्रयास हो गए। 15 मिनट बाद फिर कोशिश करें।" }, 429);
    if (message === "INVALID_CREDENTIALS") return reply({ error: "मोबाइल नंबर या PIN सही नहीं है।" }, 401);
    return reply({ error: "Request could not be completed" }, 400);
  }
});
