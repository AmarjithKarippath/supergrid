// End-to-end check against a running coordinator (`npm run dev` in another shell):
// accounts, node registration, routing, streaming and credit transfer.
//
//   node scripts/smoke.mjs [http://localhost:8787]

import assert from "node:assert/strict";
import { startFakeNode } from "./fake-node.mjs";

const url = process.argv[2] ?? "http://localhost:8787";
const quiet = () => {};

async function api(path, { token, ...init } = {}) {
  const res = await fetch(`${url}${path}`, {
    ...init,
    headers: { "Content-Type": "application/json", ...(token ? { Authorization: `Bearer ${token}` } : {}) },
  });
  return res;
}

async function chat(token, body) {
  const res = await api("/v1/chat", { method: "POST", token, body: JSON.stringify(body) });
  if (!res.ok) return { status: res.status, error: (await res.json()).error };
  const events = [];
  const text = await res.text();
  for (const line of text.split("\n")) if (line.startsWith("data: ")) events.push(JSON.parse(line.slice(6)));
  return { status: res.status, events };
}

const user = await (await api("/v1/accounts", { method: "POST" })).json();
assert.ok(user.token.startsWith("sg_"));
console.log(`✓ created user account with ${user.credits} credits`);

assert.equal((await api("/v1/me")).status, 401);
assert.equal((await api("/v1/me", { token: "sg_wrong" })).status, 401);
console.log("✓ rejects missing and invalid tokens");

const bad = await chat(user.token, { tier: "fast", messages: [] });
assert.equal(bad.status, 400);
console.log("✓ rejects empty messages");

const before = await (await api("/v1/network")).json();
const node = await startFakeNode({ url, tier: "smart", log: quiet });
const owner = node.token;
await new Promise((r) => setTimeout(r, 300)); // let hello arrive
const net = await (await api("/v1/network")).json();
assert.equal(net.nodes_online, before.nodes_online + 1);
assert.ok(net.tiers.smart >= 1);
console.log(`✓ node registered: ${JSON.stringify(net)}`);

const ownerBefore = await (await api("/v1/me", { token: owner })).json();
const result = await chat(user.token, { tier: "smart", messages: [{ role: "user", content: "hello mesh" }] });
assert.equal(result.status, 200);
const [start, ...rest] = result.events;
assert.equal(start.type, "start");
assert.equal(start.tier, "smart");
const done = rest.at(-1);
assert.equal(done.type, "done");
const text = rest.filter((e) => e.type === "token").map((e) => e.text).join("");
assert.match(text, /hello mesh/);
console.log(`✓ streamed ${done.tokens} tokens: "${text}"`);

const userAfter = await (await api("/v1/me", { token: user.token })).json();
const ownerAfter = await (await api("/v1/me", { token: owner })).json();
assert.equal(userAfter.credits, user.credits - done.tokens);
assert.equal(userAfter.credits, done.credits);
assert.equal(ownerAfter.credits, ownerBefore.credits + done.tokens);
console.log(`✓ credits moved: user ${user.credits} → ${userAfter.credits}, node owner ${ownerBefore.credits} → ${ownerAfter.credits}`);

const fallback = await chat(user.token, { tier: "fast", messages: [{ role: "user", content: "any tier?" }] });
assert.equal(fallback.events[0].type, "start");
console.log(`✓ tier fallback: asked for fast, served by ${fallback.events[0].tier}`);

node.close();
await new Promise((r) => setTimeout(r, 300));
const none = await chat(user.token, { tier: "smart", messages: [{ role: "user", content: "anyone?" }] });
if (none.status === 503) console.log("✓ returns 503 when no node is available");
else console.log(`• other nodes still online (status ${none.status}); skipped the 503 check`);

console.log("\nAll smoke checks passed.");
