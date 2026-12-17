# Build from tracked sources: git archive HEAD | docker build -f scripts/linux.Dockerfile -
FROM ubuntu:26.04 AS base
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    clang lld git curl ca-certificates libvulkan1 vulkan-validationlayers spirv-tools spirv-cross \
    libx11-6 libxext6 libxcursor1 libxi6 libxrandr2 libxfixes3 libxss1 libxtst6 libxkbcommon0 \
    libasound2t64 libpulse0 libudev1 libdbus-1-3 && rm -rf /var/lib/apt/lists/*

FROM base AS prepare
COPY --from=ghcr.io/astral-sh/uv:0.13.1 /uv /uvx /usr/local/bin/
RUN apt-get update && apt-get install -y --no-install-recommends \
    make cmake ninja-build pkg-config xz-utils libx11-dev libxext-dev libxcursor-dev libxi-dev \
    libxrandr-dev libxfixes-dev libxss-dev libxtst-dev libxkbcommon-dev \
    libasound2-dev libpulse-dev libudev-dev libdbus-1-dev
WORKDIR /src
COPY . .
RUN mkdir /opt/deps && ln -s /opt/deps .deps && \
    bash .github/actions/setup-mirai/odin.sh && \
    MIRAI_ODIN=/opt/deps/odin/dist/odin uv run scripts/setup_linux_deps.py && \
    ./mirai setup slang && rm -rf /opt/deps/src

# Only external tools and content-keyed libraries travel between checkouts.
FROM base
COPY --from=prepare /opt/deps /opt/deps
COPY --from=prepare /src/.mirai/cache/c-libraries /opt/c-libraries
WORKDIR /src
