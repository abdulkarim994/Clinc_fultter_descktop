// Scheduled only. SOURCE is never written. Only the private recovery bucket
// contains the mapping between original keys and content-addressed objects.
const bytes = new TextEncoder();
const maxBytes = 8 * 1024 * 1024;

function ensure(ok) {
  if (!ok) throw new Error("Image recovery verification failed");
}

async function digest(data) {
  const hash = new Uint8Array(await crypto.subtle.digest("SHA-256", data));
  return Array.from(hash, x => x.toString(16).padStart(2, "0")).join("");
}

// Never replace a previously stored version, including on concurrent runs.
async function storeVerified(bucket, prefix, body) {
  const hash = await digest(body);
  const key = prefix + hash;
  let object = await bucket.get(key);
  if (!object) {
    await bucket.put(key, body, { onlyIf: { etagDoesNotMatch: "*" }, sha256: hash });
    object = await bucket.get(key);
  }
  ensure(object && object.size === body.byteLength &&
    await digest(await object.arrayBuffer()) === hash);
  return key;
}

async function copyOne(env, prefix, item) {
  ensure(item.key.startsWith(prefix) && item.size > 0 && item.size <= maxBytes);
  const src = await env.SOURCE.get(item.key, { onlyIf: { etagMatches: item.etag } });
  ensure(src?.body && src.size === item.size && src.key === item.key &&
    src.etag === item.etag && src.version === item.version);
  const path = await storeVerified(env.RECOVERY, "objects/", await src.arrayBuffer());
  return { key: item.key, path, size: src.size, etag: src.etag, version: src.version,
    httpMetadata: src.httpMetadata, customMetadata: src.customMetadata };
}

export async function copyPage(env) {
  ensure(/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/.test(env.OWNER_ID));
  const prefix = env.OWNER_ID + "/";
  const old = await env.RECOVERY.get("state.json");
  const state = old ? await old.json() : { owner: env.OWNER_ID };
  ensure(state.owner === env.OWNER_ID);
  const page = await env.SOURCE.list({ prefix, limit: 8, cursor: state.cursor });
  ensure(!page.truncated || (page.cursor && page.cursor !== state.cursor));
  const entries = [];
  for (const item of page.objects) entries.push(await copyOne(env, prefix, item));
  const count = (state.count ?? 0) + entries.length;
  // A missing binding or emptied prefix must not publish an empty snapshot.
  ensure(count || page.truncated);
  const manifest = await storeVerified(env.RECOVERY, "pages/",
    bytes.encode(JSON.stringify({ previous: state.previous ?? null, entries })));
  const next = { owner: env.OWNER_ID, complete: state.complete };
  if (page.truncated) {
    Object.assign(next, { cursor: page.cursor, previous: manifest, count });
  } else {
    next.complete = { manifest, count, verifiedAt: new Date().toISOString() };
  }
  const saved = await env.RECOVERY.put("state.json", JSON.stringify(next), {
    onlyIf: old ? { etagMatches: old.etag } : { etagDoesNotMatch: "*" },
  });
  ensure(saved);
  return !page.truncated;
}

export default {
  async scheduled(_event, env) {
    await copyPage(env);
  },
};
