# syntax=docker/dockerfile:1
# web/front/Dockerfile — the hosted site's front:
# the built site and the Node front that passes each workspace's requests to
# its own Helix worker. It holds no Helix and no Julia; the workers run on the
# hosting platform (or, in development, behind the host agent).
#
# Build from the repository root (the build context; this file's own ignore
# list, Dockerfile.dockerignore beside it, replaces the root .dockerignore):
#   docker build -f web/front/Dockerfile -t helix-front .
#
# Run on this machine against a host agent (web/backend/host_agent.jl):
#   docker run --rm -p 8080:8080 -e HELIX_AGENT_URL=http://host.docker.internal:2050 helix-front
# The other settings are listed at the top of web/front/server.mjs.
#
# Deployed to Railway's staging environment behind a password
# (HELIX_FRONT_PASSWORD; Vasudeva 2026-11-05).

# ── The site: built here, served by the front ───────────────────────────────
FROM node:22-slim AS site
WORKDIR /helix/web/frontend
COPY web/frontend/package.json web/frontend/package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY web/frontend/ ./
# The site bundles the tutorials' text and model files and the message
# registry, read from the repository root at build time.
COPY tutorials/ /helix/tutorials/
COPY src/message_registry.toml /helix/src/message_registry.toml
RUN npm run build

# ── The front ───────────────────────────────────────────────────────────────
FROM node:22-slim
ENV NODE_ENV=production \
    HELIX_FRONT_HOST=:: \
    PORT=8080
WORKDIR /helix/web/front
COPY web/front/package.json web/front/package-lock.json ./
RUN npm ci --omit=dev --no-audit --no-fund
COPY web/front/server.mjs web/front/tutorials.json ./
COPY web/front/lib/ lib/
# What the front reads at start: the registry (its refusals read as Helix's)
# and the tutorials' model files (catalog.mjs knows them by name).
COPY src/message_registry.toml /helix/src/message_registry.toml
COPY tutorials/ /helix/tutorials/
# The version of Helix, for /api/health (server.mjs).
COPY Project.toml /helix/Project.toml
COPY --from=site /helix/web/frontend/dist /helix/web/frontend/dist
USER node
EXPOSE 8080
CMD ["node", "server.mjs"]
