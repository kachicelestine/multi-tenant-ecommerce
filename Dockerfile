# ═══════════════════════════════════════════════════════════════════════════
#  Multi-stage Dockerfile — Next.js 15 + Payload CMS 3 + Bun
#
#  Design decision: `output: 'standalone'` is intentionally omitted.
#  Payload CMS 3 performs dynamic file resolution and plugin loading at
#  runtime that conflicts with Next.js's standalone bundle tracing.
#  The trade-off is a larger image (~600MB vs ~200MB) in exchange for
#  full Payload CMS compatibility with zero runtime surprises.
#
#  Build stages:
#    all-deps  → full install (dev + prod) needed by the compiler
#    prod-deps → production-only install for the final image
#    builder   → compiles the Next.js + Payload application
#    runner    → minimal production image
#    dev       → lightweight dev image with hot-reload support
# ═══════════════════════════════════════════════════════════════════════════

# ── Stage 0: Development (hot-reload, source mounted via compose) ───────────
FROM oven/bun:1 AS dev
WORKDIR /app

COPY package.json bun.lockb* bun.lock* ./
RUN bun install --frozen-lockfile

EXPOSE 3000
ENV NEXT_TELEMETRY_DISABLED=1
CMD ["bun", "run", "dev"]

# ── Stage 1: All dependencies (dev + prod, required by the build) ───────────
FROM oven/bun:1 AS all-deps
WORKDIR /app

COPY package.json bun.lockb* bun.lock* ./
RUN bun install --frozen-lockfile

# ── Stage 2: Production-only dependencies (strips devDeps, ~200MB saved) ────
FROM oven/bun:1 AS prod-deps
WORKDIR /app

COPY package.json bun.lockb* bun.lock* ./
RUN bun install --frozen-lockfile --production

# ── Stage 3: Build ──────────────────────────────────────────────────────────
FROM oven/bun:1 AS builder
WORKDIR /app

# NEXT_PUBLIC_* variables are string-inlined at compile time (not runtime).
# Changing them after build has no effect — pass the correct values via
# `docker build --build-arg` or docker-compose `build.args`.
ARG NEXT_PUBLIC_APP_URL=http://localhost:3000
ARG NEXT_PUBLIC_ROOT_DOMAIN=localhost:3000
ARG NEXT_PUBLIC_ENABLE_SUBDOMAIN_ROUTING=false

ENV NEXT_PUBLIC_APP_URL=$NEXT_PUBLIC_APP_URL \
    NEXT_PUBLIC_ROOT_DOMAIN=$NEXT_PUBLIC_ROOT_DOMAIN \
    NEXT_PUBLIC_ENABLE_SUBDOMAIN_ROUTING=$NEXT_PUBLIC_ENABLE_SUBDOMAIN_ROUTING \
    NEXT_TELEMETRY_DISABLED=1 \
    DATABASE_URI=mongodb://build-placeholder:27017/placeholder

COPY --from=all-deps /app/node_modules ./node_modules
COPY . .

# Generate Payload CMS TypeScript types from the config schema.
# This reads payload.config.ts but does NOT open a real DB connection.
RUN bun run generate:types

RUN bun run build

# ── Stage 4: Production runner ──────────────────────────────────────────────
FROM oven/bun:1-slim AS runner
WORKDIR /app

ENV NODE_ENV=production \
    NEXT_TELEMETRY_DISABLED=1 \
    PORT=3000 \
    HOSTNAME=0.0.0.0

# Non-root user — principle of least privilege
RUN addgroup --system --gid 1001 nodejs \
  && adduser --system --uid 1001 --ingroup nodejs nextjs

# Production node_modules (devDeps excluded)
COPY --from=prod-deps /app/node_modules ./node_modules

# Compiled application artifacts
COPY --chown=nextjs:nodejs --from=builder /app/.next       ./.next
COPY --chown=nextjs:nodejs --from=builder /app/public      ./public
COPY --chown=nextjs:nodejs --from=builder /app/next.config.ts ./
COPY --chown=nextjs:nodejs --from=builder /app/package.json   ./

USER nextjs

EXPOSE 3000

# Health check uses Bun's built-in fetch — no extra tools required
HEALTHCHECK --interval=30s --timeout=10s --start-period=90s --retries=3 \
  CMD bun -e "fetch('http://localhost:3000').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"

CMD ["bun", "run", "start"]
