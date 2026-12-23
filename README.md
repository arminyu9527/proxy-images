# proxy-images

两个多架构（linux/amd64 + linux/arm64）代理镜像，通过 GitHub Actions 手动触发构建并发布到 GHCR（`ghcr.io/<owner>/`）。

| 镜像 | 核心 | 协议 | 默认端口 |
| --- | --- | --- | --- |
| `reality-hy2` | sing-box | VLESS + Vision + Reality；Hysteria2 | TCP 443（Reality）、UDP 443（Hysteria2） |
| `xhttp-tls` | Xray-core（≥ 26.2） | VLESS + XHTTP + TLS | TCP 8443 |

sing-box 没有 XHTTP 传输，所以 `xhttp-tls` 使用 Xray。Hysteria2 与 XHTTP+TLS 需要证书，两个镜像共用同一份自签名证书生成脚本（`common/gen-cert.sh`），容器首次启动时生成，私钥不进镜像。

## 发布

1. 把仓库推到 GitHub（workflow 文件必须在默认分支才能手动触发）。
2. Actions → “Build and publish images” → Run workflow。参数：
   - `image`：`both`（默认）/ `reality-hy2` / `xhttp-tls`
   - `singbox_version`：不带 `v` 的版本号，`latest` 为最新 release
   - `xray_version`：不带 `v` 的版本号，`latest` 为最新 release
3. 每个镜像先构建 amd64 并启动烟测（容器必须在运行、日志含 `vless://` 链接、证书已生成），通过后才构建并推送 amd64+arm64。镜像 tag：`latest` 与核心版本号。
4. 首次发布后包默认私有；需要匿名拉取时，在 GitHub 的包设置里改为 Public。

## 运行

```sh
docker run -d --name reality-hy2 --restart unless-stopped \
  -p 443:443/tcp -p 443:443/udp \
  -e SERVER_ADDR=<服务器IP或域名> -v reality-hy2-data:/data \
  ghcr.io/<owner>/reality-hy2:latest
docker logs reality-hy2          # 或 docker exec reality-hy2 cat /data/links.txt
docker run -d --name xhttp-tls --restart unless-stopped \
  -p 8443:8443/tcp \
  -e SERVER_ADDR=<服务器IP或域名> -v xhttp-tls-data:/data \
  ghcr.io/<owner>/xhttp-tls:latest
```

启动日志（以及 `/data/links.txt`）会打印可直接导入客户端的分享链接。

## 环境变量

| 变量 | 适用镜像 | 默认值 / 说明 |
| --- | --- | --- |
| `SERVER_ADDR` | 两者 | 仅用于生成分享链接，默认 `YOUR_SERVER_IP`；IPv6 需自带方括号 |
| `UUID` | 两者 | VLESS 用户 UUID；未设置则随机生成 |
| `SHORT_ID` | reality-hy2 | Reality short id（1–8 字节十六进制）；未设置则随机生成 |
| `HY2_PASSWORD` | reality-hy2 | Hysteria2 密码；未设置则随机生成 |
| `REALITY_PRIVATE_KEY` + `REALITY_PUBLIC_KEY` | reality-hy2 | 必须同时设置；未设置则随机生成密钥对 |
| `REALITY_SNI` | reality-hy2 | 默认 `www.cloudflare.com`（同时作为握手目标 `:443`） |
| `REALITY_PORT` / `HY2_PORT` | reality-hy2 | 默认 `443` / `443`（TCP 与 UDP 互不冲突） |
| `XHTTP_PORT` | xhttp-tls | 默认 `8443` |
| `XHTTP_PATH` | xhttp-tls | 以 `/` 开头；未设置则随机生成 |
| `LISTEN_ADDR` | 两者 | 默认 `::`；容器不支持 IPv6 绑定时设为 `0.0.0.0` |
| `LOG_LEVEL` | 两者 | reality-hy2 默认 `warn`；xhttp-tls 默认 `warning` |
| `CERT_CN` | 两者 | 证书 CN，默认 `localhost` |
| `CERT_SAN` | 两者 | 额外 SAN，如 `DNS:a.com,IP:1.2.3.4` |
| `CERT_DAYS` | 两者 | 证书有效天数，默认 `3650` |

未设置的 UUID / 密钥 / 路径在首次启动时随机生成并保存在 `/data/state.env`，所以必须挂卷 `/data`，重建容器后才能保持不变。环境变量优先于 state 文件。

## 证书

- 自签 ECDSA P-256，首次启动生成于 `/data/cert`（`server.crt` / `server.key`）。
- 客户端必须钉证书指纹，日志与分享链接里已带：VLESS 用 `pcs`，Hysteria2 用 `pinSHA256`。不能用 `allowInsecure`（Xray ≥ 26.2 已删除）。
- 共用一张证书：两个容器都加 `-v proxy-cert:/data/cert`。
- 换证书：删除卷内 `server.crt` / `server.key` 后重启容器。
- 自带证书：把证书与私钥以这两个文件名放入 `/data/cert`，已存在则不会生成。

## 安全说明

- 服务端会拦截目的地为私网/保留地址的流量：sing-box 用显式 `ip_is_private` 规则（先解析域名再判断）；Xray 26 的 freedom 出站对 VLESS 入站默认拦截私网，因此需要 Xray ≥ 26。
- 容器以 root 运行，以便绑定 443。
