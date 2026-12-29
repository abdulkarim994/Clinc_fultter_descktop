// admin-monitor (GET) — dashboard aggregate JSON.
// Auth: requires a valid JWT whose user is in public.admins (is_admin()).
// SQL facts (users/subscriptions/db/supabase_storage/storage_totals) come from
// the SECURITY DEFINER RPC public.admin_monitor_snapshot(). R2 usage is fetched
// here from the Cloudflare API using app_private.config.r2 creds; if creds are
// empty the r2 section is { configured:false, ... }.
//
// إصلاح 2026-08-05: استعلام GraphQL كان يرتّب بـdatetime دون إعلانه بُعداً
// فيرفضه الخادم دائماً («cannot order by datetime») — أُضيف dimensions{datetime}
// وتحقّقنا من الاستعلام المصحح مباشرة على واجهة Cloudflare قبل النشر.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { requireAdmin, json, corsHeaders } from "../_shared/admin.ts";

const R2_LIMIT = 10737418240; // 10 GB

interface R2Conf {
  account_id?: string;
  api_token?: string;
  bucket?: string;
  endpoint?: string;
}

async function fetchR2(conf: R2Conf) {
  const configured = !!(conf.account_id && conf.api_token);
  if (!configured) {
    return { configured: false, used_bytes: 0, objects: 0, limit_bytes: R2_LIMIT, buckets: [] };
  }
  try {
    // Cloudflare R2 usage via the GraphQL analytics API.
    const query =
      `query R2($ai:String!,$since:Time!){viewer{accounts(filter:{accountTag:$ai}){r2StorageAdaptiveGroups(limit:1,filter:{datetime_geq:$since},orderBy:[datetime_DESC]){max{objectCount payloadSize} dimensions{datetime}}}}}`;
    const since = new Date(Date.now() - 48 * 3600 * 1000).toISOString();
    const resp = await fetch("https://api.cloudflare.com/client/v4/graphql", {
      method: "POST",
      headers: {
        "Authorization": `Bearer ${conf.api_token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ query, variables: { ai: conf.account_id, since } }),
    });
    const data = await resp.json();
    const errs = data?.errors;
    if (Array.isArray(errs) && errs.length > 0) {
      return {
        configured: true,
        error: "R2 analytics unavailable",
        used_bytes: 0,
        objects: 0,
        limit_bytes: R2_LIMIT,
        buckets: conf.bucket ? [conf.bucket] : [],
      };
    }
    const grp = data?.data?.viewer?.accounts?.[0]?.r2StorageAdaptiveGroups?.[0]?.max;
    return {
      configured: true,
      used_bytes: Number(grp?.payloadSize ?? 0),
      objects: Number(grp?.objectCount ?? 0),
      limit_bytes: R2_LIMIT,
      buckets: conf.bucket ? [conf.bucket] : [],
    };
  } catch {
    return {
      configured: true,
      error: "R2 request failed",
      used_bytes: 0,
      objects: 0,
      limit_bytes: R2_LIMIT,
      buckets: conf.bucket ? [conf.bucket] : [],
    };
  }
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "GET") return json({ error: "method not allowed" }, 405);

  const ctx = await requireAdmin(req);
  if (!ctx.ok) return json({ error: ctx.error }, ctx.status);

  // SQL aggregate (admin-guarded definer RPC — call via caller JWT client).
  const { data: snap, error } = await ctx.user.rpc("admin_monitor_snapshot");
  if (error) return json({ error: error.message }, 500);

  // Only after the caller passes both admin checks. The config is never returned.
  const { data: cfg, error: configError } = await ctx.admin.rpc("monitor_r2_config_v5");
  const r2 = configError
    ? { configured: false, error: "R2 configuration unavailable" }
    : await fetchR2((cfg ?? {}) as R2Conf);

  const out = {
    ...(snap as Record<string, unknown>),
    r2,
    generated_at: new Date().toISOString(),
  };
  return json(out, 200);
});
