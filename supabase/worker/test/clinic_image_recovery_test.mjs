import { strict as assert } from "node:assert";
import { test } from "node:test";
import { copyPage } from "../clinic-image-recovery.mjs";

const owner = "00000000-0000-0000-0000-000000000001";
const encoder = new TextEncoder();
function fixture() {
  const dest = new Map();
  const source = new Map();
  const add = (key, value, version = "v1") => {
    const body = encoder.encode(value);
    source.set(key, { key, size: body.length, body, etag: version, version,
      arrayBuffer: async () => body.buffer });
  };
  add(owner + "/file", "first");
  add("other/file", "outside");
  const env = {
    OWNER_ID: owner,
    SOURCE: {
      async list({ prefix, limit, cursor = "0" }) {
        const all = [...source.values()].filter(v => v.key.startsWith(prefix));
        const end = Number(cursor) + limit;
        return { objects: all.slice(Number(cursor), end), truncated: end < all.length, cursor: String(end) };
      },
      async get(key, { onlyIf }) {
        const item = source.get(key);
        return item?.etag === onlyIf.etagMatches ? item : null;
      },
    },
    RECOVERY: {
      async get(key) { return dest.get(key); },
      async put(key, data, { onlyIf }) {
        const old = dest.get(key);
        if (onlyIf.etagDoesNotMatch === "*" ? old : old?.etag !== onlyIf.etagMatches) return null;
        const body = typeof data === "string" ? encoder.encode(data) : new Uint8Array(data);
        const item = { body, size: body.length, etag: crypto.randomUUID(),
          json: async () => JSON.parse(new TextDecoder().decode(body)), arrayBuffer: async () => body.buffer };
        dest.set(key, item);
        return item;
      },
    },
  };
  return { env, dest, source, add, state: () => dest.get("state.json").json() };
}

test("private mirror deduplicates repeated passes and retains overwritten images", async () => {
  const { env, dest, add, state } = fixture();
  assert.equal(await copyPage(env), true);
  const { complete } = await state();
  assert.equal(complete.count, 1);
  const { entries } = await dest.get(complete.manifest).json();
  assert.equal(entries[0].key, owner + "/file");
  assert.deepEqual(dest.get(entries[0].path).body, encoder.encode("first"));
  await copyPage(env);
  assert.equal(dest.size, 3);
  add(owner + "/file", "second", "v2");
  await copyPage(env);
  assert.equal(dest.size, 5);
  assert.deepEqual(dest.get(entries[0].path).body, encoder.encode("first"));
});

test("interrupted pages preserve the last complete manifest and resume", async () => {
  const { env, dest, add, state } = fixture();
  await copyPage(env);
  const { complete } = await state();
  for (let i = 0; i < 9; i++) add(owner + "/file" + i, "image" + i);
  assert.equal(await copyPage(env), false);
  const partial = await state();
  assert.deepEqual(partial.complete, complete);
  const get = env.SOURCE.get;
  env.SOURCE.get = async () => ({ body: null });
  await assert.rejects(copyPage(env));
  assert.deepEqual(await state(), partial);
  env.SOURCE.get = get;
  assert.equal(await copyPage(env), true);
  const last = (await state()).complete;
  assert.equal(last.count, 10);
  assert.equal((await dest.get(last.manifest).json()).previous, partial.previous);
});

test("corrupt data, unexpected prefix and empty snapshots fail closed", async () => {
  const { env, dest, source, state } = fixture();
  await copyPage(env);
  const old = await state();
  const image = [...dest.keys()].find(k => k.startsWith("objects/"));
  dest.get(image).arrayBuffer = async () => encoder.encode("wrong").buffer;
  await assert.rejects(copyPage(env));
  source.delete(owner + "/file");
  await assert.rejects(copyPage(env));
  env.SOURCE.list = async () => ({ objects: [...source.values()] });
  await assert.rejects(copyPage(env));
  await assert.rejects(copyPage({ ...env, OWNER_ID: "" }));
  assert.deepEqual(await state(), old);
});
