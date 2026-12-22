import { assertEquals, assertThrows } from "https://deno.land/std@0.224.0/assert/mod.ts";
import {
  assertOwnerAccess,
  normalizeClinicPermissions,
  updateMemberPermissionsWithEpoch,
} from "./index.ts";

Deno.test("permissions normalize missing fields to false", () => {
  assertEquals(normalizeClinicPermissions({ finance: true }), {
    patients_records: false,
    xrays: false,
    finance: true,
    inventory: false,
  });
});

Deno.test("permissions reject unknown keys", () => {
  assertThrows(() => normalizeClinicPermissions({ staff: true }), Error, "invalid_permissions");
});

Deno.test("permissions reject non-boolean values", () => {
  assertThrows(() => normalizeClinicPermissions({ finance: 1 }), Error, "invalid_permissions");
});

Deno.test("permissions reject x-ray access until the image service is secured", () => {
  assertThrows(() => normalizeClinicPermissions({ xrays: true }), Error, "xrays_unavailable");
});

Deno.test("clinic member callers are rejected as non-owners", () => {
  assertThrows(() => assertOwnerAccess(true), Error, "forbidden_not_owner");
});

Deno.test("permission flags and epoch are written together in one transaction", async () => {
  let beginCalls = 0;
  let statementCount = 0;
  let capturedSql = "";
  let capturedValues: unknown[] = [];

  await updateMemberPermissionsWithEpoch(async (work) => {
    beginCalls++;
    await work(((strings: TemplateStringsArray, ...values: unknown[]) => {
      statementCount++;
      capturedSql = strings.join("?");
      capturedValues = values;
      return Promise.resolve([]);
    }));
  }, "member-id", "owner-id", {
    patients_records: true,
    xrays: false,
    finance: true,
    inventory: false,
  });

  assertEquals(beginCalls, 1);
  assertEquals(statementCount, 1);
  assertEquals(capturedSql.includes("set permissions = ?::text::jsonb"), true);
  assertEquals(capturedSql.includes("epoch = epoch + 1"), true);
  assertEquals(capturedValues[0], JSON.stringify({
    patients_records: true,
    xrays: false,
    finance: true,
    inventory: false,
  }));
  assertEquals(capturedValues.slice(1), ["member-id", "owner-id"]);
});
