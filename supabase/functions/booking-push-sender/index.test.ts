import {
  assert,
  assertEquals,
  assertStringIncludes,
} from "https://deno.land/std@0.224.0/assert/mod.ts";
import {
  buildFcmMessage,
  classifyFcmResponse,
  constantTimeEquals,
  createGoogleAccessToken,
  dispatchBookingPushes,
  handleRequest,
  sealBookingNotice,
} from "./index.ts";

function stubFetch(
  handler: (
    input: RequestInfo | URL,
    init?: RequestInit,
  ) => Response | Promise<Response>,
): typeof fetch {
  return ((input: RequestInfo | URL, init?: RequestInit) =>
    Promise.resolve(handler(input, init))) as typeof fetch;
}

function sampleJob(
  installations: Array<{ installation_id: string; token: string }>,
) {
  return {
    outbox_id: "outbox-1",
    event_id: "event-opaque-1",
    lease_token: "lease-1",
    attempt: 1,
    installations,
    entity: "appointments",
    booking_kind: "new",
    booking_status: "scheduled",
  };
}

function baseFetch(fcmHandler: (body: Record<string, unknown>) => Response) {
  const completions: Array<Record<string, unknown>> = [];
  const fetcher = stubFetch((input, init) => {
    const url = String(input);
    if (url.endsWith("/claim_booking_push_outbox")) {
      return Response.json({
        jobs: [sampleJob([
          { installation_id: "android-a", token: "token-a" },
          { installation_id: "android-b", token: "token-b" },
        ])],
      });
    }
    if (url.endsWith("/complete_booking_push_outbox")) {
      completions.push(JSON.parse(String(init?.body)));
      return Response.json({ ok: true });
    }
    if (url.includes("/messages:send")) {
      return fcmHandler(JSON.parse(String(init?.body)));
    }
    throw new Error("unexpected_test_url");
  });
  return { fetcher, completions };
}

Deno.test("scheduler secret comparison covers equal and unequal input", () => {
  assert(constantTimeEquals("same-secret", "same-secret"));
  assert(!constantTimeEquals("same-secret", "same-secret-extra"));
  assert(!constantTimeEquals("x", "y"));
});

Deno.test("FCM payload labels appointment kind and status without patient data", () => {
  const serialized = JSON.stringify(
    buildFcmMessage("device-token", "opaque-event", "opaque-delivery", {
      entity: "appointments",
      bookingKind: "review",
      bookingStatus: "cancelled",
    }),
  );
  assertStringIncludes(serialized, "opaque-event");
  assertStringIncludes(serialized, "opaque-delivery");
  assertStringIncludes(serialized, "booking_alert");
  assertStringIncludes(serialized, "موعد متابعة");
  assertStringIncludes(serialized, "الحالة: ملغى");
  assertStringIncludes(serialized, '"booking_kind":"review"');
  assertStringIncludes(serialized, '"booking_status":"cancelled"');
  for (
    const forbidden of [
      "patient_name",
      "patient",
      "phone",
      "clinic_id",
      "appointment_time",
    ]
  ) {
    assert(
      !serialized.includes(forbidden),
      `unexpected sensitive key: ${forbidden}`,
    );
  }
});

Deno.test("FCM payload labels a new queue review without exposing patient data", () => {
  const message = buildFcmMessage("device-token", "event", "delivery", {
    entity: "queue_patients",
    bookingKind: "review",
    bookingStatus: "waiting",
  }) as { message: Record<string, unknown> };
  const notification = message.message.notification as Record<string, unknown>;
  assertEquals(notification.title, "مراجعة في الدور");
  assertEquals(notification.body, "الحالة: في الانتظار");
  assertEquals(message.message.data, {
    type: "booking_alert",
    event_id: "event",
    delivery_id: "delivery",
    entity: "queue_patients",
    booking_kind: "review",
    booking_status: "waiting",
  });
  const serialized = JSON.stringify(message);
  for (
    const sensitiveField of [
      "patient_name",
      "patient_id",
      "phone",
      "clinic_id",
      "appointment_time",
    ]
  ) {
    assert(
      !serialized.includes(sensitiveField),
      `unexpected field: ${sensitiveField}`,
    );
  }
});

Deno.test("unknown notification status falls back to a safe generic status", () => {
  const message = buildFcmMessage("device-token", "event", "delivery", {
    entity: "appointments",
    bookingKind: "unknown",
    bookingStatus: "patient-secret-value",
  }) as { message: Record<string, unknown> };
  const notification = message.message.notification as Record<string, unknown>;
  assertEquals(notification.title, "موعد جديد");
  assertEquals(notification.body, "الحالة: مجدول");
  const data = message.message.data as Record<string, unknown>;
  assertEquals(data.booking_status, "scheduled");
});

Deno.test("only an explicit UNREGISTERED response is treated as a stale token", () => {
  assertEquals(
    classifyFcmResponse(
      new Response("{}", { status: 404 }),
      {
        error: {
          status: "NOT_FOUND",
          details: [{ errorCode: "UNREGISTERED" }],
        },
      },
    ),
    "invalid",
  );
  assertEquals(
    classifyFcmResponse(
      new Response("{}", { status: 400 }),
      { error: { status: "INVALID_ARGUMENT" } },
    ),
    "retry",
  );
  assertEquals(
    classifyFcmResponse(
      new Response("{}", { status: 404 }),
      { error: { status: "NOT_FOUND" } },
    ),
    "retry",
    "only FCM's explicit UNREGISTERED code proves that a token is stale",
  );
});

Deno.test("unknown status keys cannot read object prototype properties", () => {
  const message = buildFcmMessage("device-token", "event", "delivery", {
    entity: "appointments",
    bookingStatus: "constructor",
  }) as { message: Record<string, unknown> };
  const notification = message.message.notification as Record<string, unknown>;
  assertEquals(notification.body, "الحالة: مجدول");
  const data = message.message.data as Record<string, unknown>;
  assertEquals(data.booking_status, "scheduled");
});

Deno.test("a mixed delivery removes stale device tokens and completes once one device accepts", async () => {
  const { fetcher, completions } = baseFetch((body) => {
    const message = body.message as Record<string, unknown>;
    if (message.token === "token-a") {
      return Response.json({
        error: {
          status: "NOT_FOUND",
          details: [{ errorCode: "UNREGISTERED" }],
        },
      }, { status: 404 });
    }
    return Response.json({ name: "projects/p/messages/m" });
  });
  const stats = await dispatchBookingPushes({
    baseUrl: "https://example.supabase.co",
    serviceKey: "server-key",
    projectId: "dental-app",
    accessToken: "oauth-token",
    fetcher,
  });
  assertEquals(stats, {
    claimed: 1,
    sent: 1,
    retried: 0,
    failed: 0,
    invalidTokens: 1,
  });
  assertEquals(completions.length, 1);
  assertEquals(completions[0].p_state, "sent");
  assertEquals(completions[0].p_invalid_tokens, ["token-a"]);
});

Deno.test("temporary FCM errors leave the leased job retryable", async () => {
  const { fetcher, completions } = baseFetch(() =>
    Response.json({ error: { status: "UNAVAILABLE" } }, { status: 503 })
  );
  const stats = await dispatchBookingPushes({
    baseUrl: "https://example.supabase.co",
    serviceKey: "server-key",
    projectId: "dental-app",
    accessToken: "oauth-token",
    fetcher,
  });
  assertEquals(stats.retried, 1);
  assertEquals(completions[0].p_state, "retry");
  assertEquals(completions[0].p_invalid_tokens, []);
});

Deno.test("sender refuses calls without its independent scheduler secret", async () => {
  let fetchCalls = 0;
  const env = {
    get: (name: string) =>
      name === "BOOKING_PUSH_WORKER_SECRET" ? "x".repeat(40) : "unused",
  };
  const response = await handleRequest(
    new Request(
      "https://example.supabase.co/functions/v1/booking-push-sender",
      {
        method: "POST",
        headers: { "x-booking-push-secret": "wrong" },
      },
    ),
    env,
    stubFetch(() => {
      fetchCalls++;
      return Response.json({});
    }),
  );
  assertEquals(response.status, 401);
  assertEquals(fetchCalls, 0);
});

Deno.test("sender refuses a caller that has the worker secret but not service-role identity", async () => {
  let fetchCalls = 0;
  const secrets: Record<string, string> = {
    BOOKING_PUSH_WORKER_SECRET: "w".repeat(40),
    SUPABASE_URL: "https://example.supabase.co",
    SUPABASE_SERVICE_ROLE_KEY: "service-role-jwt",
    FCM_SERVICE_ACCOUNT_JSON: "{}",
  };
  const response = await handleRequest(
    new Request(
      "https://example.supabase.co/functions/v1/booking-push-sender",
      {
        method: "POST",
        headers: {
          "x-booking-push-secret": secrets.BOOKING_PUSH_WORKER_SECRET,
          authorization: "Bearer regular-user-jwt",
        },
      },
    ),
    { get: (name: string) => secrets[name] },
    stubFetch(() => {
      fetchCalls++;
      return Response.json({});
    }),
  );
  assertEquals(response.status, 401);
  assertEquals(fetchCalls, 0);
});

Deno.test("authenticated empty-queue smoke exercises sender without sending FCM", async () => {
  const pair = await crypto.subtle.generateKey(
    {
      name: "RSASSA-PKCS1-v1_5",
      modulusLength: 2048,
      publicExponent: new Uint8Array([1, 0, 1]),
      hash: "SHA-256",
    },
    true,
    ["sign", "verify"],
  );
  const privateBytes = new Uint8Array(
    await crypto.subtle.exportKey("pkcs8", pair.privateKey),
  );
  let binary = "";
  for (const byte of privateBytes) binary += String.fromCharCode(byte);
  const privateKey = `-----BEGIN PRIVATE KEY-----\n${
    btoa(binary).match(/.{1,64}/gu)?.join("\n") ?? ""
  }\n-----END PRIVATE KEY-----`;
  const workerSecret = "w".repeat(40);
  const serviceKey = "service-role-jwt";
  const requested: string[] = [];
  const fetcher = stubFetch((input) => {
    const url = String(input);
    requested.push(url);
    if (url === "https://oauth2.googleapis.com/token") {
      return Response.json({ access_token: "short-lived-test-token" });
    }
    if (url.endsWith("/claim_booking_push_outbox")) {
      return Response.json({ jobs: [] });
    }
    throw new Error("unexpected_test_url");
  });
  const invoke = () => handleRequest(
    new Request(
      "https://example.supabase.co/functions/v1/booking-push-sender",
      {
        method: "POST",
        headers: {
          authorization: `Bearer ${serviceKey}`,
          "x-booking-push-secret": workerSecret,
        },
      },
    ),
    {
      get: (name: string) =>
        ({
          BOOKING_PUSH_WORKER_SECRET: workerSecret,
          SUPABASE_URL: "https://example.supabase.co",
          SUPABASE_SERVICE_ROLE_KEY: serviceKey,
          FCM_SERVICE_ACCOUNT_JSON: JSON.stringify({
            project_id: "test-project",
            client_email: "sender@example.iam.gserviceaccount.com",
            private_key: privateKey,
          }),
        })[name],
    },
    fetcher,
  );
  const [response, concurrent] = await Promise.all([invoke(),invoke()]);
  assertEquals(concurrent.status,200);
  assertEquals((await invoke()).status,200);
  assertEquals(requested.filter((url)=>url==="https://oauth2.googleapis.com/token").length,1);
  assertEquals(response.status, 200);
  assertEquals(await response.json(), {
    ok: true,
    claimed: 0,
    sent: 0,
    retried: 0,
    failed: 0,
    invalidTokens: 0,
  });
  assert(requested.includes("https://oauth2.googleapis.com/token"));
  assert(requested.some((url) => url.endsWith("/claim_booking_push_outbox")));
  assert(!requested.some((url) => url.includes("messages:send")));
  assert(
    !requested.some((url) => url.endsWith("/complete_booking_push_outbox")),
  );
});

Deno.test("service-account OAuth request mints a short-lived Firebase messaging token", async () => {
  const pair = await crypto.subtle.generateKey(
    {
      name: "RSASSA-PKCS1-v1_5",
      modulusLength: 2048,
      publicExponent: new Uint8Array([1, 0, 1]),
      hash: "SHA-256",
    },
    true,
    ["sign", "verify"],
  );
  const privateBytes = new Uint8Array(
    await crypto.subtle.exportKey("pkcs8", pair.privateKey),
  );
  let binary = "";
  for (const byte of privateBytes) binary += String.fromCharCode(byte);
  const base64 = btoa(binary).match(/.{1,64}/gu)?.join("\n") ?? "";
  const privateKey =
    `-----BEGIN PRIVATE KEY-----\n${base64}\n-----END PRIVATE KEY-----`;
  let sawCorrectScope = false;
  const fetcher = stubFetch((_input, init) => {
    const form = new URLSearchParams(String(init?.body));
    const assertion = form.get("assertion") ?? "";
    const payload = JSON.parse(
      atob(assertion.split(".")[1].replaceAll("-", "+").replaceAll("_", "/")),
    );
    sawCorrectScope =
      payload.scope === "https://www.googleapis.com/auth/firebase.messaging" &&
      form.get("grant_type") === "urn:ietf:params:oauth:grant-type:jwt-bearer";
    return Response.json({
      access_token: "short-lived-access-token",
      expires_in: 3600,
    });
  });
  const result = await createGoogleAccessToken(
    {
      project_id: "dental-app",
      client_email: "messenger@example.iam.gserviceaccount.com",
      private_key: privateKey,
    },
    fetcher,
    1_800_000_000,
  );
  assert(sawCorrectScope);
  assertEquals(result.accessToken, "short-lived-access-token");
});

Deno.test("v9 posts data only so Android acknowledges after tray display", () => {
  const payload = buildFcmMessage("token","id","delivery",{devicePosted:true,bookingStatus:"cancelled"});
  const msg = payload.message as Record<string,unknown>;
  assert(!("notification" in msg));
  assert(!("notification" in (msg.android as Record<string,unknown>)));
  assertEquals((msg.data as Record<string,string>).schema,"9");
});

Deno.test("sealed notice binds appointment to the correct delivery without plaintext in FCM", async () => {
  const bytes = crypto.getRandomValues(new Uint8Array(32));
  const key = await crypto.subtle.importKey("raw", bytes, "AES-GCM", false, ["decrypt"]);
  const notice = {name: "Test Person", service: "Test Service", time: "18:01", expires: 7890};
  const notice_key = btoa(String.fromCharCode(...bytes));
  const sealed = await sealBookingNotice({
    installation_id: "v10_synthetic", token:"fcm",notice_key,notice,
  }, "event", "delivery", true);
  const data = JSON.stringify(buildFcmMessage("fcm","event","delivery",{devicePosted:true,sealed}));
  for (const value of [notice.name, notice.service, notice.time, notice_key]) assert(!data.includes(value));
  const buf = Uint8Array.from(atob(sealed.replaceAll("-","+").replaceAll("_","/")), c=>c.charCodeAt(0));
  const result = await crypto.subtle.decrypt({name:"AES-GCM",iv:buf.slice(0,12),
    additionalData:new TextEncoder().encode("booking10:event:delivery")},key,buf.slice(12));
  assertEquals(JSON.parse(new TextDecoder().decode(result)),{...notice,cancelled:true});
});
