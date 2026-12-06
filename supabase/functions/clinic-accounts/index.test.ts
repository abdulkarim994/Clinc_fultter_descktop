import { assertEquals, assertThrows } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { normalizeClinicPermissions } from "./index.ts";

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
