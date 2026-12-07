# syntax=docker/dockerfile:1

FROM golang:1.26-bookworm AS builder-psiphon
RUN apt-get update && apt-get install -y --no-install-recommends git ca-certificates && rm -rf /var/lib/apt/lists/*
RUN git clone --depth 1 https://github.com/Psiphon-Labs/psiphon-tunnel-core.git /src/psiphon
WORKDIR /src/psiphon/ConsoleClient
ARG TARGETARCH
RUN CGO_ENABLED=0 GOOS=linux GOARCH=${TARGETARCH} go build -ldflags "-s -w" -o /out/ConsoleClient .

FROM golang:1.26-bookworm AS builder-ctl
WORKDIR /src/control
COPY control/go.mod control/go.sum ./
RUN go mod download
COPY control/ ./
COPY VERSION /tmp/VERSION
ARG TARGETARCH
RUN CTL_VER="$(tr -d '\n\r ' < /tmp/VERSION)" && \
    CGO_ENABLED=0 GOOS=linux GOARCH=${TARGETARCH} go build -ldflags "-s -w -X main.Version=${CTL_VER}" -o /out/orbitalx-ctl ./cmd/orbitalx-ctl

FROM debian:bookworm-slim AS builder-xray
RUN apt-get update && apt-get install -y --no-install-recommends curl unzip ca-certificates && rm -rf /var/lib/apt/lists/*
ARG TARGETARCH
RUN case "${TARGETARCH}" in \
      amd64) ASSET="Xray-linux-64.zip" ;; \
      arm64) ASSET="Xray-linux-arm64-v8a.zip" ;; \
      *) echo "Unsupported arch: ${TARGETARCH}" && exit 1 ;; \
    esac && \
    mkdir -p /out && \
    curl -fsSL "https://github.com/XTLS/Xray-core/releases/latest/download/${ASSET}" -o /tmp/xray.zip && \
    unzip -q -j /tmp/xray.zip xray -d /out && \
    chmod 0755 /out/xray && \
    rm -f /tmp/xray.zip

FROM debian:bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive \
    ORBITALX_RUNTIME=process \
    ORBITALX_NO_FIREWALL=1 \
    ORBITALX_BIND_ADDR=127.0.0.1 \
    ORBITALX_ROLE=standalone

RUN apt-get update && apt-get install -y --no-install-recommends \
      tor curl netcat-openbsd iproute2 procps dialog jq tar python3 ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --no-create-home --shell /usr/sbin/nologin orbitalx

COPY --from=builder-psiphon /out/ConsoleClient /etc/psiphon/ConsoleClient
COPY --from=builder-ctl /out/orbitalx-ctl /etc/psiphon/orbitalx-ctl
COPY --from=builder-xray /out/xray /etc/psiphon/xray
COPY orbitalx.sh /usr/local/bin/orbitalx
COPY lib/ /usr/local/lib/orbitalx/
COPY VERSION /usr/local/bin/VERSION
COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh

RUN chmod 0755 /etc/psiphon/ConsoleClient /etc/psiphon/orbitalx-ctl /etc/psiphon/xray \
      /usr/local/bin/orbitalx /usr/local/bin/docker-entrypoint.sh && \
    chmod 0644 /usr/local/lib/orbitalx/*.sh && \
    ln -sf /etc/psiphon/orbitalx-ctl /usr/local/bin/orbitalx-ctl

VOLUME ["/etc/orbitalx", "/var/lib/orbitalx", "/etc/psiphon-instances", "/var/log/orbitalx"]

ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
