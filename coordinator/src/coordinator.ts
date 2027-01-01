import { DurableObject } from "cloudflare:workers";
import type { Env } from "./index";
import {
  TIERS,
  type ChatMessage,
  type CoordinatorMessage,
  type NodeMessage,
  type ServedModel,
  type StreamEvent,
  type Tier,
} from "./protocol";

// Stored on each node WebSocket so it survives Durable Object hibernation.
interface NodeInfo {
  nodeId: string;
  accountId: string;
  models: ServedModel[];
  accepting: boolean;
  connectedAt: number;
}

interface Job {
  id: string;
  requesterId: string;
  nodeAccountId: string;
  node: WebSocket;
  model: string;
  writer: WritableStreamDefaultWriter<Uint8Array>;
  tokens: number;
  settled: boolean;
  timer: ReturnType<typeof setTimeout> | undefined;
}

type Account = {
  id: string;
  credits: number;
  earned: number;
  spent: number;
};

const MAX_JOBS_PER_NODE = 1; // MLX on one Mac serves one request at a time well
const TOKEN_TIMEOUT_MS = 60_000; // fail a job if the node goes quiet this long
const DEFAULT_MAX_TOKENS = 1024;
const HARD_MAX_TOKENS = 4096;
const MAX_MESSAGES = 100;
const MAX_PROMPT_CHARS = 64_000;

const encoder = new TextEncoder();

export class Coordinator extends DurableObject<Env> {
  private sql: SqlStorage;
  private jobs = new Map<string, Job>();

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    this.sql.exec(`
      CREATE TABLE IF NOT EXISTS accounts (
        id TEXT PRIMARY KEY,
        token_hash TEXT NOT NULL UNIQUE,
        credits INTEGER NOT NULL,
        earned INTEGER NOT NULL DEFAULT 0,
        spent INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS jobs (
        id TEXT PRIMARY KEY,
        requester_id TEXT NOT NULL,
        node_account_id TEXT NOT NULL,
        model TEXT NOT NULL,
        tokens INTEGER NOT NULL,
        status TEXT NOT NULL,
        created_at INTEGER NOT NULL
      );
    `);
    // Answer keepalive pings without waking the object.
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  // ---------------------------------------------------------------- HTTP

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const route = `${request.method} ${url.pathname}`;
    try {
      switch (route) {
        case "POST /v1/accounts":
          return this.createAccount();
        case "GET /v1/me":
          return this.withAccount(request, (a) => Response.json(publicAccount(a)));
        case "GET /v1/network":
          return Response.json(this.networkStats());
        case "GET /v1/node":
          return this.withAccount(request, (a) => this.acceptNode(request, a));
        case "POST /v1/chat":
          return this.withAccount(request, (a) => this.chat(request, a));
        default:
          return json({ error: "not found" }, 404);
      }
    } catch (err) {
      console.error(err);
      return json({ error: "internal error" }, 500);
    }
  }

  private async createAccount(): Promise<Response> {
    const id = crypto.randomUUID();
    const token = `sg_${randomHex(24)}`;
    const credits = Number(this.env.STARTER_CREDITS) || 2000;
    this.sql.exec(
      "INSERT INTO accounts (id, token_hash, credits, created_at) VALUES (?, ?, ?, ?)",
      id,
      await sha256(token),
      credits,
      Date.now(),
    );
    return json({ account_id: id, token, credits, earned: 0, spent: 0 }, 201);
  }

  private async withAccount(
    request: Request,
    handler: (account: Account) => Response | Promise<Response>,
  ): Promise<Response> {
    const header = request.headers.get("Authorization") ?? "";
    const token = header.startsWith("Bearer ")
      ? header.slice(7)
      : new URL(request.url).searchParams.get("token") ?? ""; // query param: dev/test clients only
    if (!token) return json({ error: "missing token" }, 401);
    const row = this.sql
      .exec<{ id: string; credits: number; earned: number; spent: number }>(
        "SELECT id, credits, earned, spent FROM accounts WHERE token_hash = ?",
        await sha256(token),
      )
      .toArray()[0];
    if (!row) return json({ error: "invalid token" }, 401);
    return handler(row);
  }

  private getAccount(id: string): Account | undefined {
    return this.sql
      .exec<Account>("SELECT id, credits, earned, spent FROM accounts WHERE id = ?", id)
      .toArray()[0];
  }

  // ---------------------------------------------------------------- nodes

  private acceptNode(request: Request, account: Account): Response {
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return json({ error: "expected a WebSocket upgrade" }, 426);
    }
    const pair = new WebSocketPair();
    const [client, server] = [pair[0], pair[1]];
    const info: NodeInfo = {
      nodeId: crypto.randomUUID(),
      accountId: account.id,
      models: [],
      accepting: false, // until the node says hello
      connectedAt: Date.now(),
    };
    this.ctx.acceptWebSocket(server);
    server.serializeAttachment(info);
    send(server, { type: "welcome", node_id: info.nodeId });
    return new Response(null, { status: 101, webSocket: client });
  }

  async webSocketMessage(ws: WebSocket, raw: string | ArrayBuffer): Promise<void> {
    let msg: NodeMessage;
    try {
      msg = JSON.parse(typeof raw === "string" ? raw : new TextDecoder().decode(raw));
    } catch {
      return;
    }
    const info = ws.deserializeAttachment() as NodeInfo;

    switch (msg.type) {
      case "hello": {
        info.models = (msg.models ?? []).filter(
          (m) => TIERS.includes(m.tier) && typeof m.model === "string",
        );
        info.accepting = Boolean(msg.accepting);
        ws.serializeAttachment(info);
        break;
      }
      case "status": {
        info.accepting = Boolean(msg.accepting);
        ws.serializeAttachment(info);
        break;
      }
      case "token": {
        const job = this.jobFor(ws, msg.job_id);
        if (!job) return;
        job.tokens += 1;
        this.armTimeout(job);
        await this.emit(job, { type: "token", text: msg.text });
        break;
      }
      case "done": {
        const job = this.jobFor(ws, msg.job_id);
        if (job) await this.settle(job, "done");
        break;
      }
      case "error": {
        const job = this.jobFor(ws, msg.job_id);
        if (job) await this.settle(job, "error", msg.message || "node error");
        break;
      }
    }
  }

  async webSocketClose(ws: WebSocket): Promise<void> {
    await this.dropNode(ws);
  }

  async webSocketError(ws: WebSocket): Promise<void> {
    await this.dropNode(ws);
  }

  private async dropNode(ws: WebSocket): Promise<void> {
    for (const job of this.jobs.values()) {
      if (job.node === ws) await this.settle(job, "error", "the Mac serving this request went offline");
    }
  }

  private jobFor(ws: WebSocket, jobId: string): Job | undefined {
    const job = this.jobs.get(jobId);
    return job && job.node === ws ? job : undefined; // a node may only answer its own jobs
  }

  private nodes(): { ws: WebSocket; info: NodeInfo; load: number }[] {
    return this.ctx.getWebSockets().map((ws) => {
      const info = ws.deserializeAttachment() as NodeInfo;
      let load = 0;
      for (const job of this.jobs.values()) if (job.node === ws) load++;
      return { ws, info, load };
    });
  }

  private networkStats() {
    const tiers = Object.fromEntries(TIERS.map((t) => [t, 0])) as Record<Tier, number>;
    let online = 0;
    let available = 0;
    for (const { info, load } of this.nodes()) {
      online++;
      if (!info.accepting) continue;
      if (load < MAX_JOBS_PER_NODE) available++;
      for (const t of new Set(info.models.map((m) => m.tier))) tiers[t]++;
    }
    return { nodes_online: online, nodes_available: available, tiers, active_jobs: this.jobs.size };
  }

  // Exact tier first, then bigger models, then smaller ones. Within a tier, the
  // least-loaded node wins; a user's own Macs are used only as a last resort.
  private pickNode(tier: Tier, requesterId: string) {
    const wanted = TIERS.indexOf(tier);
    const order = [
      wanted,
      ...TIERS.map((_, i) => i).filter((i) => i > wanted),
      ...TIERS.map((_, i) => i).filter((i) => i < wanted).reverse(),
    ];
    const free = this.nodes().filter((n) => n.info.accepting && n.load < MAX_JOBS_PER_NODE);
    for (const own of [false, true]) {
      for (const i of order) {
        const candidates = free
          .filter((n) => (n.info.accountId === requesterId) === own)
          .flatMap((n) => n.info.models.filter((m) => m.tier === TIERS[i]).map((m) => ({ ...n, model: m })))
          .sort((a, b) => a.load - b.load || Math.random() - 0.5);
        if (candidates.length) return candidates[0];
      }
    }
    return undefined;
  }

  // ---------------------------------------------------------------- chat

  private async chat(request: Request, account: Account): Promise<Response> {
    let body: { tier?: string; messages?: ChatMessage[]; max_tokens?: number; temperature?: number };
    try {
      body = await request.json();
    } catch {
      return json({ error: "invalid JSON body" }, 400);
    }
    const tier = (body.tier ?? "fast") as Tier;
    if (!TIERS.includes(tier)) return json({ error: `tier must be one of ${TIERS.join(", ")}` }, 400);
    const messages = validateMessages(body.messages);
    if (typeof messages === "string") return json({ error: messages }, 400);
    if (account.credits <= 0) return json({ error: "out of credits: share your Mac to earn more" }, 402);

    const pick = this.pickNode(tier, account.id);
    if (!pick) return json({ error: "no Mac on the network can take this request right now" }, 503);

    const maxTokens = Math.max(
      1,
      Math.min(body.max_tokens ?? DEFAULT_MAX_TOKENS, HARD_MAX_TOKENS, account.credits),
    );
    const { readable, writable } = new TransformStream<Uint8Array, Uint8Array>();
    const job: Job = {
      id: crypto.randomUUID(),
      requesterId: account.id,
      nodeAccountId: pick.info.accountId,
      node: pick.ws,
      model: pick.model.model,
      writer: writable.getWriter(),
      tokens: 0,
      settled: false,
      timer: undefined,
    };
    this.jobs.set(job.id, job);
    this.armTimeout(job);

    void this.emit(job, { type: "start", job_id: job.id, tier: pick.model.tier, model: pick.model.model });
    send(pick.ws, {
      type: "job",
      job_id: job.id,
      model: pick.model.model,
      messages,
      max_tokens: maxTokens,
      temperature: clamp(body.temperature ?? 0.7, 0, 2),
    });

    return new Response(readable, {
      headers: {
        "Content-Type": "text/event-stream",
        "Cache-Control": "no-cache",
        "X-Job-Id": job.id,
      },
    });
  }

  private armTimeout(job: Job) {
    if (job.timer) clearTimeout(job.timer);
    job.timer = setTimeout(() => {
      void this.settle(job, "error", "the Mac serving this request stopped responding");
    }, TOKEN_TIMEOUT_MS);
  }

  private async emit(job: Job, event: StreamEvent) {
    if (job.settled) return;
    try {
      await job.writer.write(encoder.encode(`data: ${JSON.stringify(event)}\n\n`));
    } catch {
      // The chat client went away: stop the node and bill what was generated.
      await this.settle(job, "cancelled");
    }
  }

  // Ends a job exactly once: bills the requester, pays the node's owner, closes the stream.
  private async settle(job: Job, status: "done" | "error" | "cancelled", message?: string) {
    if (job.settled) return;
    job.settled = true; // claim first so concurrent callers (timeout, close, done) can't double-bill
    this.jobs.delete(job.id);
    if (job.timer) clearTimeout(job.timer);
    if (status !== "done") send(job.node, { type: "cancel", job_id: job.id });

    const tokens = job.tokens;
    if (tokens > 0 && job.requesterId !== job.nodeAccountId) {
      this.ctx.storage.transactionSync(() => {
        this.sql.exec(
          "UPDATE accounts SET credits = MAX(credits - ?, 0), spent = spent + ? WHERE id = ?",
          tokens,
          tokens,
          job.requesterId,
        );
        this.sql.exec(
          "UPDATE accounts SET credits = credits + ?, earned = earned + ? WHERE id = ?",
          tokens,
          tokens,
          job.nodeAccountId,
        );
      });
    }
    this.sql.exec(
      "INSERT INTO jobs (id, requester_id, node_account_id, model, tokens, status, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
      job.id,
      job.requesterId,
      job.nodeAccountId,
      job.model,
      tokens,
      status,
      Date.now(),
    );

    const credits = this.getAccount(job.requesterId)?.credits ?? 0;
    const final: StreamEvent =
      status === "done"
        ? { type: "done", tokens, credits }
        : { type: "error", message: message ?? status };
    if (status !== "cancelled") {
      try {
        await job.writer.write(encoder.encode(`data: ${JSON.stringify(final)}\n\n`));
      } catch {}
    }
    try {
      await job.writer.close();
    } catch {}
  }
}

// ------------------------------------------------------------------ helpers

function validateMessages(input: unknown): ChatMessage[] | string {
  if (!Array.isArray(input) || input.length === 0) return "messages must be a non-empty array";
  if (input.length > MAX_MESSAGES) return `at most ${MAX_MESSAGES} messages`;
  let chars = 0;
  const out: ChatMessage[] = [];
  for (const m of input) {
    if (!m || !["system", "user", "assistant"].includes(m.role) || typeof m.content !== "string") {
      return "each message needs a role (system, user or assistant) and string content";
    }
    chars += m.content.length;
    out.push({ role: m.role, content: m.content });
  }
  if (chars > MAX_PROMPT_CHARS) return `prompt too long (max ${MAX_PROMPT_CHARS} characters)`;
  if (out[out.length - 1].role !== "user") return "the last message must be from the user";
  return out;
}

function publicAccount(a: Account) {
  return { account_id: a.id, credits: a.credits, earned: a.earned, spent: a.spent };
}

function send(ws: WebSocket, msg: CoordinatorMessage) {
  try {
    ws.send(JSON.stringify(msg));
  } catch {}
}

function json(body: unknown, status = 200) {
  return Response.json(body, { status });
}

function clamp(n: number, lo: number, hi: number) {
  return Math.min(hi, Math.max(lo, Number.isFinite(n) ? n : lo));
}

function randomHex(bytes: number) {
  return [...crypto.getRandomValues(new Uint8Array(bytes))]
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

async function sha256(text: string) {
  const digest = await crypto.subtle.digest("SHA-256", encoder.encode(text));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}
