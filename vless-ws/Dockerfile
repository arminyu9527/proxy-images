# syntax=docker/dockerfile:1
FROM --platform=$BUILDPLATFORM alpine:3.25 AS fetch
ARG TARGETARCH
ARG CORE_VERSION
ARG CLOUDFLARED_VERSION
# CORE_VERSION / CLOUDFLARED_VERSION: unset or "latest" = newest GitHub release, otherwise a pinned version
# (Xray without "v", e.g. 26.12.22; cloudflared e.g. 2026.12.2). Note that Docker caches this layer by the
# build-arg text, so a rebuild with "latest" reuses the cached download; pass a version or --no-cache to refresh.
RUN apk add --no-cache curl unzip \
 && case "$TARGETARCH" in amd64) x=64; c=amd64 ;; arm64) x=arm64-v8a; c=arm64 ;; *) echo "unsupported arch: $TARGETARCH" >&2; exit 1 ;; esac \
 && case "${CORE_VERSION:-latest}" in latest) xu=latest/download ;; *) xu="download/v${CORE_VERSION}" ;; esac \
 && case "${CLOUDFLARED_VERSION:-latest}" in latest) cu=latest/download ;; *) cu="download/${CLOUDFLARED_VERSION}" ;; esac \
 && curl -fsSLo /tmp/xray.zip "https://github.com/XTLS/Xray-core/releases/${xu}/Xray-linux-${x}.zip" \
 && unzip -p /tmp/xray.zip xray > /usr/local/bin/xray \
 && curl -fsSLo /usr/local/bin/cloudflared "https://github.com/cloudflare/cloudflared/releases/${cu}/cloudflared-linux-${c}" \
 && chmod +x /usr/local/bin/xray /usr/local/bin/cloudflared

FROM alpine:3.25
RUN apk add --no-cache ca-certificates caddy jq openssl
COPY --from=fetch /usr/local/bin/xray /usr/local/bin/xray
COPY --from=fetch /usr/local/bin/cloudflared /usr/local/bin/cloudflared
COPY common/ /opt/proxy/common/
COPY vless-ws/www/ /opt/proxy/vless-ws/www/
COPY vless-ws/LICENSE.masque-generator /opt/proxy/vless-ws/LICENSE.masque-generator
COPY vless-ws/entrypoint.sh /opt/proxy/vless-ws/entrypoint.sh
VOLUME /data
EXPOSE 8080/tcp
ENTRYPOINT ["sh", "/opt/proxy/vless-ws/entrypoint.sh"]
