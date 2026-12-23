# syntax=docker/dockerfile:1
FROM --platform=$BUILDPLATFORM alpine:3.25 AS fetch
ARG TARGETARCH
ARG CORE_VERSION
RUN apk add --no-cache curl tar \
 && : "${CORE_VERSION:?CORE_VERSION build-arg is required, e.g. 1.14.10}" \
 && case "$TARGETARCH" in amd64|arm64) ;; *) echo "unsupported arch: $TARGETARCH" >&2; exit 1 ;; esac \
 && curl -fsSL "https://github.com/SagerNet/sing-box/releases/download/v${CORE_VERSION}/sing-box-${CORE_VERSION}-linux-${TARGETARCH}-musl.tar.gz" \
    | tar -xz --strip-components=1 -C /usr/local/bin "sing-box-${CORE_VERSION}-linux-${TARGETARCH}-musl/sing-box"

FROM alpine:3.25
RUN apk add --no-cache ca-certificates flock jq openssl
COPY --from=fetch /usr/local/bin/sing-box /usr/local/bin/sing-box
COPY common/ /opt/proxy/common/
COPY reality-hy2/entrypoint.sh /opt/proxy/reality-hy2/entrypoint.sh
VOLUME /data
EXPOSE 443/tcp 443/udp
ENTRYPOINT ["sh", "/opt/proxy/reality-hy2/entrypoint.sh"]
