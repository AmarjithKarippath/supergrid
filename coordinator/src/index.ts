import { Coordinator } from "./coordinator";

export { Coordinator };

export interface Env {
  COORDINATOR: DurableObjectNamespace<Coordinator>;
  STARTER_CREDITS: string;
}

// v1 runs the whole network in one Durable Object: one place holds every node
// connection, the routing table and the credit ledger. Shard by region or tier
// once a single object is no longer enough.
export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    if (url.pathname === "/" || url.pathname === "/health") {
      return Response.json({ ok: true, service: "supergrid-coordinator" });
    }
    if (!url.pathname.startsWith("/v1/")) {
      return Response.json({ error: "not found" }, { status: 404 });
    }
    const stub = env.COORDINATOR.get(env.COORDINATOR.idFromName("global"));
    return stub.fetch(request);
  },
} satisfies ExportedHandler<Env>;
