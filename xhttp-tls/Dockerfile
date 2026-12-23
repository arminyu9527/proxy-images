# syntax=docker/dockerfile:1
FROM --platform=$BUILDPLATFORM alpine:3.25 AS fetch
ARG TARGETARCH
ARG CORE_VERSION
RUN apk add --no-cache curl unzip \
 && : "${CORE_VERSION:?CORE_VERSION build-arg is required, e.g. 26.12.22}" \
 && case "$TARGETARCH" in amd64) a=64 ;; arm64) a=arm64-v8a ;; *) echo "unsupported arch: $TARGETARCH" >&2; exit 1 ;; esac \
 && curl -fsSLo /tmp/xray.zip "https://github.com/XTLS/Xray-core/releases/download/v${CORE_VERSION}/Xray-linux-${a}.zip" \
 && unzip -p /tmp/xray.zip xray > /usr/local/bin/xray \
 && chmod +x /usr/local/bin/xray

FROM alpine:3.25
RUN apk add --no-cache ca-certificates flock jq openssl
COPY --from=fetch /usr/local/bin/xray /usr/local/bin/xray
COPY common/ /opt/proxy/common/
COPY xhttp-tls/entrypoint.sh /opt/proxy/xhttp-tls/entrypoint.sh
VOLUME /data
EXPOSE 8443/tcp
ENTRYPOINT ["sh", "/opt/proxy/xhttp-tls/entrypoint.sh"]
