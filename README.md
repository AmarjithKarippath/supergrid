# SuperGrid

**Website:** [supergrid.app](https://supergrid.app) · **Code:** [github.com/AmarjithKarippath/supergrid](https://github.com/AmarjithKarippath/supergrid)

A community LLM network for Macs. Install the app, chat with open models, and share your
Mac to earn credits. Give and take, like BitTorrent.

```
supergrid/
├── coordinator/   Cloudflare Worker + Durable Object: accounts, node registry, routing, credits
├── app/           SwiftUI Mac app: chat UI, MLX inference, "Share this Mac" switch
└── site/          Landing page for supergrid.app (static HTML)
```

## How it works

1. Each Mac opens an **outbound WebSocket** to the coordinator. No port forwarding needed.
2. A chat request goes to `POST /v1/chat`. The coordinator picks a free Mac that serves the
   requested tier (exact tier first, then bigger, then smaller, least-loaded first) and
   streams its tokens back as Server-Sent Events.
3. **Credits:** the requester pays 1 credit per generated token and the Mac's owner earns it.
   New accounts start with 2000. Partial replies are billed for what was delivered.
4. Each request is served **whole by one Mac**, with no model splitting in v1.

Tiers map to one model each (see `app/Sources/SuperGrid/ModelCatalog.swift`):

| Tier  | Model (MLX, 4-bit)  | Download | Min RAM |
|-------|---------------------|----------|---------|
| tiny  | Qwen 2.5 1.5B       | 0.9 GB   | 8 GB    |
| fast  | Qwen 2.5 7B         | 4.3 GB   | 16 GB   |
| smart | Qwen 2.5 14B        | 8.3 GB   | 24 GB   |
| best  | Qwen 2.5 32B        | 18.4 GB  | 48 GB   |

## Coordinator

```bash
cd coordinator
npm install
npm run dev            # http://localhost:8787
```

In another terminal:

```bash
npm run smoke          # end-to-end checks with a fake node
npm run fake-node -- --tier fast   # keep a fake Mac online to chat with
```

API:

| Route | What |
|---|---|
| `POST /v1/accounts` | Create an account; returns `token` (shown once) |
| `GET /v1/me` | Credits, earned, spent (Bearer token) |
| `GET /v1/network` | Nodes online/available per tier |
| `POST /v1/chat` | `{tier, messages, max_tokens}` returns an SSE stream of `start`, `token`, `done`/`error` |
| `GET /v1/node` | WebSocket for Macs that share (Bearer token) |

Deploy with `npm run deploy` (needs a Cloudflare account; Durable Objects with SQLite work on
the free plan).

## Mac app

Requirements: Apple Silicon, macOS 15+, Xcode 16.3+ and, **once**, the Metal Toolchain
(MLX compiles its GPU kernels with it):

```bash
xcodebuild -downloadComponent MetalToolchain
```

Build and run:

```bash
cd app
./scripts/make-app.sh          # produces build/SuperGrid.app
open build/SuperGrid.app
```

Or `open Package.swift` in Xcode and press Run.

On first launch the app creates an account on the coordinator (default
`http://localhost:8787`, changeable in Settings). Chats go to the network until you download a
model in **Settings → Model on this Mac**. Then they run locally when your model is at least
the selected tier. Turn on **Share this Mac** in the menu bar to serve others.

Sharing rules: the Mac only accepts jobs when the model is loaded, you're not using it yourself,
and (by default) it's on AC power.

## Known gaps (v1 scaffold)

- **Trust:** a node could return junk. Next step: random spot-check prompts with known answers
  and per-node reputation.
- **Privacy:** the serving Mac sees the prompt. The app tells users this; end-to-end privacy is
  an open problem.
- **Token counting** is done by the node (chunks ≈ tokens). Fine for a community beta, not for
  money.
- **Auth** is anonymous bearer tokens in the Keychain. Add Sign in with Apple before launch.
- **Scale:** one Durable Object holds every connection. Shard by region or tier when needed.
- **Distribution:** sign with a Developer ID, notarize, ship a DMG, add Sparkle for updates.

## Landing page

`site/` is served by Cloudflare Workers (static assets) at https://supergrid.app:

```bash
cd site
npx wrangler deploy
```
