// Delivers the leased booking-alert outbox through Firebase Cloud Messaging.
// Only opaque identifiers, routing metadata and a device-encrypted notice
// travel via FCM. Never log the service-only claim response or device keys.

type JsonMap = Record<string, unknown>;
type Fetcher = typeof fetch;

export type Installation = {
  installation_id: string;
  token: string;
  notice_key?: string;
  notice?: {name: string; service: string; time: string; expires: number};
};
export type PushJob = {
  outbox_id: string;
  event_id: string;
  lease_token: string;
  attempt: number;
  installations: Installation[];
  entity?: string;
  booking_kind?: string;
  booking_status?: string;
};

export type SenderStats = {
  claimed: number;
  sent: number;
  retried: number;
  failed: number;
  invalidTokens: number;
};

type ServiceAccount = {
  project_id: string;
  client_email: string;
  private_key: string;
  token_uri?: string;
};

const TOKEN_URI = "https://oauth2.googleapis.com/token";
const FCM_SCOPE = "https://www.googleapis.com/auth/firebase.messaging";
const SEND_TIMEOUT_MS = 12_000;
const RPC_TIMEOUT_MS = 15_000;

function jsonResponse(body: JsonMap, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8" },
  });
}

/** Compare the scheduler secret without an early character mismatch exit. */
export function constantTimeEquals(actual: string, expected: string): boolean {
  const a = new TextEncoder().encode(actual);
  const b = new TextEncoder().encode(expected);
  let diff = a.length ^ b.length;
  const length = Math.max(a.length, b.length);
  for (let i = 0; i < length; i++) diff |= (a[i] ?? 0) ^ (b[i] ?? 0);
  return diff === 0;
}

function base64Url(bytes: Uint8Array): string {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replaceAll("+", "-").replaceAll("/", "_").replace(
    /=+$/u,
    "",
  );
}

function encodeBase64Url(value: unknown): string {
  return base64Url(new TextEncoder().encode(JSON.stringify(value)));
}

function decodePrivateKey(pem: string): Uint8Array {
  const body = pem
    .replace(/-----BEGIN PRIVATE KEY-----/gu, "")
    .replace(/-----END PRIVATE KEY-----/gu, "")
    .replace(/\s/gu, "");
  if (!body) throw new Error("invalid_fcm_credentials");
  try {
    return Uint8Array.from(atob(body), (c) => c.charCodeAt(0));
  } catch {
    throw new Error("invalid_fcm_credentials");
  }
}

/** Make a short-lived OAuth assertion for the Firebase Messaging scope. */
export async function createGoogleAccessToken(
  account: ServiceAccount,
  fetcher: Fetcher = fetch,
  nowSeconds = Math.floor(Date.now() / 1000),
): Promise<{ accessToken: string; expiresIn: number }> {
  if (!account.project_id || !account.client_email || !account.private_key) {
    throw new Error("invalid_fcm_credentials");
  }
  const tokenUri = account.token_uri || TOKEN_URI;
  if (tokenUri !== TOKEN_URI) throw new Error("invalid_fcm_credentials");

  const unsigned = `${encodeBase64Url({ alg: "RS256", typ: "JWT" })}.${
    encodeBase64Url({
      iss: account.client_email,
      scope: FCM_SCOPE,
      aud: TOKEN_URI,
      iat: nowSeconds,
      exp: nowSeconds + 3600,
    })
  }`;
  const privateKey = decodePrivateKey(account.private_key);
  const pkcs8 = new ArrayBuffer(privateKey.byteLength);
  new Uint8Array(pkcs8).set(privateKey);
  const key = await crypto.subtle.importKey(
    "pkcs8",
    pkcs8,
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5",
    key,
    new TextEncoder().encode(unsigned),
  );
  const assertion = `${unsigned}.${base64Url(new Uint8Array(signature))}`;

  const response = await fetcher(TOKEN_URI, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion,
    }),
    signal: AbortSignal.timeout(SEND_TIMEOUT_MS),
  });
  const payload = await safeJson(response);
  const accessToken = typeof payload.access_token === "string"
    ? payload.access_token
    : "";
  if (!response.ok || !accessToken) throw new Error("fcm_auth_failed");
  const expiresIn = typeof payload.expires_in === "number"
    ? Math.min(3600, Math.max(60, payload.expires_in))
    : 3600;
  return { accessToken, expiresIn };
}

function cachedAccessToken(
  account: ServiceAccount,
  fetcher: Fetcher,
  clock: () => number = Date.now,
): () => Promise<string> {
  let cached: { value: string; expiresAt: number } | undefined;
  let inFlight: Promise<string> | undefined;
  const issue = async () => {
    const now = clock();
    if (cached && cached.expiresAt > now + 60_000) return cached.value;
    const result = await createGoogleAccessToken(
      account,
      fetcher,
      Math.floor(now / 1000),
    );
    cached = {
      value: result.accessToken,
      expiresAt: now + result.expiresIn * 1000,
    };
    return cached.value;
  };
  return () => inFlight ??= issue().finally(() => { inFlight = undefined; });
}

// Share one short-lived grant only within this worker and credential set.
let warmSender: {
  credentials: string;
  fetcher: Fetcher;
  token: () => Promise<string>;
} | undefined;

async function safeJson(response: Response): Promise<JsonMap> {
  try {
    const value: unknown = await response.json();
    return value && typeof value === "object" && !Array.isArray(value)
      ? value as JsonMap
      : {};
  } catch {
    return {};
  }
}

export function buildFcmMessage(
  token: string,
  eventId: string,
  deliveryId: string,
  details: {
    entity?: string;
    bookingKind?: string;
    bookingStatus?: string;
    devicePosted?: boolean;
    sealed?: string;
  } = {},
): JsonMap {
  const isQueue = details.entity === "queue_patients";
  const kind = details.bookingKind === "review" ? "review" : "new";
  const statusLabels: Record<string, string> = isQueue
    ? { waiting: "في الانتظار", done: "مكتمل" }
    : {
      pending: "قادم",
      scheduled: "مجدول",
      upcoming: "قادم",
      completed: "مكتمل",
      cancelled: "ملغى",
      no_show: "لم يحضر",
    };
  const requestedStatus = details.bookingStatus ?? "";
  const status = Object.hasOwn(statusLabels, requestedStatus)
    ? statusLabels[requestedStatus]
    : isQueue
    ? "في الانتظار"
    : "مجدول";
  const title = isQueue
    ? kind === "review" ? "مراجعة في الدور" : "دور جديد"
    : kind === "review"
    ? "موعد متابعة"
    : "موعد جديد";
  return {
    message: {
      token,
      ...(!details.devicePosted && {notification: {
        title,
        body: `الحالة: ${status}`,
      }}),
      data: {
        type: "booking_alert",
        ...(details.devicePosted && { schema: "9" }),
        ...(details.sealed && { sealed: details.sealed }),
        event_id: eventId,
        delivery_id: deliveryId,
        entity: isQueue ? "queue_patients" : "appointments",
        booking_kind: kind,
        booking_status: details.bookingStatus &&
            Object.hasOwn(statusLabels, details.bookingStatus)
          ? details.bookingStatus
          : isQueue
          ? "waiting"
          : "scheduled",
      },
      android: {
        priority: "HIGH",
        ...(details.devicePosted ? { ttl: details.sealed ? "240s" : "900s" } : {notification: {
          channel_id: "booking_alerts",
          tag: eventId,
        }}),
      },
    },
  };
}

type Delivery = "sent" | "invalid" | "retry";

function fcmErrorCode(payload: JsonMap): string {
  const error = payload.error && typeof payload.error === "object"
    ? payload.error as JsonMap
    : {};
  const details = Array.isArray(error.details) ? error.details : [];
  for (const detail of details) {
    if (!detail || typeof detail !== "object") continue;
    const d = detail as JsonMap;
    if (
      typeof d.errorCode === "string" && /^[A-Z_]{2,40}$/u.test(d.errorCode)
    ) {
      return d.errorCode;
    }
  }
  return typeof error.status === "string" &&
      /^[A-Z_]{2,40}$/u.test(error.status)
    ? error.status
    : "FCM_SEND_FAILED";
}

export function classifyFcmResponse(
  response: Response,
  payload: JsonMap,
): Delivery {
  if (response.ok) return "sent";
  const code = fcmErrorCode(payload);
  if (code === "UNREGISTERED") {
    return "invalid";
  }
  return "retry";
}

function safeErrorCode(code: string): string {
  const value = code.toLowerCase().replace(/[^a-z0-9_/-]/gu, "_").slice(0, 80);
  return value || "push_failed";
}

async function rpc(
  baseUrl: string,
  serviceKey: string,
  name: string,
  body: JsonMap,
  fetcher: Fetcher,
): Promise<JsonMap> {
  const response = await fetcher(
    `${baseUrl.replace(/\/+$/u, "")}/rest/v1/rpc/${name}`,
    {
      method: "POST",
      headers: {
        apikey: serviceKey,
        Authorization: `Bearer ${serviceKey}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(RPC_TIMEOUT_MS),
    },
  );
  const payload = await safeJson(response);
  if (!response.ok) throw new Error(`supabase_${name}_failed`);
  return payload;
}

function validJob(value: unknown): value is PushJob {
  if (!value || typeof value !== "object") return false;
  const job = value as Partial<PushJob>;
  return typeof job.outbox_id === "string" &&
    typeof job.event_id === "string" &&
    typeof job.lease_token === "string" && Number.isInteger(job.attempt) &&
    Array.isArray(job.installations) &&
    job.installations.every((item) =>
      item && typeof item.installation_id === "string" &&
      typeof item.token === "string"
    );
}

export async function sealBookingNotice(
  device: Installation, eventId: string, deliveryId: string, cancelled: boolean,
): Promise<string> {
  if (!device.notice || !device.notice_key) throw new Error("missing_installation_key");
  const raw = Uint8Array.from(atob(device.notice_key), c => c.charCodeAt(0));
  const key = await crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt"]);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const encoder = new TextEncoder();
  const additionalData = encoder.encode(`booking10:${eventId}:${deliveryId}`);
  const { name, service, time, expires } = device.notice;
  const plain = encoder.encode(JSON.stringify({name,service,time,expires,cancelled}));
  const cipher = await crypto.subtle.encrypt(
    {name: "AES-GCM", iv, additionalData, tagLength: 128}, key, plain,
  );
  return base64Url(new Uint8Array([...iv, ...new Uint8Array(cipher)]));
}

async function deliverOne(
  projectId: string,
  accessToken: string,
  job: PushJob,
  installation: Installation,
  fetcher: Fetcher,
): Promise<Delivery> {
  const response = await fetcher(
    `https://fcm.googleapis.com/v1/projects/${
      encodeURIComponent(projectId)
    }/messages:send`,
    {
      method: "POST",
      headers: {
        Authorization: `Bearer ${accessToken}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify(
        buildFcmMessage(installation.token, job.event_id, job.outbox_id, {
          devicePosted: /^v(9|10)_/.test(installation.installation_id),
          sealed: installation.installation_id.startsWith("v10_")
            ? await sealBookingNotice(installation, job.event_id, job.outbox_id,
                job.booking_status === "cancelled")
            : undefined,
          entity: job.entity,
          bookingKind: job.booking_kind,
          bookingStatus: job.booking_status,
        }),
      ),
      signal: AbortSignal.timeout(SEND_TIMEOUT_MS),
    },
  );
  return classifyFcmResponse(response, await safeJson(response));
}

/**
 * One delivery outbox row represents one member account, which may have
 * multiple Android installations. We send to each installation with the same
 * notification tag, so retries replace duplicate tray entries on a device.
 */
async function processJob(
  projectId: string,
  accessToken: string,
  job: PushJob,
  fetcher: Fetcher,
  complete: (args: {
    p_outbox_id: string;
    p_lease_token: string;
    p_state: string;
    p_error_code: string | null;
    p_invalid_tokens: string[];
  }) => Promise<void>,
): Promise<Pick<SenderStats, "sent" | "retried" | "failed" | "invalidTokens">> {
  const installations = job.installations;
  const results = new Array<Delivery>(installations.length);
  await mapLimit(installations, 4, async (installation, index) => {
    try {
      results[index] = await deliverOne(
        projectId,
        accessToken,
        job,
        installation,
        fetcher,
      );
    } catch {
      results[index] = "retry";
    }
  });
  const invalidTokens: string[] = [];
  let sent = 0;
  let retriable = installations.length === 0;
  for (let i = 0; i < results.length; i++) {
    const result = results[i];
    if (result === "sent") {
      sent++;
    } else if (result === "invalid") {
      invalidTokens.push(installations[i].token);
    } else {
      retriable = true;
    }
  }

  // Finish on at least one accepted device. If every request failed transiently,
  // keep the member-level outbox retryable; stale tokens are removed atomically.
  const state = sent > 0 ? "sent" : retriable ? "retry" : "failed";
  const errorCode = sent > 0
    ? null
    : retriable
    ? "fcm_retryable"
    : "invalid_tokens";
  await complete({
    p_outbox_id: job.outbox_id,
    p_lease_token: job.lease_token,
    p_state: state,
    p_error_code: errorCode,
    p_invalid_tokens: invalidTokens,
  });
  return {
    sent: state === "sent" ? 1 : 0,
    retried: state === "retry" ? 1 : 0,
    failed: state === "failed" ? 1 : 0,
    invalidTokens: invalidTokens.length,
  };
}

async function mapLimit<T>(
  values: T[],
  limit: number,
  task: (value: T, index: number) => Promise<void>,
): Promise<void> {
  let next = 0;
  const workers = Array.from(
    { length: Math.min(limit, values.length) },
    async () => {
      while (true) {
        const index = next++;
        if (index >= values.length) return;
        await task(values[index], index);
      }
    },
  );
  await Promise.all(workers);
}

export async function dispatchBookingPushes(args: {
  baseUrl: string;
  serviceKey: string;
  projectId: string;
  accessToken: string;
  fetcher?: Fetcher;
}): Promise<SenderStats> {
  const fetcher = args.fetcher ?? fetch;
  const claimed = await rpc(
    args.baseUrl,
    args.serviceKey,
    "claim_booking_push_outbox",
    { p_limit: 50, p_lease_seconds: 120 },
    fetcher,
  );
  const rawJobs = Array.isArray(claimed.jobs) ? claimed.jobs : [];
  const jobs = rawJobs.filter(validJob);
  const stats: SenderStats = {
    claimed: jobs.length,
    sent: 0,
    retried: 0,
    failed: 0,
    invalidTokens: 0,
  };
  await mapLimit(jobs, 4, async (job) => {
    try {
      const result = await processJob(
        args.projectId,
        args.accessToken,
        job,
        fetcher,
        async (body) => {
          const response = await rpc(
            args.baseUrl,
            args.serviceKey,
            "complete_booking_push_outbox",
            body,
            fetcher,
          );
          if (response.ok !== true) throw new Error("push_completion_failed");
        },
      );
      stats.sent += result.sent;
      stats.retried += result.retried;
      stats.failed += result.failed;
      stats.invalidTokens += result.invalidTokens;
    } catch {
      // The DB lease expires on an RPC/claim completion outage; continue
      // processing other independently leased accounts in this batch.
      stats.retried++;
    }
  });
  return stats;
}

function parseServiceAccount(raw: string): ServiceAccount {
  try {
    const value: unknown = JSON.parse(raw);
    if (!value || typeof value !== "object" || Array.isArray(value)) {
      throw new Error("invalid_fcm_credentials");
    }
    return value as ServiceAccount;
  } catch {
    throw new Error("invalid_fcm_credentials");
  }
}

function constantTimeEqualsHeader(request: Request, expected: string): boolean {
  const received = request.headers.get("x-booking-push-secret") ?? "";
  return constantTimeEquals(received, expected);
}

export async function handleRequest(
  request: Request,
  env: Pick<Deno.Env, "get"> = Deno.env,
  fetcher: Fetcher = fetch,
): Promise<Response> {
  if (request.method !== "POST") {
    return jsonResponse({ ok: false, error: "method_not_allowed" }, 405);
  }
  const workerSecret = env.get("BOOKING_PUSH_WORKER_SECRET") ?? "";
  if (
    workerSecret.length < 32 || !constantTimeEqualsHeader(request, workerSecret)
  ) {
    return jsonResponse({ ok: false, error: "unauthorized" }, 401);
  }

  const baseUrl = env.get("SUPABASE_URL") ?? "";
  const serviceKey = env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const credentialsRaw = env.get("FCM_SERVICE_ACCOUNT_JSON") ?? "";
  if (!baseUrl || !serviceKey || !credentialsRaw) {
    return jsonResponse({ ok: false, error: "sender_not_configured" }, 500);
  }
  // The gateway is configured to verify JWTs, and this explicit check keeps
  // the function service-role-only even if someone changes that setting later.
  if (
    !constantTimeEquals(
      request.headers.get("authorization") ?? "",
      `Bearer ${serviceKey}`,
    )
  ) {
    return jsonResponse({ ok: false, error: "unauthorized" }, 401);
  }

  try {
    const account = parseServiceAccount(credentialsRaw);
    if (warmSender?.credentials !== credentialsRaw || warmSender.fetcher !== fetcher) {
      warmSender = {credentials: credentialsRaw, fetcher, token: cachedAccessToken(account, fetcher)};
    }
    const accessToken = await warmSender.token();
    const stats = await dispatchBookingPushes({
      baseUrl,
      serviceKey,
      projectId: account.project_id,
      accessToken,
      fetcher,
    });
    console.log("booking push batch completed", stats);
    return jsonResponse({ ok: true, ...stats });
  } catch (error) {
    // Do not log exception text or provider response bodies: they may contain
    // credentials, installation tokens, or request identifiers.
    const code =
      error instanceof Error && /^[a-z0-9_/-]{1,80}$/u.test(error.message)
        ? error.message
        : "sender_failed";
    console.error("booking push batch failed", safeErrorCode(code));
    return jsonResponse({ ok: false, error: safeErrorCode(code) }, 500);
  }
}

if (import.meta.main) {
  Deno.serve((request) => handleRequest(request));
}
