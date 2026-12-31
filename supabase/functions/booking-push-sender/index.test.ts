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
  const response = await handleRequest(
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

Deno.test("an app with data_ack_v1 gets a data-only message with exactly the agreed fields", () => {
  for (const kind of ["booking_added", "booking_cancelled"]) {
    const message = buildFcmMessage("token", "event-1", "delivery-1", {
      entity: "queue_patients",
      bookingKind: "review",
      bookingStatus: "cancelled",
      kind,
      capabilities: ["data_ack_v1"],
      ackSecret: "secret-1",
    }).message as Record<string, unknown>;
    assertEquals(message, {
      token: "token",
      data: {
        type: "booking_alert",
        event_id: "event-1",
        delivery_id: "delivery-1",
        ack_secret: "secret-1",
        entity: "queue_patients",
        booking_kind: "review",
        kind,
      },
      android: { priority: "HIGH", ttl: "259200s" },
    });
  }
});

Deno.test("an installed app gets a visible cancellation and never a secret", () => {
  for (
    const details of [{}, { ackSecret: "secret-1" }, {
      capabilities: ["data_ack_v1"],
    }]
  ) {
    const text = JSON.stringify(
      buildFcmMessage("token", "event-1", "delivery-1", {
        entity: "appointments",
        bookingStatus: "cancelled",
        kind: "booking_cancelled",
        ...details,
      }),
    );
    assertStringIncludes(text, "تم إلغاء الحجز");
    assertStringIncludes(text, "booking_alerts");
    assert(!text.includes("secret-1"));
  }
});

Deno.test("phones of one account get the format each understands", async () => {
  const bodies: Array<Record<string, any>> = [];
  const fetcher = stubFetch((input, init) => {
    const url = String(input);
    if (url.endsWith("/claim_booking_push_outbox")) {
      return Response.json({
        jobs: [{
          ...sampleJob([]),
          kind: "booking_added",
          installations: [
            { installation_id: "a", token: "old", capabilities: [] },
            {
              installation_id: "b",
              token: "new",
              capabilities: ["data_ack_v1"],
              ack_secret: "s",
            },
          ],
        }],
      });
    }
    if (url.endsWith("/complete_booking_push_outbox")) {
      return Response.json({ ok: true });
    }
    bodies.push(JSON.parse(String(init?.body)).message);
    return Response.json({ name: "accepted" });
  });
  const stats = await dispatchBookingPushes({
    baseUrl: "https://project.supabase.co",
    serviceKey: "k",
    projectId: "p",
    accessToken: "t",
    fetcher,
  });
  assertEquals(stats.sent, 1);
  const byToken = Object.fromEntries(bodies.map((b) => [b.token, b]));
  assert(byToken.old.notification && !byToken.old.data.ack_secret);
  assert(!byToken.new.notification && byToken.new.data.ack_secret === "s");
});

Deno.test("a short Firebase failure is retried at once and completes once", async () => {
  let sends = 0;
  const { fetcher, completions } = baseFetch(() =>
    ++sends <= 2
      ? Response.json({ error: { status: "UNAVAILABLE" } }, { status: 503 })
      : Response.json({ name: "accepted" })
  );
  const stats = await dispatchBookingPushes({
    baseUrl: "https://project.supabase.co",
    serviceKey: "k",
    projectId: "p",
    accessToken: "t",
    fetcher,
    retryDelays: [0, 0],
  });
  assertEquals([stats.sent, stats.retried, sends], [1, 0, 4]);
  assertEquals(completions.length, 1);
});

Deno.test("a full batch is followed by another claim", async () => {
  let claims = 0;
  const fetcher = stubFetch((input) => {
    const url = String(input);
    if (url.endsWith("/claim_booking_push_outbox")) {
      claims++;
      return Response.json({
        jobs: Array.from({ length: claims === 1 ? 50 : 3 }, (_, i) => ({
          ...sampleJob([{ installation_id: "a", token: `t${i}` }]),
          outbox_id: `${claims}-${i}`,
        })),
      });
    }
    return Response.json({ ok: true });
  });
  const stats = await dispatchBookingPushes({
    baseUrl: "https://project.supabase.co",
    serviceKey: "k",
    projectId: "p",
    accessToken: "t",
    fetcher,
  });
  assertEquals([claims, stats.claimed, stats.sent], [2, 53, 53]);
});
