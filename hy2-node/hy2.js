#!/usr/bin/env node
'use strict';
// Standalone Hysteria2 server for a Node.js container: downloads sing-box, creates a self-signed
// certificate, writes the config, prints the share link and runs sing-box in the foreground.
// Usage: node hy2.js        (settings come from environment variables)
//   SERVER_ADDR      address written into the share link (default YOUR_SERVER_IP)
//   HY2_PORT         UDP port sing-box listens on inside the container (default 443)
//   PUBLIC_PORT      UDP port written into the share link (default: HY2_PORT)
//   HY2_PASSWORD     password (default: generated once and kept in DATA_DIR/state.json)
//   LISTEN_ADDR      listen address (default ::; use 0.0.0.0 when IPv6 is unavailable)
//   LOG_LEVEL        trace|debug|info|warn|error|fatal|panic (default warn)
//   CERT_CN          certificate CN/SAN and the sni in the link (default cn.bing.com)
//   CERT_MONTHS      certificate validity in months (default 120)
//   MASQUERADE_URL   unauthenticated HTTP/3 requests are proxied here (default https://news.ycombinator.com/, off disables)
//   SINGBOX_VERSION  latest (default) or a version such as 1.14.11
//   DATA_DIR         state directory (default ./hy2-data)

const fs = require('fs');
const path = require('path');
const https = require('https');
const zlib = require('zlib');
const crypto = require('crypto');
const { once } = require('events');
const { pipeline } = require('stream');
const { execFileSync, spawn } = require('child_process');

const REPO = 'SagerNet/sing-box';
const PASSWORD_RE = /^[A-Za-z0-9._~-]+$/;
const NOEXEC_HINT = ' (if this is a permission error, DATA_DIR may be mounted noexec: set DATA_DIR to a directory that allows running files)';

function die(msg) {
  console.error('error: ' + msg);
  process.exit(1);
}

function checkRegex(name, value, re) {
  if (!re.test(value)) die(name + ' has an invalid value: ' + value);
}

function checkPort(name, value) {
  checkRegex(name, value, /^[1-9][0-9]{0,4}$/);
  if (Number(value) > 65535) die(name + ' must be between 1 and 65535: ' + value);
}

function readTrimmed(file) {
  try {
    return fs.readFileSync(file, 'utf8').trim();
  } catch (_) {
    return '';
  }
}

function fileSize(file) {
  try {
    return fs.statSync(file).size;
  } catch (_) {
    return 0;
  }
}

function writeAtomic(file, data) {
  fs.writeFileSync(file + '.tmp', data);
  fs.renameSync(file + '.tmp', file);
}

// GET following redirects; resolves with the final IncomingMessage (any status).
function httpsGet(url, redirectsLeft) {
  return new Promise((resolve, reject) => {
    const req = https.get(url, { headers: { 'User-Agent': 'hy2-node' } }, (res) => {
      const loc = res.headers.location;
      if (res.statusCode >= 300 && res.statusCode < 400 && loc) {
        res.resume();
        if (redirectsLeft <= 0) reject(new Error('too many redirects'));
        else resolve(httpsGet(new URL(loc, url).href, redirectsLeft - 1));
      } else {
        resolve(res);
      }
    });
    req.setTimeout(30000, () => req.destroy(new Error('timeout')));
    req.on('error', reject);
  });
}

// The "latest" release is the target of the 302 from /releases/latest (never a prerelease).
function resolveLatest() {
  return new Promise((resolve, reject) => {
    const req = https.get('https://github.com/' + REPO + '/releases/latest', { headers: { 'User-Agent': 'hy2-node' } }, (res) => {
      res.resume();
      const m = /\/releases\/tag\/v([0-9]+(?:\.[0-9]+)+)$/.exec(res.headers.location || '');
      if (m) resolve(m[1]);
      else reject(new Error('cannot resolve the latest sing-box version (HTTP ' + res.statusCode + ')'));
    });
    req.setTimeout(30000, () => req.destroy(new Error('timeout')));
    req.on('error', reject);
  });
}

// Pull-based reader over a readable stream: exact-size reads, skips and copies without buffering the archive.
function makeReader(stream) {
  const it = stream[Symbol.asyncIterator]();
  let buf = Buffer.alloc(0);
  async function next() {
    const r = await it.next();
    if (r.done) throw new Error('unexpected end of archive');
    return r.value;
  }
  return {
    async read(n) {
      while (buf.length < n) buf = Buffer.concat([buf, await next()]);
      const out = buf.subarray(0, n);
      buf = buf.subarray(n);
      return out;
    },
    async skip(n) {
      while (n > 0) {
        if (buf.length === 0) buf = await next();
        const k = Math.min(n, buf.length);
        buf = buf.subarray(k);
        n -= k;
      }
    },
    async copy(n, writable) {
      while (n > 0) {
        if (buf.length === 0) buf = await next();
        const k = Math.min(n, buf.length);
        if (!writable.write(buf.subarray(0, k))) await once(writable, 'drain');
        buf = buf.subarray(k);
        n -= k;
      }
    },
  };
}

function cstr(buf, off, len) {
  return buf.toString('latin1', off, off + len).split('\0')[0];
}

// Extract exactly one regular file (wantName) from a tar stream into outPath.
async function untarOne(stream, wantName, outPath) {
  const rd = makeReader(stream);
  let pendingName = null; // long name from a GNU 'L' or PAX 'x' header, applies to the next entry
  for (;;) {
    const h = await rd.read(512);
    if (h.every((b) => b === 0)) break; // end-of-archive marker
    let name = cstr(h, 0, 100);
    if (cstr(h, 257, 5) === 'ustar') {
      const prefix = cstr(h, 345, 155);
      if (prefix) name = prefix + '/' + name;
    }
    const size = parseInt(cstr(h, 124, 12).trim() || '0', 8);
    const type = String.fromCharCode(h[156]);
    const padded = Math.ceil(size / 512) * 512;
    if (type === 'L' || type === 'x') {
      const body = (await rd.read(padded)).toString('utf8', 0, size);
      if (type === 'L') {
        pendingName = body.replace(/\0+$/, '');
      } else {
        const m = /(?:^|\n)\d+ path=([^\n]*)\n/.exec(body);
        if (m) pendingName = m[1];
      }
      continue;
    }
    const full = pendingName || name;
    pendingName = null;
    if ((type === '0' || type === '\0') && full === wantName) {
      const w = fs.createWriteStream(outPath, { mode: 0o755 });
      await rd.copy(size, w);
      w.end();
      await once(w, 'finish');
      return;
    }
    await rd.skip(padded);
  }
  throw new Error(wantName + ' not found in the archive');
}

// Download sing-box once; reuse it afterwards. A binary placed at `bin` by hand is also reused.
async function ensureBinary(bin, versionFile, want, goArch) {
  if (fs.existsSync(bin) && (want === 'latest' || readTrimmed(versionFile) === want)) return;
  const tmp = bin + '.tmp';
  let version = want;
  let res = null;
  let gunzip = null;
  try {
    if (want === 'latest') version = await resolveLatest();
    const name = 'sing-box-' + version + '-linux-' + goArch + '-musl';
    const url = 'https://github.com/' + REPO + '/releases/download/v' + version + '/' + name + '.tar.gz';
    res = await httpsGet(url, 5);
    if (res.statusCode !== 200) {
      res.resume();
      throw new Error('HTTP ' + res.statusCode + ' ' + url);
    }
    gunzip = zlib.createGunzip();
    pipeline(res, gunzip, () => {});
    await untarOne(gunzip, name + '/sing-box', tmp);
    fs.chmodSync(tmp, 0o755);
    fs.renameSync(tmp, bin);
  } catch (err) {
    try {
      fs.unlinkSync(tmp);
    } catch (_) {}
    die('download failed: ' + err.message + ' (to skip the download, place a sing-box binary at ' + bin + ')');
  }
  if (gunzip) gunzip.destroy();
  if (res) res.destroy();
  fs.writeFileSync(versionFile, version + '\n');
  console.error('downloaded sing-box ' + version + ' to ' + bin);
}

function ensureCert(bin, certDir, certCn, certMonths) {
  const crt = path.join(certDir, 'server.crt');
  const key = path.join(certDir, 'server.key');
  if (fileSize(crt) > 0 && fileSize(key) > 0) return { crt, key };
  let out;
  try {
    out = execFileSync(bin, ['generate', 'tls-keypair', certCn, '-m', certMonths], { encoding: 'utf8' });
  } catch (err) {
    die('cannot generate the certificate: ' + err.message + NOEXEC_HINT);
  }
  const k = /-----BEGIN PRIVATE KEY-----[\s\S]+?-----END PRIVATE KEY-----/.exec(out);
  const c = /-----BEGIN CERTIFICATE-----[\s\S]+?-----END CERTIFICATE-----/.exec(out);
  if (!k || !c) die('cannot parse the output of "sing-box generate tls-keypair"');
  writeAtomic(key, k[0] + '\n');
  writeAtomic(crt, c[0] + '\n');
  console.error('generated self-signed certificate: ' + crt);
  return { crt, key };
}

// SHA-256 of the DER certificate, lowercase hex (same value as `openssl x509 -fingerprint -sha256` without colons).
function certSha256(crtFile) {
  const m = /-----BEGIN CERTIFICATE-----([\s\S]+?)-----END CERTIFICATE-----/.exec(fs.readFileSync(crtFile, 'utf8'));
  if (!m) die('cannot read the certificate: ' + crtFile);
  return crypto.createHash('sha256').update(Buffer.from(m[1].replace(/\s+/g, ''), 'base64')).digest('hex');
}

// Precedence: environment, then state.json, then a newly generated value (stored in state.json).
function ensurePassword(stateFile) {
  if (process.env.HY2_PASSWORD) return process.env.HY2_PASSWORD;
  let state = {};
  if (fs.existsSync(stateFile)) {
    try {
      state = JSON.parse(fs.readFileSync(stateFile, 'utf8'));
    } catch (err) {
      die('cannot read ' + stateFile + ': ' + err.message);
    }
  }
  if (!state.HY2_PASSWORD) {
    state.HY2_PASSWORD = crypto.randomBytes(16).toString('hex');
    fs.writeFileSync(stateFile, JSON.stringify(state, null, 2) + '\n');
  }
  checkRegex('HY2_PASSWORD', state.HY2_PASSWORD, PASSWORD_RE);
  return state.HY2_PASSWORD;
}

async function main() {
  if (process.platform !== 'linux') die('unsupported platform: ' + process.platform);
  const goArch = { x64: 'amd64', arm64: 'arm64' }[process.arch];
  if (!goArch) die('unsupported arch: ' + process.arch);
  process.umask(0o077);

  const e = (name, def) => process.env[name] || def;
  const hy2Port = e('HY2_PORT', '443');
  const publicPort = e('PUBLIC_PORT', hy2Port);
  const logLevel = e('LOG_LEVEL', 'warn');
  const listenAddr = e('LISTEN_ADDR', '::');
  const certCn = e('CERT_CN', 'cn.bing.com');
  const certMonths = e('CERT_MONTHS', '120');
  const masq = e('MASQUERADE_URL', 'https://news.ycombinator.com/');
  const wantVersion = e('SINGBOX_VERSION', 'latest');
  const dataDir = path.resolve(e('DATA_DIR', path.join(process.cwd(), 'hy2-data')));
  const serverAddr = e('SERVER_ADDR', 'YOUR_SERVER_IP');

  checkRegex('LOG_LEVEL', logLevel, /^(trace|debug|info|warn|error|fatal|panic)$/);
  checkPort('HY2_PORT', hy2Port);
  checkPort('PUBLIC_PORT', publicPort);
  checkRegex('CERT_CN', certCn, /^[A-Za-z0-9.-]+$/);
  checkRegex('CERT_MONTHS', certMonths, /^[1-9][0-9]{0,3}$/);
  checkRegex('MASQUERADE_URL', masq, /^(off|https?:\/\/[A-Za-z0-9.-]+(:[0-9]{1,5})?(\/\S*)?)$/);
  checkRegex('SINGBOX_VERSION', wantVersion, /^(latest|[0-9]+(\.[0-9]+)+)$/);
  if (process.env.HY2_PASSWORD) checkRegex('HY2_PASSWORD', process.env.HY2_PASSWORD, PASSWORD_RE);

  const binDir = path.join(dataDir, 'bin');
  const certDir = path.join(dataDir, 'cert');
  fs.mkdirSync(binDir, { recursive: true });
  fs.mkdirSync(certDir, { recursive: true });

  const bin = path.join(binDir, 'sing-box');
  await ensureBinary(bin, bin + '.version', wantVersion, goArch);
  const cert = ensureCert(bin, certDir, certCn, certMonths);
  const password = ensurePassword(path.join(dataDir, 'state.json'));

  const inbound = {
    type: 'hysteria2',
    tag: 'hy2',
    listen: listenAddr,
    listen_port: Number(hy2Port),
    users: [{ password: password }],
    tls: { enabled: true, alpn: ['h3'], certificate_path: cert.crt, key_path: cert.key },
  };
  if (masq !== 'off') inbound.masquerade = { type: 'proxy', url: masq, rewrite_host: true };
  const config = {
    log: { level: logLevel, timestamp: true },
    inbounds: [inbound],
    outbounds: [{ type: 'direct', tag: 'direct' }],
    route: { rules: [{ action: 'resolve' }, { ip_is_private: true, action: 'reject' }], final: 'direct' },
  };
  const configFile = path.join(dataDir, 'config.json');
  fs.writeFileSync(configFile, JSON.stringify(config, null, 2) + '\n');
  try {
    execFileSync(bin, ['check', '-c', configFile], { stdio: 'inherit' });
  } catch (err) {
    die('sing-box check failed: ' + err.message + NOEXEC_HINT);
  }

  const lines = ['=== hy2 ==='];
  if (!process.env.SERVER_ADDR) {
    lines.push("NOTE: SERVER_ADDR is not set; replace YOUR_SERVER_IP in the links with this server's address.");
  }
  lines.push(
    masq === 'off'
      ? 'HTTP/3 masquerade: off (unauthenticated requests get a 404 page)'
      : 'HTTP/3 masquerade: unauthenticated requests are proxied to ' + masq,
  );
  lines.push('Hysteria2 (udp/' + hy2Port + '), self-signed certificate; the link makes clients skip verification (insecure=1):');
  lines.push('hysteria2://' + password + '@' + serverAddr + ':' + publicPort + '/?insecure=1&sni=' + certCn + '#hy2');
  lines.push('');
  lines.push('certificate sha256 (append &pinSHA256=<this> to the link to pin the certificate): ' + certSha256(cert.crt));
  const text = lines.join('\n') + '\n';
  fs.writeFileSync(path.join(dataDir, 'links.txt'), text);
  process.stdout.write(text);

  const child = spawn(bin, ['run', '-c', configFile], { stdio: 'inherit' });
  child.on('error', (err) => die('cannot run ' + bin + ': ' + err.message + NOEXEC_HINT));
  child.on('exit', (code) => process.exit(code === null ? 1 : code));
  ['SIGINT', 'SIGTERM', 'SIGHUP'].forEach((sig) => process.on(sig, () => child.kill(sig)));
}

main().catch((err) => die(String(err && err.stack ? err.stack : err)));
