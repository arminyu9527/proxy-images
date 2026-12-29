# proxy-images

四个多架构（linux/amd64 + linux/arm64）代理镜像，通过 GitHub Actions 手动触发构建并发布到 GHCR（`ghcr.io/<owner>/`）。

| 镜像 | 核心 | 协议 | 默认端口 |
| --- | --- | --- | --- |
| `real-hy2` | sing-box | VLESS + Vision + Reality；Hysteria2 | TCP 443（Reality）、UDP 443（Hysteria2） |
| `hy2` | sing-box | 仅 Hysteria2（自签名证书，分享链接带 `insecure=1`） | UDP 443 |
| `xhp-tls` | Xray-core（≥ 26） | VLESS + XHTTP（明文 HTTP，TLS 由平台/Cloudflare 提供） | TCP 8443（HTTP） |
| `vls-ws` | Xray-core（≥ 26）+ Caddy + 可选 cloudflared | VLESS + WebSocket（明文 HTTP，TLS 由平台/Cloudflare 提供）+ 静态页面 | TCP 8080（HTTP） |

sing-box 没有 XHTTP 传输，所以 `xhp-tls` 使用 Xray。只有 `real-hy2` 和 `hy2`（Hysteria2）需要证书，它们在容器首次启动时用 `common/gen-cert.sh` 生成自签名证书，私钥不进镜像。`xhp-tls` 与 `vls-ws` 都不生成证书、不做 TLS，适合 TLS 由平台/Cloudflare 终结、容器只需暴露 HTTP 端口的场景。

## 发布

1. 把仓库推到 GitHub（workflow 文件必须在默认分支才能手动触发）。
2. Actions → “Build and publish images” → Run workflow。参数：
   - `image`：`all`（默认，四个都构建）/ `real-hy2` / `hy2` / `xhp-tls` / `vls-ws`
   - `singbox_version`：不带 `v` 的版本号，`latest` 为最新 release（real-hy2、hy2 用）
   - `xray_version`：不带 `v` 的版本号，`latest` 为最新 release（xhp-tls、vls-ws 用）
   - `cloudflared_version`：`latest` 或具体版本号如 `2026.12.2`（vls-ws 用）
3. 每个镜像先构建 amd64 并启动烟测（容器必须在运行、日志含 `vless://`（hy2 为 `hysteria2://`）链接、`/data/links.txt` 非空；real-hy2、hy2 另检查证书已生成，hy2 还检查 UDP 443 已在监听；vls-ws 另检查静态页能打开、WS 路径由 Xray 应答），通过后才构建并推送 amd64+arm64。镜像 tag：`latest` 与核心版本号（vls-ws 用 Xray 版本号）。
4. 首次发布后包默认私有；需要匿名拉取时，在 GitHub 的包设置里改为 Public。

## 运行

```sh
docker run -d --name real-hy2 --restart unless-stopped \
  -p 443:443/tcp -p 443:443/udp \
  -e SERVER_ADDR=<服务器IP或域名> -v real-hy2-data:/data \
  ghcr.io/<owner>/real-hy2:latest
docker logs real-hy2          # 或 docker exec real-hy2 cat /data/links.txt
docker run -d --name hy2 --restart unless-stopped \
  -p 443:443/udp \
  -e SERVER_ADDR=<服务器IP或域名> -v hy2-data:/data \
  ghcr.io/<owner>/hy2:latest
docker run -d --name xhp-tls --restart unless-stopped \
  -p 8443:8443/tcp \
  -e SERVER_ADDR=<平台分配的域名> -v xhp-tls-data:/data \
  ghcr.io/<owner>/xhp-tls:latest
```

启动日志（以及 `/data/links.txt`）会打印可直接导入客户端的分享链接。

`hy2` 只跑 Hysteria2，需要放行 UDP 端口（平台没有 UDP 就用不了）。服务端用自签名证书，分享链接带 `insecure=1`，客户端不校验证书，所以证书重新生成后链接依然可用；未通过认证的 HTTP/3 请求（比如被主动探测）默认会被代理到 `https://news.ycombinator.com/`，可用 `MASQUERADE_URL` 换成别的站或设为 `off`。日志里同时给出证书 SHA-256，想钉证书就在链接后追加 `&pinSHA256=<指纹>`。`insecure=1` 意味着客户端不会发现中间人，只在你接受这一点时使用。

`xhp-tls` 容器里只有明文 HTTP 的 XHTTP，需要平台/Cloudflare 等在前面终结 TLS。分享链接里的域名、端口和是否 TLS 由 `SERVER_ADDR`、`PUBLIC_PORT`（默认 `443`）、`PUBLIC_TLS`（默认 `1`）决定，含义与 `vls-ws` 相同；直连明文端口时用 `PUBLIC_PORT=8443 PUBLIC_TLS=0`。`vls-ws` 的运行方式见下一节。

## vls-ws：只能暴露 HTTP 端口的平台 / cloudflared

一个容器里三个进程：Xray（VLESS+WS，只监听 `127.0.0.1`）、Caddy（唯一对外的 HTTP 监听，`PORT`，默认 8080：`/` 返回静态页面，随机 WS 路径转发给 Xray，其它路径 404）、可选的 cloudflared。容器自己不做 TLS、不开 UDP；任何一个进程退出，容器就整体退出（交给平台/`--restart` 重启）。静态页面来自 [DarknessShade/Masque-Generator](https://github.com/DarknessShade/Masque-Generator)（MIT，固定提交 `c970f21`，许可证见 `vls-ws/LICENSE.masque-generator`）。

`CLOUDFLARED` 三种取值：

| 值 | 行为 |
| --- | --- |
| `off`（默认） | 不启动 cloudflared。平台把 HTTPS 反代到容器的 `PORT`；`SERVER_ADDR` 填平台给的域名，链接默认 `443` + TLS（可用 `PUBLIC_PORT` / `PUBLIC_TLS=0` 改） |
| `token` | 命名隧道。设置 `CF_TUNNEL_TOKEN`；在 Cloudflare Zero Trust 里给该隧道加 Public Hostname，服务填 `http://localhost:<PORT>`；`SERVER_ADDR` 填该 Hostname |
| `quick` | 免账号的 quick tunnel，无需开放任何端口。日志里打印 `https://<随机>.trycloudflare.com`，分享链接自动使用该域名（443 + TLS）；域名每次重启都会变，且 Cloudflare 对其不提供 SLA |

```sh
# 平台终结 TLS（容器只监听 $PORT）
docker run -d --name vls-ws --restart unless-stopped -p 8080:8080 \
  -e SERVER_ADDR=<平台分配的域名> -v vls-ws-data:/data \
  ghcr.io/<owner>/vls-ws:latest
# cloudflared quick tunnel
docker run -d --name vls-ws --restart unless-stopped \
  -e CLOUDFLARED=quick -v vls-ws-data:/data \
  ghcr.io/<owner>/vls-ws:latest
# cloudflared 命名隧道
docker run -d --name vls-ws --restart unless-stopped \
  -e CLOUDFLARED=token -e CF_TUNNEL_TOKEN=<token> -e SERVER_ADDR=<隧道公网域名> -v vls-ws-data:/data \
  ghcr.io/<owner>/vls-ws:latest
docker logs vls-ws
```

Xray 26 对 WebSocket 传输每次启动会打印一条“已弃用、可能被移除”的警告；功能正常，镜像 tag 固定了 Xray 版本，已发布的镜像不受影响。

## 环境变量

| 变量 | 适用镜像 | 默认值 / 说明 |
| --- | --- | --- |
| `SERVER_ADDR` | 全部 | 仅用于生成分享链接，默认 `YOUR_SERVER_IP`；IPv6 需自带方括号；vls-ws 的 `quick` 模式忽略它 |
| `UUID` | real-hy2、xhp-tls、vls-ws | VLESS 用户 UUID；未设置则随机生成 |
| `SHORT_ID` | real-hy2 | Reality short id（1–8 字节十六进制）；未设置则随机生成 |
| `HY2_PASSWORD` | real-hy2、hy2 | Hysteria2 密码；未设置则随机生成 |
| `REALITY_PRIVATE_KEY` + `REALITY_PUBLIC_KEY` | real-hy2 | 必须同时设置；未设置则随机生成密钥对 |
| `REALITY_SNI` | real-hy2 | 默认 `www.cloudflare.com`（同时作为握手目标 `:443`） |
| `REALITY_PORT` / `HY2_PORT` | real-hy2 | 默认 `443` / `443`（TCP 与 UDP 互不冲突） |
| `HY2_PORT` | hy2 | 默认 `443`（UDP） |
| `MASQUERADE_URL` | hy2 | HTTP/3 伪装：未通过认证的请求会被反向代理到这个地址（`Host` 会改写成目标站），默认 `https://news.ycombinator.com/`；填 `off` 关闭（此时返回 404 页面）。只接受 `http://` / `https://` 地址，容器需要能访问该站 |
| `XHTTP_PORT` | xhp-tls | 默认 `8443` |
| `XHTTP_PATH` | xhp-tls | 以 `/` 开头；未设置则随机生成 |
| `PORT` | vls-ws | Caddy 对外 HTTP 端口，默认 `8080` |
| `XRAY_PORT` | vls-ws | Xray 内部端口（仅 127.0.0.1），默认 `10000`，必须不同于 `PORT` |
| `WS_PATH` | vls-ws | WebSocket 路径，以 `/` 开头且至少一个字符；未设置则随机生成 |
| `CLOUDFLARED` | vls-ws | `off`（默认）/ `token` / `quick` |
| `CF_TUNNEL_TOKEN` | vls-ws | `CLOUDFLARED=token` 时必填；只通过环境变量交给 cloudflared，不写入 `/data` |
| `PUBLIC_PORT` / `PUBLIC_TLS` | xhp-tls、vls-ws | 分享链接里的端口与是否 TLS，默认 `443` / `1`；vls-ws 的 `quick` 模式忽略 |
| `LISTEN_ADDR` | real-hy2、hy2、xhp-tls | 默认 `::`；容器不支持 IPv6 绑定时设为 `0.0.0.0`。vls-ws 不使用 |
| `LOG_LEVEL` | 全部 | real-hy2、hy2 默认 `warn`；xhp-tls、vls-ws 默认 `warning` |
| `CERT_CN` | real-hy2、hy2 | 证书 CN，默认 `cn.bing.com`；real-hy2、hy2 链接里的 `sni` 取这个值；证书 SAN 始终额外包含 `localhost` 和 `127.0.0.1` |
| `CERT_SAN` | real-hy2、hy2 | 额外 SAN，如 `DNS:a.com,IP:1.2.3.4` |
| `CERT_DAYS` | real-hy2、hy2 | 证书有效天数，默认 `3650` |

未设置的 UUID / 密钥 / 路径在首次启动时随机生成并保存在 `/data/state.env`，所以必须挂卷 `/data`，重建容器后才能保持不变。环境变量优先于 state 文件。

## 证书（real-hy2、hy2）

- 自签 ECDSA P-256，首次启动生成于 `/data/cert`（`server.crt` / `server.key`）。
- real-hy2：客户端必须钉证书指纹，日志与分享链接里已带 Hysteria2 的 `pinSHA256`。
- hy2：链接用 `insecure=1`，不钉指纹；指纹只打印在日志里供你自选使用。
- 换证书：删除卷内 `server.crt` / `server.key` 后重启容器。
- 自带证书：把证书与私钥以这两个文件名放入 `/data/cert`，已存在则不会生成。

## 安全说明

- 服务端会拦截目的地为私网/保留地址的流量（real-hy2、hy2）：sing-box 用显式 `ip_is_private` 规则（先解析域名再判断）；Xray 26 的 freedom 出站对 VLESS 入站默认拦截私网，因此需要 Xray ≥ 26。
- vls-ws：Xray 只监听 `127.0.0.1`，外部只能经 Caddy 的 WS 路径访问；认证靠 UUID，WS 路径只是隐藏入口。
- 容器以 root 运行，以便绑定 443。
