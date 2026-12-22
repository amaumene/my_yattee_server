# syntax=docker/dockerfile:1

# Build the bgutil POT provider server from the latest GitHub release.
# The build resolves the latest release tag and the runtime stage installs
# the matching PyPI plugin version.
FROM node:slim AS pot-builder

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl \
    && rm -rf /var/lib/apt/lists/*

RUN set -eu; \
    TAG="$(curl -fsSL -o /dev/null -w '%{url_effective}' \
        https://github.com/Brainicism/bgutil-ytdlp-pot-provider/releases/latest \
        | sed 's#.*/tag/##')"; \
    test -n "$TAG"; \
    curl -fsSL "https://github.com/Brainicism/bgutil-ytdlp-pot-provider/archive/refs/tags/${TAG}.tar.gz" -o /tmp/pot.tgz; \
    mkdir -p /build; \
    tar -xzf /tmp/pot.tgz -C /build --strip-components=1; \
    cd /build/server; \
    VERSION="$(node -p "require('./package.json').version")"; \
    printf '%s\n' "$VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; \
    npm ci --no-audit --no-fund; \
    ./node_modules/.bin/tsc; \
    test -f build/main.js; \
    npm ci --omit=dev --no-audit --no-fund; \
    mkdir -p /opt/bgutil-pot-provider/bin; \
    cp -r build node_modules package.json /opt/bgutil-pot-provider/; \
    cp /usr/local/bin/node /opt/bgutil-pot-provider/bin/node; \
    printf '%s\n' "$VERSION" > /opt/bgutil-pot-provider/VERSION

# Fetch the upstream application and its pinned vendor assets (Alpine.js, Video.js).
FROM node:slim AS app-src

RUN apt-get update \
    && apt-get install -y --no-install-recommends git ca-certificates \
    && rm -rf /var/lib/apt/lists/*

RUN git clone --depth 1 --branch main https://github.com/yattee/yattee-server.git /app \
    && rm -rf /app/.git

WORKDIR /app
RUN npm ci --omit=dev --no-audit --no-fund && rm -rf node_modules

FROM python:slim

WORKDIR /app

RUN apt-get update \
    && apt-get install -y --no-install-recommends ffmpeg ca-certificates \
    && rm -rf /var/lib/apt/lists/*

COPY --from=pot-builder /opt/bgutil-pot-provider /opt/bgutil-pot-provider
COPY --from=app-src /app /app

# Use the bundled Node binary as yt-dlp's JavaScript runtime for YouTube challenges.
RUN ln -sf /opt/bgutil-pot-provider/bin/node /usr/local/bin/node \
    && printf '%s\n' '--js-runtimes node:/usr/local/bin/node' > /etc/yt-dlp.conf

# Install runtime Python dependencies: drop test/lint packages, match the
# detected bgutil release, and keep HTTPX SOCKS support for YT_EGRESS_PROXY.
RUN BGPOT_VERSION="$(cat /opt/bgutil-pot-provider/VERSION)" \
    && sed -E \
        -e '/^(pytest|ruff|freezegun)/d' \
        -e "s/^bgutil-ytdlp-pot-provider.*/bgutil-ytdlp-pot-provider==${BGPOT_VERSION}/" \
        -e 's/^httpx([<>=!~].*)?$/httpx[socks]\1/' \
        requirements.txt > /tmp/requirements.txt \
    && pip install --upgrade --no-cache-dir -r /tmp/requirements.txt \
    && rm /tmp/requirements.txt \
    && mkdir -p /downloads /app/data

# Precompile application bytecode so each cold start does not compile Python sources.
RUN python -m compileall -q -j 0 --invalidation-mode unchecked-hash /app

ARG GIT_VERSION=""
ENV GIT_VERSION=${GIT_VERSION}

# Environment variables
ENV PYTHONDONTWRITEBYTECODE=1
ENV PYTHONUNBUFFERED=1
ENV HOST=0.0.0.0
ENV PORT=8085
ENV DOWNLOAD_DIR=/downloads
ENV DATA_DIR=/app/data
ENV YT_POT_ENABLED=true

EXPOSE 8085

CMD ["uvicorn", "server:app", "--host", "0.0.0.0", "--port", "8085", "--log-level", "info"]
