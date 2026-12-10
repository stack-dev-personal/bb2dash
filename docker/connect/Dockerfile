# Phase 29: the Blackboard sign-in and crawl worker for students (connect/). Headless Chromium, one
# persistent profile per student under /home/pwuser/connect-profiles (the named volume connect-profiles),
# as the non-root pwuser under Playwright's seccomp profile. No display, no noVNC: the student completes
# Microsoft's second factor on their phone and the number or code travels through the app (251).
#
# Built from the repo root (compose.yaml's `context: .`); Dockerfile.dockerignore beside this file is the
# allow-list. No secret is copied, passed as a build argument or set in the environment: the worker reads
# /run/secrets/connect_runner_db_url, /run/secrets/bb_cred_private_key and
# /run/secrets/supabase_publishable_key at run time.

ARG PLAYWRIGHT_IMAGE=mcr.microsoft.com/playwright:v1.63.0-noble

# --- build: tsc over connect/src ---
FROM ${PLAYWRIGHT_IMAGE} AS build
WORKDIR /app
COPY connect/package.json connect/package-lock.json connect/.npmrc connect/
RUN cd connect && npm ci --no-audit --no-fund
COPY connect/tsconfig.json connect/tsconfig.build.json connect/
COPY connect/src connect/src
RUN cd connect && npm run build && npm prune --omit=dev --no-audit --no-fund

# --- runtime ---
FROM ${PLAYWRIGHT_IMAGE}
WORKDIR /app
# The profile root exists here, owned by pwuser, so a fresh named volume takes that owner.
RUN mkdir -p /home/pwuser/connect-profiles && chown pwuser:pwuser /home/pwuser/connect-profiles
COPY --from=build /app/connect/package.json connect/package.json
COPY --from=build /app/connect/node_modules connect/node_modules
COPY --from=build /app/connect/dist connect/dist
# The crawler only; nothing else of ingest/.
COPY ingest/bb_crawler.js ingest/bb_crawler.js

USER pwuser
ENV CONNECT_PROFILE_ROOT=/home/pwuser/connect-profiles \
    BB_CRAWLER_PATH=/app/ingest/bb_crawler.js \
    NODE_ENV=production
CMD ["node", "connect/dist/main.js"]
