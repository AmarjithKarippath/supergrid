// A stand-in for a Mac node: connects to the coordinator and "generates" text by
// echoing a canned reply word by word. Use it to test routing and credits without MLX.
//
//   node scripts/fake-node.mjs [--url http://localhost:8787] [--token sg_...] [--tier fast]
//
// With no --token it creates a new account first.

export async function startFakeNode({ url, token, tier = "fast", delayMs = 20, log = console.log }) {
  if (!token) {
    const res = await fetch(`${url}/v1/accounts`, { method: "POST" });
    token = (await res.json()).token;
  }
  const wsUrl = `${url.replace(/^http/, "ws")}/v1/node?token=${encodeURIComponent(token)}`;
  const ws = new WebSocket(wsUrl);
  const cancelled = new Set();

  await new Promise((resolve, reject) => {
    ws.addEventListener("open", resolve, { once: true });
    ws.addEventListener("error", reject, { once: true });
  });

  ws.addEventListener("message", async (event) => {
    const msg = JSON.parse(event.data);
    if (msg.type === "welcome") {
      log(`[fake-node] connected as ${msg.node_id}`);
      ws.send(
        JSON.stringify({
          type: "hello",
          accepting: true,
          models: [{ tier, model: `fake/${tier}-model` }],
          app_version: "fake-0.1",
        }),
      );
    } else if (msg.type === "cancel") {
      cancelled.add(msg.job_id);
    } else if (msg.type === "job") {
      const prompt = msg.messages.at(-1).content;
      // Markdown reply with a code block, to exercise the app's formatting.
      const reply = [
        `## Fake reply`,
        ``,
        `You said: **${prompt}**. This came from a fake node on the \`${tier}\` tier.`,
        ``,
        `- Routing works`,
        `- Streaming works`,
        ``,
        "```swift",
        `func greet(_ name: String) -> String {`,
        `    // Say hello`,
        `    return "Hello, \\(name)!"`,
        `}`,
        "```",
      ].join("\n");
      const words = reply.split(" ");
      let sent = 0;
      for (const word of words.slice(0, msg.max_tokens)) {
        if (cancelled.has(msg.job_id)) return;
        ws.send(JSON.stringify({ type: "token", job_id: msg.job_id, text: (sent ? " " : "") + word }));
        sent++;
        await new Promise((r) => setTimeout(r, delayMs));
      }
      ws.send(JSON.stringify({ type: "done", job_id: msg.job_id, tokens: sent }));
    }
  });

  return { ws, token, close: () => ws.close() };
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const args = Object.fromEntries(
    process.argv.slice(2).reduce((acc, a, i, all) => (a.startsWith("--") ? [...acc, [a.slice(2), all[i + 1]]] : acc), []),
  );
  const node = await startFakeNode({ url: args.url ?? "http://localhost:8787", token: args.token, tier: args.tier ?? "fast" });
  console.log(`[fake-node] account token: ${node.token}`);
  console.log("[fake-node] serving; press Ctrl+C to stop");
}
