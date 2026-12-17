# claude-mem central worker (worker runtime, not server-beta).
# Upstream ships no image for this runtime; see docs/claude-mem-shared-memory.md.
FROM oven/bun:1.3.12-debian AS bun
FROM ghcr.io/astral-sh/uv:0.13.17 AS uv

# Build on the full image: some tree-sitter grammars compile with node-gyp.
FROM node:22-trixie AS build

# renovate: datasource=npm depName=claude-mem versioning=semver
ARG CLAUDE_MEM_VERSION=17.13.0

# The published npm package carries the built worker under plugin/.
RUN mkdir -p /tmp/pkg /opt/claude-mem \
 && cd /tmp/pkg \
 && npm pack "claude-mem@${CLAUDE_MEM_VERSION}" \
 && tar -xzf claude-mem-*.tgz \
 && cp -a package/plugin/. /opt/claude-mem/ \
 && cd /opt/claude-mem \
 && ONNXRUNTIME_NODE_INSTALL_CUDA=skip npm install --omit=dev --legacy-peer-deps \
 && npm cache clean --force \
 && rm -rf /tmp/pkg

FROM node:22-trixie-slim

RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates git procps \
 && rm -rf /var/lib/apt/lists/* \
 && mkdir -p /data && chown node:node /data

COPY --from=bun /usr/local/bin/bun /usr/local/bin/bun
COPY --from=uv /uv /uvx /usr/local/bin/
COPY --from=build /opt/claude-mem /opt/claude-mem

COPY write-settings.mjs entrypoint.sh /usr/local/lib/claude-mem/

# Everything that must survive a restart (database, Chroma, uv's Python and
# package cache) lives on the /data volume.
ENV HOME=/data/home \
    CLAUDE_MEM_DATA_DIR=/data/claude-mem

USER node
WORKDIR /data
EXPOSE 37700
ENTRYPOINT ["/bin/sh", "/usr/local/lib/claude-mem/entrypoint.sh"]
