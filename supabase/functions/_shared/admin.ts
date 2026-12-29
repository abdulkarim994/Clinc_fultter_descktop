// Shared helpers for admin edge functions.
// - CORS headers
// - service-role client (privileged work)
// - caller identity + is_admin() gate from the Authorization header
import { createClient, SupabaseClient } from "jsr:@supabase/supabase-js@2";

export const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
};

export function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE_ROLE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY") ?? "";

// Privileged client for all server-side reads/writes.
export function serviceClient(): SupabaseClient {
  return createClient(SUPABASE_URL, SERVICE_ROLE, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

// Result of an admin gate check.
export interface AdminCtx {
  ok: boolean;
  status: number;
  userId?: string;
  email?: string;
  error?: string;
  admin: SupabaseClient; // service-role client (privileged work: Auth admin API)
  user: SupabaseClient;  // caller-JWT client (call SECURITY DEFINER admin RPCs via this)
}

// Verify the caller's JWT (from Authorization: Bearer <token>) and require that
// the caller is present in public.admins via the SECURITY DEFINER is_admin() RPC.
export async function requireAdmin(req: Request): Promise<AdminCtx> {
  const admin = serviceClient();
  const authHeader = req.headers.get("Authorization") ?? "";
  const token = authHeader.replace(/^Bearer\s+/i, "").trim();

  // User-scoped client bound to the caller's JWT — this is what carries
  // auth.uid(), so SECURITY DEFINER admin RPCs (which call is_admin()) MUST be
  // invoked through it, never through the service-role client.
  const userClient = createClient(SUPABASE_URL, ANON_KEY || SERVICE_ROLE, {
    global: { headers: { Authorization: `Bearer ${token}` } },
    auth: { persistSession: false, autoRefreshToken: false },
  });

  if (!token) {
    return { ok: false, status: 401, error: "missing bearer token", admin, user: userClient };
  }

  const { data: userData, error: userErr } = await userClient.auth.getUser();
  if (userErr || !userData?.user) {
    return { ok: false, status: 401, error: "invalid token", admin, user: userClient };
  }

  // is_admin() runs as the caller (RLS/auth.uid() honoured).
  const { data: isAdmin, error: rpcErr } = await userClient.rpc("is_admin");
  if (rpcErr) {
    return { ok: false, status: 500, error: rpcErr.message, admin, user: userClient };
  }
  if (isAdmin !== true) {
    return { ok: false, status: 403, error: "not authorized", admin, user: userClient };
  }

  return {
    ok: true,
    status: 200,
    userId: userData.user.id,
    email: userData.user.email ?? undefined,
    admin,
    user: userClient,
  };
}
