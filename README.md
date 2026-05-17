<div align="center">

# Vendora — Multi-Tenant Digital Marketplace

**A production-grade SaaS marketplace platform where independent vendors each operate an isolated storefront, process payments through their own Stripe account, and automatically contribute a platform fee — all served from a single Next.js 15 deployment.**

[![Next.js](https://img.shields.io/badge/Next.js-15.2-black?logo=next.js&logoColor=white)](https://nextjs.org)
[![TypeScript](https://img.shields.io/badge/TypeScript-5-3178C6?logo=typescript&logoColor=white)](https://www.typescriptlang.org)
[![Payload CMS](https://img.shields.io/badge/Payload_CMS-3.34-black)](https://payloadcms.com)
[![MongoDB](https://img.shields.io/badge/MongoDB-7-47A248?logo=mongodb&logoColor=white)](https://mongodb.com)
[![Stripe Connect](https://img.shields.io/badge/Stripe-Connect-6772E5?logo=stripe&logoColor=white)](https://stripe.com/connect)
[![Bun](https://img.shields.io/badge/Bun-1.1+-fbf0df?logo=bun&logoColor=black)](https://bun.sh)
[![Docker](https://img.shields.io/badge/Docker-ready-2496ED?logo=docker&logoColor=white)](./Dockerfile)

</div>

---

## What Makes This Interesting (for Engineers)

This is not a tutorial project. It solves a genuinely hard multi-sided marketplace problem: **how do you run N independent online stores with fully isolated payment rails, independent branding, and fine-grained access control — without operating N separate infrastructure stacks?**

The answer lives in three interlocking design decisions:

1. **Logical tenant isolation at the data layer** — a single MongoDB cluster with enforced per-tenant query scoping, not a database-per-tenant model, keeping ops linear rather than exponential.
2. **Stripe Connect for payment isolation** — every vendor receives money in their own Stripe account; the platform deducts a fee atomically at charge time without touching vendor funds post-settlement.
3. **Subdomain routing at the application edge** — `vendor.domain.com` resolves to the same Next.js process as the platform itself; tenant identity is resolved in a single middleware function before any React rendering occurs.

Each of these is a deliberate trade-off, not a default. The [Engineering Decisions](#engineering-decisions) section explains what was rejected and why.

---

## Contents

- [System Architecture](#system-architecture)
- [Engineering Decisions](#engineering-decisions)
- [Data Architecture](#data-architecture)
- [API Design](#api-design)
- [Payment Architecture](#payment-architecture)
- [Security Model](#security-model)
- [Performance Engineering](#performance-engineering)
- [Infrastructure & Docker](#infrastructure--docker)
- [Getting Started](#getting-started)
- [Configuration Reference](#configuration-reference)
- [Development Guide](#development-guide)
- [Scaling Playbook](#scaling-playbook)
- [Contributing](#contributing)

---

## System Architecture

### High-Level Topology

```
  ┌──────────────────────────────────────────────────────────────────┐
  │                         Public Internet                          │
  │                                                                  │
  │  buyer → vendor.domain.com       admin → domain.com/admin        │
  │  buyer → domain.com              vendor → domain.com/sign-up     │
  └──────────────────┬───────────────────────┬──────────────────────┘
                     │ HTTPS                 │ HTTPS
  ┌──────────────────▼───────────────────────▼──────────────────────┐
  │                      DNS / CDN Layer                             │
  │            *.domain.com  ─────►  app servers                    │
  │            (wildcard A/CNAME + wildcard TLS cert)               │
  └──────────────────────────────────┬──────────────────────────────┘
                                     │
  ┌──────────────────────────────────▼──────────────────────────────┐
  │                  Next.js 15 Application Process                  │
  │                                                                  │
  │  ┌─────────────────────────────────────────────────────────┐    │
  │  │                    Middleware                            │    │
  │  │  • Extract subdomain from Host header                   │    │
  │  │  • vendor.domain.com  →  rewrite /tenants/[slug]        │    │
  │  │  • domain.com/admin   →  JWT guard → redirect           │    │
  │  └─────────────────────────────────────────────────────────┘    │
  │                           │                                      │
  │         ┌─────────────────┼──────────────────┐                  │
  │         ▼                 ▼                  ▼                   │
  │  ┌─────────────┐  ┌──────────────┐  ┌────────────────────┐      │
  │  │ App Router  │  │ Payload CMS  │  │   tRPC API Layer   │      │
  │  │ (RSC + CC)  │  │ Admin + Auth │  │  /api/trpc/[trpc]  │      │
  │  │             │  │ REST + GQL   │  │                    │      │
  │  │ Storefronts │  │ Collections  │  │ Products · Auth    │      │
  │  │ Library     │  │ Webhooks     │  │ Checkout · Reviews │      │
  │  │ Auth pages  │  │ Media API    │  │ Library · Tenants  │      │
  │  └──────┬──────┘  └──────┬───────┘  └─────────┬──────────┘      │
  │         └────────────────┴──────────────────────┘                │
  │                          │                                       │
  └──────────────────────────┼───────────────────────────────────────┘
                             │
         ┌───────────────────┼──────────────────────┐
         │                   │                      │
  ┌──────▼──────┐   ┌────────▼────────┐   ┌─────────▼──────────┐
  │   MongoDB   │   │  Stripe Connect │   │    Vercel Blob      │
  │             │   │                 │   │                     │
  │ Users       │   │ Vendor accounts │   │ Product images      │
  │ Tenants     │   │ Buyer charges   │   │ Downloadable files  │
  │ Products    │   │ Platform fees   │   │ Media attachments   │
  │ Orders      │   │ Webhooks        │   │                     │
  │ Reviews     │   │                 │   │ Global CDN delivery │
  │ Categories  │   │                 │   │                     │
  └─────────────┘   └─────────────────┘   └────────────────────┘
```

### Component Responsibilities

| Component | What it owns | What it delegates |
|---|---|---|
| **`src/middleware.ts`** | Subdomain → slug rewrite, JWT auth guard for `/admin` | All business logic |
| **Next.js App Router** | Page rendering (RSC), route layouts, Suspense boundaries | Data fetching via tRPC, mutations via server actions |
| **Payload CMS 3** | Collection schema, admin UI, REST + GraphQL, JWT issuance, media API | Storage (Vercel Blob), DB driver (Mongoose) |
| **tRPC layer** | Type-safe RPC contracts, Zod input validation, session context injection | Payload CMS for data access, Stripe SDK for payments |
| **MongoDB** | Document persistence, indexes | No business logic lives here |
| **Stripe Connect** | Charge collection, fund routing, fee deduction | Platform determines fee amount |
| **Vercel Blob** | Binary storage, CDN delivery URLs | Payload CMS owns the metadata record |

### Critical Request Paths

**Path A — Buyer browses a vendor storefront:**
```
GET vendor.domain.com/products/slug
  → middleware: extract "vendor" from Host header
  → rewrite: /tenants/vendor/products/slug
  → RSC: fetch tenant doc from MongoDB (verify exists)
  → RSC: parallel fetch products via tRPC (auto-scoped to tenant)
  → stream HTML to client
```

**Path B — Buyer completes a purchase:**
```
POST /api/trpc/checkout.purchase
  → tRPC: authenticate session (JWT cookie → Payload)
  → tRPC: verify all products belong to same vendor (single stripeAccountId)
  → Stripe: create CheckoutSession on vendor's account
          + application_fee_amount = ceil(total × 10%)
  → return: Stripe redirect URL
  → [buyer pays on Stripe-hosted page]
  → Stripe webhook → POST /api/stripe/webhooks
  → verify webhook signature (HMAC-SHA256 with secret)
  → create Order document with productIds + stripeSessionId
  → buyer library now contains purchased products
```

**Path C — Vendor connects Stripe account:**
```
GET /stripe-verify
  → tRPC: checkout.verify — generate Stripe Account Link
  → vendor completes Stripe onboarding
  → Stripe webhook: account.updated { charges_enabled: true }
  → update Tenant.stripeDetailsSubmitted = true
  → vendor can now create Products
```

---

## Engineering Decisions

> Each decision follows the format: **Context → Decision → Alternatives Rejected → Trade-offs → Revisit Trigger**.
> This section is the most important part of this document.

---

### Decision 1 — Tenant Data Isolation Strategy

**Context:** Multi-tenant SaaS has three isolation models: application-level (shared everything), schema-per-tenant, and database-per-tenant. Each sits at a different point on the ops-complexity vs. isolation guarantee curve.

**Decision:** Shared MongoDB cluster with Payload's `multiTenantPlugin` injecting a mandatory `where: { tenants: { in: [slug] } }` predicate on every non-super-admin query.

**Alternatives rejected:**

| Model | Why rejected |
|---|---|
| Schema-per-tenant (separate MongoDB databases) | Connection pool grows linearly with tenant count; breaks cross-tenant admin analytics; requires per-tenant migration orchestration |
| DB-per-tenant | Full isolation and data residency guarantees, but operational overhead scales O(n) — unviable at marketplace scale without a control plane team |
| Row-level security via PostgreSQL RLS | RLS is excellent but Payload CMS's Mongoose adapter makes PostgreSQL unsupported; retrofitting a raw SQL layer defeats the CMS value |

**Trade-offs accepted:**
- **Accepted:** A bug in the tenant-scoping middleware leaks cross-tenant data (mitigated: plugin injects at ORM layer, not HTTP layer; requires code change to bypass).
- **Accepted:** No physical data residency guarantees (mitigation: if a GDPR-covered tenant requires EU-only storage, the collection must be migrated to schema isolation).
- **Accepted:** MongoDB's lack of JOIN semantics means cross-collection aggregations (e.g., revenue by category) require `$lookup` pipelines.
- **Gained:** Single migration path, single connection pool, trivially cheap per-tenant provisioning (one document in `tenants` collection).

**Revisit trigger:** A compliance requirement mandates physical data residency, or tenant count exceeds ~10,000 (connection pool saturation on serverless).

---

### Decision 2 — Stripe Connect for Payment Isolation

**Context:** The platform is a marketplace, not a payment aggregator. Vendors need to receive money directly, not wait for manual platform disbursements. Regulatory risk (money transmission) must stay with Stripe, not with this platform.

**Decision:** Stripe Connect (Express accounts). Each vendor completes Stripe onboarding and receives their own `stripeAccountId`. All charges are created *on the vendor's account* via `stripe_account` header, with `application_fee_amount` deducted at charge time.

**Why this matters architecturally:**
```
Without Connect:              With Connect:
Platform charges buyer        Platform instructs Stripe to
  → holds all funds             charge buyer ON BEHALF of vendor
  → manually disburses          → money settles in vendor account
  → money transmission law      → platform fee auto-deducted
  → PCI scope for platform      → money transmission stays at Stripe
```

**Alternatives rejected:**

| Alternative | Why rejected |
|---|---|
| Stripe Destination charges | Platform receives funds first, then transfers — creates money transmission liability |
| Manual disbursement (platform holds funds) | Regulatory risk; vendor trust problem; float risk |
| Separate Stripe accounts managed by platform | Same as Connect but without Stripe's account-management UI; reinventing the wheel |

**Trade-offs accepted:**
- **Accepted:** Checkout cart is constrained to a single vendor per session (a cross-vendor cart would require multiple Stripe sessions or a destination-charge model with its associated liabilities).
- **Accepted:** Platform fee is hardcoded at 10% (`PLATFORM_FEE_PERCENTAGE`). Making it configurable per-tenant requires a new `tenants.platformFeePercent` field and a UI — intentionally deferred.
- **Accepted:** Refund processing requires the platform to call the Stripe API on the vendor's account — no self-service refund UI yet.
- **Gained:** Zero money transmission liability, zero PCI scope expansion, vendor trust (they see their own Stripe dashboard).

---

### Decision 3 — tRPC over REST / GraphQL

**Context:** The frontend needs a type-safe, ergonomic way to call server-side logic. The choices were REST (hand-rolled or OpenAPI-generated), GraphQL (Apollo / urql), or tRPC.

**Decision:** tRPC 11 with TanStack Query for cache management.

**The core argument:** tRPC's contract is the TypeScript router definition itself. There is no code generation step, no schema file to keep in sync, no separate type package to publish. A server-side type change is immediately a TypeScript compile error on the client — the feedback loop is sub-second in the IDE.

```
REST approach:           tRPC approach:
productsRouter.ts        productsRouter.ts
  ↓ document             (IS the contract)
openapi.yaml               ↓ infer
  ↓ generate             ProductsRouter type
client types               ↓ import
  ↓ use                  useQuery(trpc.products.getMany)
client code
```

**Alternatives rejected:**

| Alternative | Why rejected |
|---|---|
| Hand-rolled REST | No type safety across the boundary; runtime errors instead of compile errors |
| OpenAPI + codegen | Adds a generation step that breaks if you forget to run it; schema drift is a runtime surprise |
| GraphQL (Apollo) | Excellent for public APIs consumed by third parties; overkill for a single first-party client; N+1 query risk without DataLoader |
| Server Actions (Next.js) | Great for mutations; poor ergonomics for data fetching with caching, pagination, and retry logic |

**Trade-offs accepted:**
- **Accepted:** Non-JavaScript clients (native mobile, third-party integrations) cannot call tRPC natively. Payload's REST and GraphQL APIs cover this use case.
- **Accepted:** tRPC is tightly coupled to the Next.js ecosystem — migrating the frontend to a different framework is non-trivial.
- **Gained:** Zero API drift bugs, end-to-end TypeScript inference, TanStack Query's caching and deduplication for free.

---

### Decision 4 — MongoDB over PostgreSQL

**Context:** Payload CMS 3 supports both MongoDB (Mongoose) and PostgreSQL (Drizzle). The data model needed to be chosen intentionally.

**Decision:** MongoDB via Mongoose adapter.

**The fit:** Payload's rich-text editor (Lexical) stores content as a deeply-nested JSON tree. Product "protected content" is a Lexical document of arbitrary depth. Categories have a parent-child hierarchy with n levels. These shapes are awkward in a relational model (they'd require `jsonb` columns in Postgres or a recursive CTE adjacency list), but they're native documents in MongoDB.

**Alternatives rejected:**

| Alternative | Why rejected |
|---|---|
| PostgreSQL + Drizzle (Payload adapter) | ACID transactions are a genuine advantage, but the document-centric nature of the data (rich-text, nested blocks) would have required heavy `jsonb` usage, eroding RDBMS benefits |
| PostgreSQL with separate Prisma layer | Splits the schema authority between Payload and Prisma — two sources of truth for the same tables |

**Trade-offs accepted:**
- **Accepted:** No declarative foreign-key constraints. Referential integrity is enforced at the application layer (Payload's relationship fields).
- **Accepted:** No multi-document ACID transactions by default (MongoDB requires replica set; Docker Compose dev uses a standalone node for simplicity).
- **Accepted:** Aggregation pipelines are verbose compared to SQL JOINs.
- **Gained:** Schema flexibility during iteration, native JSON document storage, horizontal sharding path when needed.

---

### Decision 5 — Subdomain Routing in Next.js Middleware vs. CDN Edge

**Context:** `vendor.domain.com` must resolve to the correct tenant's storefront. This can happen at the CDN layer (Cloudflare, Vercel Edge Config) or at the application middleware layer.

**Decision:** Application middleware (`src/middleware.ts`) — extracts the first label of the `Host` header, looks it up against `NEXT_PUBLIC_ROOT_DOMAIN`, and rewrites the request path.

```typescript
// src/middleware.ts — simplified
const host = request.headers.get("host") ?? "";
const slug = host.replace(`.${ROOT_DOMAIN}`, "");
if (slug !== host) {
  // This is a subdomain request
  return NextResponse.rewrite(new URL(`/tenants/${slug}${pathname}`, request.url));
}
```

**Alternatives rejected:**

| Alternative | Why rejected |
|---|---|
| Vercel Edge Config rewrite rules | Excellent for performance but couples routing logic to Vercel's proprietary system; breaks self-hosted deployments |
| Cloudflare Workers | Same decoupling problem; adds another deployment target to manage |
| Wildcard Next.js catch-all route | Doesn't extract subdomain; would require host header parsing in every RSC anyway |

**Trade-offs accepted:**
- **Accepted:** Every request invokes the middleware function (~1–5ms overhead). This is acceptable for the current traffic profile.
- **Accepted:** Subdomain routing is disabled in development by default (`NEXT_PUBLIC_ENABLE_SUBDOMAIN_ROUTING=false`); developers use path-based routing (`/tenants/[slug]`) locally.
- **Gained:** Platform-agnostic routing logic — the same code runs on Vercel, on Docker, and on any Node host.

**Revisit trigger:** P99 middleware latency becomes measurable in production traces. Migration: extract the rewrite rule to a Vercel Edge Config rule; the application code path (`/tenants/[slug]`) remains unchanged.

---

### Decision 6 — `output: 'standalone'` intentionally omitted

**Context:** Next.js standalone output (`output: 'standalone'`) produces a ~200MB self-contained bundle by statically tracing all `require()` paths. It's the idiomatic choice for Docker.

**Decision:** Full `node_modules` copy in the Docker image (~600MB) — standalone mode disabled.

**Why:** Payload CMS 3 performs dynamic plugin resolution and admin component loading at runtime via patterns like `require('@/components/stripe-verify#StripeVerify')`. The static tracer cannot follow these dynamic import strings, resulting in a bundle that crashes at startup when admin panel components are missing.

This is a **known upstream limitation**, tracked in the Payload issue tracker. The migration path is clear: once Payload ships a standalone-compatible loader, enabling `output: 'standalone'` in `next.config.ts` is a one-line change.

**Impact:** Docker image is ~3× larger; cold-start time is ~2× slower. These are acceptable at the current scale.

---

## Data Architecture

### Collection Schema

```
┌─────────────┐         ┌──────────────────┐
│    Users    │◄────────│     Tenants      │
│─────────────│  many   │──────────────────│
│ email       │  to     │ name             │
│ password    │  many   │ slug             │◄──────────────┐
│ role        │         │ image → Media    │               │
│ tenants[]   │         │ stripeAccountId  │               │
└─────────────┘         │ stripeDetailsOK  │               │
                        └──────────────────┘               │
                                                           │
┌─────────────┐         ┌──────────────────┐   tenants[]  │
│  Categories │◄────────│    Products      │──────────────►┘
│─────────────│  parent │──────────────────│
│ name        │◄────────│ title            │
│ slug        │         │ description      │
│ color       │  many   │ price            │
│ parent →Cat │  to     │ refundPolicy     │
└─────────────┘  many   │ content (Lexical)│
                        │ isPrivate        │
        ┌───────────────│ isArchived       │
        │               │ category → Cat   │
        │               │ tags[] → Tags    │
        │               │ image → Media    │
        │               └──────────────────┘
        │                        │
        │                        │ many to many
        │                        ▼
┌───────▼─────┐         ┌──────────────────┐         ┌──────────────┐
│    Tags     │         │     Orders       │         │   Reviews    │
│─────────────│         │──────────────────│         │──────────────│
│ name        │         │ stripeSessionId  │         │ rating (1-5) │
└─────────────┘         │ stripeAccountId  │         │ description  │
                        │ product → Product│         │ product →Prd │
┌─────────────┐         │ user → User      │         └──────────────┘
│    Media    │         └──────────────────┘
│─────────────│
│ url (Blob)  │
│ alt         │
│ tenants[]   │
└─────────────┘
```

### Tenant Isolation Invariant

The `multiTenantPlugin` enforces this invariant at every read path:

```
∀ query Q on {products, media}:
  if user.role ≠ 'super-admin':
    Q.where = Q.where AND { tenants: { in: user.tenants } }
```

This means a tenant can **never** retrieve another tenant's products or media through any Payload collection API — not through the admin panel, not through the REST API, not through GraphQL, and not through tRPC (which delegates to Payload for data access).

**The attack surface:** A `super-admin` user bypasses all tenant filters. `isSuperAdmin()` is checked in every Payload access control function and in tRPC's `protectedProcedure` context.

### Key Indexes (MongoDB)

```javascript
// products collection
{ tenants: 1, isArchived: 1, isPrivate: 1 }   // storefront listing query
{ tenants: 1, category: 1 }                    // category filter
{ tenants: 1, price: 1 }                       // price range filter
{ tenants: 1, tags: 1 }                        // tag filter

// orders collection
{ "user": 1, "product": 1 }                   // library lookup
{ "stripeCheckoutSessionId": 1 }               // webhook dedup
```

---

## API Design

### tRPC Router Hierarchy

```
appRouter
├── auth
│   ├── register(email, password, name) → User
│   └── session() → User | null
│
├── products
│   ├── getOne(id) → Product
│   └── getMany(opts) → { docs, totalDocs, hasNextPage, nextPage }
│       └── opts: { cursor?, limit?, search?, category?, minPrice?, maxPrice?, tags[], sort }
│
├── tenants
│   └── getOne(slug) → Tenant
│
├── categories
│   └── getMany() → Category[]
│
├── tags
│   └── getMany() → Tag[]
│
├── checkout                     ← requires auth
│   ├── verify() → { url }       ← Stripe Connect account link
│   ├── purchase(productIds[]) → { url }   ← Stripe Checkout session
│   └── getProducts(productIds[]) → Product[]
│
├── library                      ← requires auth
│   ├── getOne(productId) → { product, review }
│   └── getMany(opts) → { docs, totalDocs }
│
└── reviews                      ← requires auth
    └── getOne(productId) → Review | null
```

### Procedure Security Model

```
baseProcedure
  └── injects: payload (CMS client), db context
  └── available to: unauthenticated requests

protectedProcedure (extends baseProcedure)
  └── additionally injects: user (verified JWT → Payload session)
  └── throws: UNAUTHORIZED if no valid session
  └── used by: checkout.*, library.*, reviews.*
```

### Input Validation

Every tRPC input is validated with Zod at the procedure boundary before any business logic runs:

```typescript
// Example: products.getMany input schema
z.object({
  cursor:    z.number().default(1),
  limit:     z.number().min(1).max(100).default(10),
  search:    z.string().optional(),
  category:  z.string().optional(),
  minPrice:  z.number().min(0).optional(),
  maxPrice:  z.number().min(0).optional(),
  tags:      z.array(z.string()).optional(),
  sort:      z.enum(["curated", "hot-and-new", "trending"]).default("curated"),
  tenantSlug: z.string().optional(),
})
```

---

## Payment Architecture

### Stripe Connect — Fund Flow

```
Buyer's card
     │
     │  charge: $100.00
     ▼
Stripe Platform Account
     │
     │  application_fee_amount: $10.00 (10%)
     │  transfers remaining:    $90.00
     ▼                          ▼
Platform balance          Vendor's Stripe Account
(fees collected)          (net payout to vendor)
```

**Key property:** The platform never holds vendor funds. The fee is deducted atomically by Stripe at charge time — there is no secondary transfer, no cron job, no reconciliation loop.

### Checkout Session Creation

```typescript
const session = await stripe.checkout.sessions.create(
  {
    mode: "payment",
    line_items: products.map(p => ({
      price_data: {
        currency: "usd",
        unit_amount: Math.round(p.price * 100),
        product_data: { name: p.title, images: [p.image.url] },
      },
      quantity: 1,
    })),
    payment_intent_data: {
      application_fee_amount: Math.round(totalCents * PLATFORM_FEE_PERCENTAGE),
      metadata: { stripeAccountId: vendor.stripeAccountId },
    },
    success_url: `${APP_URL}/library`,
    cancel_url:  `${TENANT_URL}/checkout`,
  },
  { stripeAccount: vendor.stripeAccountId }   // ← charges on vendor's account
);
```

### Webhook Idempotency

The `checkout.session.completed` handler:

1. Verifies the Stripe-Signature header (HMAC-SHA256)
2. Extracts `session.metadata.stripeAccountId` and `session.line_items`
3. Creates an `Order` document keyed on `stripeCheckoutSessionId`

Orders are keyed on `stripeCheckoutSessionId` — if Stripe delivers the webhook twice (guaranteed-at-least-once delivery), the second `Orders.create` call will fail a unique-key constraint, and the handler returns `200` without duplicating the purchase. **Idempotency is structural, not guarded by application-level lock.**

---

## Security Model

### Threat Model

| Threat | Attack vector | Mitigation | Residual risk |
|---|---|---|---|
| Tenant data leakage | Crafted API request to another tenant's products | `multiTenantPlugin` injects mandatory filter at ORM layer; bypassing requires a code change, not just a crafted request | Low |
| Privilege escalation | Non-admin calls admin-only Payload operations | `isSuperAdmin()` access control runs server-side in every Payload collection; no client flag can grant super-admin | Low |
| Unauthorized product creation | Vendor creates products before Stripe onboarding | `stripeDetailsSubmitted: true` checked in tRPC `checkout.verify` and in Payload `Products` collection access control | Low |
| Stripe webhook forgery | Attacker POSTs fake `checkout.session.completed` | `stripe.webhooks.constructEvent()` — HMAC-SHA256 with `STRIPE_WEBHOOK_SECRET`; rejects anything without a valid signature | None |
| Replay attack on webhooks | Valid webhook body replayed | Stripe includes `created` timestamp in event; events older than 5 min are rejected by the SDK by default | Low |
| Session hijacking | Cookie theft | Short-lived JWT; `httpOnly: true`; `sameSite: None` + `secure` in production; `sameSite: Lax` in development | Low |
| NEXT_PUBLIC_ secret exposure | Secrets placed in `NEXT_PUBLIC_*` vars | Convention: only non-sensitive config (URLs, feature flags) uses this prefix; enforced by code review | Low |
| XSS via rich-text content | Malicious Lexical document rendered as raw HTML | Payload's Lexical-to-React serializer escapes all HTML nodes; no `dangerouslySetInnerHTML` in the render path | Low |
| SQL/NoSQL injection | Crafted product filter values | All query inputs validated by Zod before reaching MongoDB; Payload operators are type-checked | None |
| Docker secret bake-in | `STRIPE_SECRET_KEY` in image layer | Secrets passed at runtime via environment; `NEXT_PUBLIC_*` vars are build-args but are intentionally non-sensitive | None |

### Defense in Depth

```
Layer 1 — Network:    TLS everywhere, wildcard cert for subdomains
Layer 2 — Middleware: JWT guard before routes, host-header validation
Layer 3 — API:        Zod input validation, protectedProcedure auth check
Layer 4 — ORM:        multiTenantPlugin mandatory where-clause injection
Layer 5 — Collection: Payload access control callbacks per-operation
Layer 6 — Payment:    Stripe signature verification, idempotency key on orders
```

---

## Performance Engineering

### Bottleneck Map

| Layer | Expected bottleneck | Current mitigation | Next optimization |
|---|---|---|---|
| MongoDB reads | Product listing with complex filters | Compound indexes on `(tenants, isArchived, price)` | Atlas Search for full-text; add `explain()` tests to CI |
| tRPC calls | Waterfall on first page load | TanStack Query batches parallel calls; RSC prefetches on server | `prefetchQuery` in RSC layout to avoid client waterfall |
| Image delivery | Large product images over slow connection | Vercel Blob CDN + Next.js `<Image>` (auto WebP, lazy-load, srcset) | No action needed at current scale |
| Middleware cold start | Node.js middleware on cold Vercel function | Middleware runs on Edge Runtime (V8 isolates, ~0ms cold start) | None needed |
| Docker cold start | Full `node_modules` copy (~600MB) | Multi-stage build; prod-only deps reduce image size by ~200MB | Revisit when Payload supports standalone output |

### Client Performance Strategy

**RSC-first rendering:** Data-fetching components are React Server Components. They render on the server and stream HTML to the client. Only interactive UI (cart drawer, filter controls, auth modals) ships as Client Components.

```
Page component (RSC)          → server, zero JS sent
  ├── ProductGrid (RSC)       → server, fetches data
  │     └── ProductCard (RSC) → server
  └── FilterBar (CC)          → client, ~12KB JS
        └── PriceSlider (CC)  → client
```

**URL-persisted state:** All filter state (`search`, `category`, `minPrice`, `maxPrice`, `tags`) lives in URL query params via `nuqs`. This means:
- Filters survive page refresh
- Filter state is shareable via URL
- Back-button restores filter state
- Server-side filtering is possible without additional client state

---

## Infrastructure & Docker

### Multi-Stage Build Pipeline

```
Stage 1: all-deps      Stage 2: prod-deps     Stage 3: builder
┌──────────────┐       ┌──────────────┐       ┌──────────────┐
│ bun:1        │       │ bun:1        │       │ bun:1        │
│              │       │              │       │              │
│ bun install  │       │ bun install  │       │ copy deps    │
│ (all deps)   │       │ --production │       │ copy source  │
│              │       │              │       │              │
│ node_modules │──────►│ node_modules │   ┌──►│ generate:types
└──────────────┘       └──────┬───────┘   │   │ next build   │
                              │           │   └──────┬───────┘
                              │           │          │
                              │      all-deps        │ .next/
                              │      ─────────────────┘
                              │
                              │ prod node_modules
                              ▼
                       Stage 4: runner
                       ┌──────────────┐
                       │ bun:1-slim   │
                       │              │
                       │ non-root usr │
                       │ prod deps    │
                       │ .next/       │
                       │ public/      │
                       │              │
                       │ EXPOSE 3000  │
                       └──────────────┘
```

**Why Bun in production?** The project's seed script uses Bun's native TypeScript execution (`bun run src/seed.ts`), and `next start` is invoked via `bun run start`. Using the same runtime in development and production eliminates "works on my machine" class bugs related to runtime behavior.

### Docker Compose Services

```yaml
# Production: docker compose up
services:
  mongo:  mongo:7 + health check
  app:    built image + waits for healthy mongo

# Development: docker compose -f dc.yml -f dc.dev.yml up
services:
  mongo:  same
  app:    overrides to dev stage + mounts source for hot-reload
          anonymous volume for node_modules (prevents native binary conflicts)
```

**The NEXT_PUBLIC_ bake-in problem:** `NEXT_PUBLIC_*` variables are string-replaced by the Next.js compiler at build time — they are not runtime env vars. This means:

1. The correct production URL must be passed as `--build-arg` at image build time
2. Changing `NEXT_PUBLIC_APP_URL` after an image is built has **no effect**
3. This is intentional Next.js behavior for bundle optimization

The `docker-compose.yml` handles this correctly by forwarding env vars as build args.

---

## Getting Started

### Prerequisites

| Tool | Version | Install |
|---|---|---|
| Docker + Compose | 24.x / 2.x | [docs.docker.com](https://docs.docker.com/get-docker/) |
| Bun | 1.1+ | `curl -fsSL https://bun.sh/install \| bash` |
| Stripe CLI | latest | [stripe.com/docs/stripe-cli](https://stripe.com/docs/stripe-cli) |

External accounts required: **MongoDB Atlas** (or local Docker), **Stripe** (with Connect enabled), **Vercel** (for Blob storage).

---

### Fastest Path to Running

```bash
# Clone
git clone https://github.com/code-with-antonio/next15-multitenant-ecommerce.git
cd next15-multitenant-ecommerce

# Configure
cp .env.example .env
# → Fill in PAYLOAD_SECRET, STRIPE_SECRET_KEY, STRIPE_WEBHOOK_SECRET, BLOB_READ_WRITE_TOKEN
# → DATABASE_URI is set automatically by Docker Compose

# Start MongoDB in Docker, run Next.js natively (fastest iteration)
docker compose up mongo -d
bun install
bun run dev

# First-time seed
bun run db:fresh && bun run db:seed
# Admin: admin@demo.com / demo
```

### All Startup Modes

| Mode | Command | Best for |
|---|---|---|
| MongoDB in Docker, app native | `docker compose up mongo -d && bun run dev` | Daily development — fastest hot-reload |
| Full Docker stack | `docker compose up --build` | Integration testing, staging, CI |
| Full Docker with hot-reload | `docker compose -f docker-compose.yml -f docker-compose.dev.yml up --build` | Debugging in a container environment |
| Fully local | `bun install && bun run dev` | Fastest startup if you have a MongoDB Atlas URI |

---

## Configuration Reference

| Variable | Required | Build-time baked | Description |
|---|---|---|---|
| `DATABASE_URI` | Yes | No | MongoDB connection string. Docker Compose overrides this to the internal service. |
| `PAYLOAD_SECRET` | Yes | No | 32-byte signing secret for Payload JWT tokens. Generate: `openssl rand -hex 32` |
| `NEXT_PUBLIC_APP_URL` | Yes | **Yes** | Canonical platform URL. Used in Stripe redirect URLs and middleware. |
| `NEXT_PUBLIC_ROOT_DOMAIN` | Yes | **Yes** | Root domain for subdomain extraction (`domain.com` → extracts `vendor` from `vendor.domain.com`). |
| `NEXT_PUBLIC_ENABLE_SUBDOMAIN_ROUTING` | Yes | **Yes** | `"false"` in dev (path routing); `"true"` in prod (subdomain routing). |
| `STRIPE_SECRET_KEY` | Yes | No | `sk_live_…` or `sk_test_…` — never exposed to the browser. |
| `STRIPE_WEBHOOK_SECRET` | Yes | No | `whsec_…` from Stripe Dashboard. Use `stripe listen` locally. |
| `BLOB_READ_WRITE_TOKEN` | Yes | No | Vercel Blob token. Create at vercel.com/dashboard/stores. |

**Build-time baked** means the value is inlined by the Next.js compiler. Changing it requires a rebuild (`docker compose up --build`), not just a container restart.

---

## Development Guide

### Stripe Webhook Local Testing

```bash
stripe listen --forward-to localhost:3000/api/stripe/webhooks
# Copy the printed whsec_… into STRIPE_WEBHOOK_SECRET in .env
```

Events the platform handles:

| Event | Effect |
|---|---|
| `checkout.session.completed` | Creates `Order` record; buyer can now access product content |
| `account.updated` | Sets `Tenant.stripeDetailsSubmitted = true` when `charges_enabled` is true |

### After Modifying a Collection Schema

```bash
bun run generate:types   # regenerates src/payload-types.ts
# Commit the updated payload-types.ts — it's the source of truth for TypeScript
```

### Vendor Onboarding Flow (local testing)

1. `POST /sign-up` — create a user account
2. `/admin` → Tenants → create a Tenant with a unique slug, link the user
3. Sign in as that user → visit `/stripe-verify`
4. Complete Stripe test onboarding (use Stripe test mode)
5. Stripe delivers `account.updated` webhook → `stripeDetailsSubmitted` flips to `true`
6. Vendor can now create Products

### Database Operations

```bash
bun run db:fresh    # DROP all collections + re-run Payload migrations (destructive)
bun run db:seed     # Seed demo categories, one tenant, and sample products
```

Seeded demo credentials: **admin@demo.com / demo** (super-admin)

---

## Scaling Playbook

This section documents how to evolve the system when it hits the limits of its current design. These are not hypothetical — each has a clear trigger metric.

| Trigger | Problem | Evolution |
|---|---|---|
| >10K tenants | MongoDB connection pool saturation on serverless | Move to connection pooling proxy (PgBouncer equivalent: MongoDB Atlas Data Federation) |
| >100K products/tenant | Slow category + price + tag compound queries | Add MongoDB Atlas Search (Lucene under the hood); replaces the current Payload `where` filter on listing pages |
| >1K req/s on tRPC | High server compute cost | Add Redis-backed response cache for public product listings (TTL: 60s); auth-scoped queries stay uncached |
| Compliance tenant | GDPR data residency requirement | Migrate that tenant to a dedicated MongoDB database (schema-isolation mode); Payload's multi-DB support covers this |
| Cross-vendor cart | Business requirement to allow multi-vendor checkout | Switch to Stripe Destination charges model (requires explicit fund flow design); requires platform to hold funds briefly |
| Webhook backlog | High-volume purchase events queue up | Add a webhook queue (BullMQ + Redis) in front of the handler; handler acknowledges immediately, processes async |
| Image uploads >10MB | Vercel Blob's default limit | Pre-sign uploads to S3 directly from the browser; store only the URL in Payload media collection |

---

## Contributing

```bash
# 1. Fork + clone
git clone https://github.com/your-fork/next15-multitenant-ecommerce.git

# 2. Install
bun install

# 3. Branch from main
git checkout -b feat/your-feature

# 4. Develop (MongoDB via Docker, app native)
docker compose up mongo -d && bun run dev

# 5. After schema changes
bun run generate:types

# 6. Lint
bun run lint

# 7. Open PR
```

### Commit Convention

This repo uses [Conventional Commits](https://www.conventionalcommits.org/):

```
feat(payments): add configurable platform fee per tenant
fix(auth):      resolve cookie domain mismatch on Safari
refactor(api):  extract shared pagination logic to base procedure
docs(readme):   add webhook idempotency design note
chore(deps):    upgrade Payload CMS to 3.35
```

Scopes: `scaffold`, `config`, `ui`, `storefront`, `cms`, `api`, `auth`, `search`, `categories`, `products`, `multitenancy`, `checkout`, `payments`, `library`, `reviews`, `storage`, `infra`

### Engineering Standards

- No untyped `any` — TypeScript strict mode is on and all `any` casts are a PR blocker.
- Every new tRPC procedure gets a Zod input schema.
- New Payload collections must include access control callbacks — no bare `() => true`.
- Secrets never in `NEXT_PUBLIC_*` — enforced by convention and code review.
- PRs that change collection schema must include a regenerated `src/payload-types.ts`.

---

<div align="center">

Built with Next.js 15 · Payload CMS 3 · Stripe Connect · MongoDB · tRPC · Bun

</div>
