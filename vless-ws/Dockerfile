# syntax=docker/dockerfile:1
FROM --platform=$BUILDPLATFORM alpine:3.25 AS fetch
ARG TARGETARCH
ARG CORE_VERSION
ARG CLOUDFLARED_VERSION
RUN apk add --no-cache curl unzip \
 && : "${CORE_VERSION:?CORE_VERSION build-arg is required, e.g. 26.12.22}" \
 && : "${CLOUDFLARED_VERSION:?CLOUDFLARED_VERSION build-arg is required, e.g. 2026.12.2}" \
 && case "$TARGETARCH" in amd64) x=64; c=amd64 ;; arm64) x=arm64-v8a; c=arm64 ;; *) echo "unsupported arch: $TARGETARCH" >&2; exit 1 ;; esac \
 && curl -fsSLo /tmp/xray.zip "https://github.com/XTLS/Xray-core/releases/download/v${CORE_VERSION}/Xray-linux-${x}.zip" \
 && unzip -p /tmp/xray.zip xray > /usr/local/bin/xray \
 && curl -fsSLo /usr/local/bin/cloudflared "https://github.com/cloudflare/cloudflared/releases/download/${CLOUDFLARED_VERSION}/cloudflared-linux-${c}" \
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
