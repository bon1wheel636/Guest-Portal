'use strict';

const crypto = require('crypto');
const fs = require('fs');
const net = require('net');
const path = require('path');
const proxyaddr = require('proxy-addr');

const SECRET_FILE_MODE = 0o600;
const SECRET_DIR_MODE = 0o700;
const BCRYPT_COST = 12;
const JSON_BODY_LIMIT = '64kb';
const SETUP_TOKEN_NAME = 'setup-token';
const COOKIE_SECRET_NAME = 'cookie-secret';
const UNIFI_CLIENT_COOKIE = 'unifiClient';
const UNIFI_CLIENT_TTL_MS = 30 * 60 * 1000;

const SECRET_FILE_NAMES = [
  'config.json',
  'storage.json',
  'sessions.json',
  'guest-tokens.json',
  'admin-sessions.json',
  'login-failures.json',
  'setup-token',
  'cookie-secret',
  '.smbcredentials'
];

function applyProcessUmask() {
  process.umask(0o077);
}

function writeSecretFile(filePath, contents) {
  fs.writeFileSync(filePath, contents, { mode: SECRET_FILE_MODE });
  try {
    fs.chmodSync(filePath, SECRET_FILE_MODE);
  } catch {
    // Best-effort on filesystems that ignore chmod.
  }
}

function ensureSecretDir(dirPath) {
  fs.mkdirSync(dirPath, { recursive: true, mode: SECRET_DIR_MODE });
  try {
    fs.chmodSync(dirPath, SECRET_DIR_MODE);
  } catch {
    // Directory may be owned by another user in tests.
  }
}

function tightenSecretPermissions(dirPath) {
  if (!dirPath || !fs.existsSync(dirPath)) return;
  ensureSecretDir(dirPath);
  for (const name of SECRET_FILE_NAMES) {
    const filePath = path.join(dirPath, name);
    try {
      const stat = fs.lstatSync(filePath);
      if (!stat.isFile() || stat.isSymbolicLink()) continue;
      fs.chmodSync(filePath, SECRET_FILE_MODE);
    } catch {
      // Missing files are created later with the restrictive mode.
    }
  }
}

function expandIpv6(host) {
  let value = String(host || '').toLowerCase().replace(/^\[|\]$/g, '');
  const zone = value.indexOf('%');
  if (zone !== -1) value = value.slice(0, zone);
  if (!value.includes(':')) return null;
  const dotted = value.match(/^(.*:)(\d{1,3}(?:\.\d{1,3}){3})$/);
  if (dotted) {
    if (net.isIP(dotted[2]) !== 4) return null;
    const octets = dotted[2].split('.').map(part => Number(part));
    value = `${dotted[1]}${((octets[0] << 8) | octets[1]).toString(16)}:${((octets[2] << 8) | octets[3]).toString(16)}`;
  }
  const halves = value.split('::');
  if (halves.length > 2) return null;
  const head = halves[0] ? halves[0].split(':') : [];
  const tail = halves.length === 2 && halves[1] ? halves[1].split(':') : [];
  if (head.some(part => !/^[0-9a-f]{1,4}$/.test(part)) || tail.some(part => !/^[0-9a-f]{1,4}$/.test(part))) {
    return null;
  }
  const missing = 8 - head.length - tail.length;
  if (halves.length === 1 && missing !== 0) return null;
  if (halves.length === 2 && missing < 0) return null;
  const parts = halves.length === 2
    ? [...head, ...Array(missing).fill('0'), ...tail]
    : head;
  if (parts.length !== 8) return null;
  return parts.map(part => parseInt(part, 16));
}

function ipv4FromHextets(hi, lo) {
  return `${(hi >> 8) & 255}.${hi & 255}.${(lo >> 8) & 255}.${lo & 255}`;
}

function ipv4FromMapped(host) {
  const parts = expandIpv6(host);
  if (!parts) return '';
  const [a, b, c, d, e, f, g, h] = parts;
  // IPv4-mapped ::ffff:0:0/96, including dotted and hex spellings.
  if (a === 0 && b === 0 && c === 0 && d === 0 && e === 0 && f === 0xffff) {
    return ipv4FromHextets(g, h);
  }
  // SIIT IPv4-translated ::ffff:0:0:0/96.
  if (a === 0 && b === 0 && c === 0 && d === 0 && e === 0xffff && f === 0) {
    return ipv4FromHextets(g, h);
  }
  // Deprecated IPv4-compatible ::/96, excluding :: and ::1.
  if (a === 0 && b === 0 && c === 0 && d === 0 && e === 0 && f === 0 && !(g === 0 && (h === 0 || h === 1))) {
    return ipv4FromHextets(g, h);
  }
  // NAT64 well-known prefix 64:ff9b::/96.
  if (a === 0x64 && b === 0xff9b && c === 0 && d === 0 && e === 0 && f === 0) {
    return ipv4FromHextets(g, h);
  }
  // NAT64 local-use prefix 64:ff9b:1::/48. RFC 6052 places the IPv4 address
  // around the u octet: hextet 3, then the low byte of hextet 4 and hextet 5.
  if (a === 0x64 && b === 0xff9b && c === 0x0001) {
    return `${(d >> 8) & 255}.${d & 255}.${e & 255}.${(f >> 8) & 255}`;
  }
  // 6to4 2002::/16 embeds the IPv4 address in the next 32 bits.
  if (a === 0x2002) {
    return ipv4FromHextets(b, c);
  }
  // Teredo 2001:0000::/32 stores the client IPv4 in the last 32 bits, XOR 0xffffffff.
  if (a === 0x2001 && b === 0) {
    return ipv4FromHextets(g ^ 0xffff, h ^ 0xffff);
  }
  // Non-standard ::ffff:0:0:0:x:x embeds IPv4 after an extra zero hextet.
  if (a === 0 && b === 0 && c === 0xffff && d === 0 && e === 0 && f === 0) {
    return ipv4FromHextets(g, h);
  }
  return '';
}

function ipv4Octets(address) {
  if (net.isIP(address) !== 4) return null;
  return address.split('.').map(part => Number(part));
}

function ipv4InCidr(address, base, bits) {
  const ip = ipv4Octets(address);
  const network = ipv4Octets(base);
  if (!ip || !network) return false;
  const mask = bits === 0 ? 0 : (~0 << (32 - bits)) >>> 0;
  const ipNum = ((ip[0] << 24) >>> 0) + (ip[1] << 16) + (ip[2] << 8) + ip[3];
  const baseNum = ((network[0] << 24) >>> 0) + (network[1] << 16) + (network[2] << 8) + network[3];
  return (ipNum & mask) === (baseNum & mask);
}

function decimalIpv4(hostname) {
  if (!/^\d+$/.test(hostname)) return '';
  const value = Number(hostname);
  if (!Number.isInteger(value) || value < 0 || value > 0xffffffff) return '';
  return `${(value >>> 24) & 255}.${(value >>> 16) & 255}.${(value >>> 8) & 255}.${value & 255}`;
}

function normalizeClientIp(address) {
  if (!address) return '';
  let value = String(address).trim().toLowerCase().replace(/^\[|\]$/g, '');
  const mapped = ipv4FromMapped(value);
  if (mapped) return mapped;
  return value;
}

function isBlockedCheckAddress(address) {
  const value = normalizeClientIp(address);
  if (!value) return false;
  if (value === '::1' || value === '::' || value === 'localhost') return true;
  if (net.isIP(value) === 4) {
    return ipv4InCidr(value, '127.0.0.0', 8)
      || ipv4InCidr(value, '0.0.0.0', 8)
      || ipv4InCidr(value, '169.254.0.0', 16);
  }
  // fe80::/10 covers fe80:: through febf::.
  return /^fe[89ab][0-9a-f]:/.test(value);
}

function hostnameLooksBlocked(hostname) {
  if (!hostname) return true;
  const host = hostname.replace(/^\[|\]$/g, '').toLowerCase();
  if (host === 'localhost' || host.endsWith('.localhost')) return true;
  const decimal = decimalIpv4(host);
  if (decimal) return isBlockedCheckAddress(decimal);
  if (net.isIP(host) || host.includes(':')) return isBlockedCheckAddress(host);
  return false;
}

function clientIpMatches(requestIp, clientIp) {
  const left = normalizeClientIp(requestIp);
  const right = normalizeClientIp(clientIp);
  return Boolean(left && right && left === right);
}

function listenHostFromConfig(config) {
  const raw = config && typeof config.listenHost === 'string' ? config.listenHost.trim() : '';
  if (raw) return raw;
  // Existing installs never stored listenHost and expected every interface so a
  // reverse proxy on another host could reach :3000. Keep that until the admin
  // sets listenHost. New installs write 127.0.0.1.
  if (config && config.adminHash && config.adminHash !== '<bcrypt_hash_placeholder>') {
    return '0.0.0.0';
  }
  return '127.0.0.1';
}

function ipv6Bytes(words) {
  const bytes = Buffer.alloc(16);
  words.forEach((word, index) => bytes.writeUInt16BE(word, index * 2));
  return bytes;
}

function maskAddressBytes(bytes, prefix) {
  const masked = Buffer.from(bytes);
  const full = Math.floor(prefix / 8);
  const remain = prefix % 8;
  for (let i = full + (remain ? 1 : 0); i < masked.length; i += 1) masked[i] = 0;
  if (remain) masked[full] &= (0xff << (8 - remain)) & 0xff;
  return masked;
}

function rangeContainsPrefix(network, prefix, target, targetPrefix) {
  if (prefix > targetPrefix) return false;
  return maskAddressBytes(target, prefix).equals(network);
}

function ipv4Bytes(address) {
  const octets = ipv4Octets(address);
  if (!octets) return null;
  return Buffer.from(octets);
}

function trustedProxyRangeError(address, prefix, family) {
  if (family === 4) {
    const bytes = ipv4Bytes(address);
    if (!bytes) return 'Not an IPv4 address';
    if (bytes.equals(Buffer.alloc(4))) return 'Refusing the unspecified address';
    const network = maskAddressBytes(bytes, prefix);
    if (rangeContainsPrefix(network, prefix, Buffer.alloc(4), 0)) {
      return 'Refusing a range that covers all of IPv4';
    }
    return '';
  }
  const words = expandIpv6(address);
  if (!words) return 'Not an IPv6 address';
  const bytes = ipv6Bytes(words);
  if (bytes.equals(Buffer.alloc(16))) return 'Refusing the unspecified address';
  // Dotted tails are decoded by expandIpv6 before the mapped and compat checks.
  if (ipv4FromMapped(address) === '0.0.0.0') return 'Refusing the unspecified address';
  const network = maskAddressBytes(bytes, prefix);
  if (rangeContainsPrefix(network, prefix, Buffer.alloc(16), 0)) {
    return 'Refusing a range that covers all of IPv6';
  }
  const covers = [
    // IPv4-compatible ::/96, IPv4-mapped ::ffff:0:0/96, SIIT ::ffff:0:0:0/96,
    // NAT64 64:ff9b::/96, the extra-zero form 0:0:ffff::/96, and
    // ::ffff:0:0:0:0/96 (0000:0000:0000:ffff::/96) each embed every IPv4 address.
    Buffer.from([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
    Buffer.from([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 0, 0, 0, 0]),
    Buffer.from([0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 0, 0, 0, 0, 0, 0]),
    Buffer.from([0, 0x64, 0xff, 0x9b, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
    Buffer.from([0, 0, 0, 0, 0xff, 0xff, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
    Buffer.from([0, 0, 0, 0, 0, 0, 0xff, 0xff, 0, 0, 0, 0, 0, 0, 0, 0])
  ];
  for (const target of covers) {
    if (rangeContainsPrefix(network, prefix, target, 96)) {
      return 'Refusing a range that covers all of IPv4';
    }
  }
  // Teredo 2001::/32 embeds every client IPv4 address.
  const teredo = Buffer.from([0x20, 0x01, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
  if (rangeContainsPrefix(network, prefix, teredo, 32)) {
    return 'Refusing a range that covers all of IPv4';
  }
  return '';
}

// IPv4-mapped ::ffff:0:0/96, SIIT ::ffff:0:0:0/96, and IPv4-compatible ::/96
// carry the IPv4 address in the last 32 bits. A prefix on those forms is an
// IPv4 prefix of length - 96, so /96 and shorter cover every IPv4 client.
function embeddedIpv4Proxy(address, prefix) {
  const words = expandIpv6(address);
  if (!words) return null;
  const [a, b, c, d, e, f, g, h] = words;
  const mapped = a === 0 && b === 0 && c === 0 && d === 0 && e === 0 && f === 0xffff;
  const siit = a === 0 && b === 0 && c === 0 && d === 0 && e === 0xffff && f === 0;
  // :: and ::1 stay IPv6. Every other ::/96 address is the deprecated compatible form.
  const compat = a === 0 && b === 0 && c === 0 && d === 0 && e === 0 && f === 0
    && !(g === 0 && (h === 0 || h === 1));
  if (!mapped && !siit && !compat) return null;
  return { address: ipv4FromHextets(g, h), prefix: prefix - 96 };
}

// Accept loopback, or one or more IPv4/IPv6 addresses or CIDRs.
// IPv4 prefixes must be /16 or longer. IPv6 prefixes must be /32 or longer.
// Mapped, SIIT, and IPv4-compatible forms are stored as the embedded IPv4.
function normalizeTrustedProxy(raw) {
  const text = String(raw || '').trim();
  if (!text) return { ok: false, error: 'Enter at least one proxy address or CIDR.' };
  if (text === 'loopback') return { ok: true, value: 'loopback' };
  const parts = text.split(',').map(part => part.trim()).filter(Boolean);
  if (!parts.length) return { ok: false, error: 'Enter at least one proxy address or CIDR.' };
  const normalized = [];
  for (const part of parts) {
    if (part.includes('%')) {
      return { ok: false, error: `Refusing a zone ID: ${part}` };
    }
    const slash = part.lastIndexOf('/');
    const address = slash === -1 ? part : part.slice(0, slash);
    const prefixText = slash === -1 ? '' : part.slice(slash + 1);
    const family = net.isIP(address);
    if (!family) return { ok: false, error: `Not an IPv4 or IPv6 address or CIDR: ${part}` };
    const canonical = family === 4 ? address : address.toLowerCase();
    let prefix = family === 4 ? 32 : 128;
    if (slash !== -1) {
      if (!/^[0-9]+$/.test(prefixText)) {
        return { ok: false, error: `CIDR prefix must be a number: ${part}` };
      }
      prefix = Number(prefixText);
      const max = family === 4 ? 32 : 128;
      const min = family === 4 ? 16 : 32;
      if (prefix < 0 || prefix > max) {
        return { ok: false, error: `CIDR prefix is out of range: ${part}` };
      }
      if (prefix < min) {
        return { ok: false, error: `Refusing a catch-all or too-short prefix: ${part}` };
      }
    }
    if (family === 6) {
      const embedded = embeddedIpv4Proxy(canonical, prefix);
      if (embedded) {
        if (prefix <= 96 || embedded.prefix < 16) {
          return { ok: false, error: `Refusing a catch-all or too-short prefix: ${part}` };
        }
        const rangeError = trustedProxyRangeError(embedded.address, embedded.prefix, 4);
        if (rangeError) return { ok: false, error: `${rangeError}: ${part}` };
        normalized.push(embedded.prefix === 32 ? embedded.address : `${embedded.address}/${embedded.prefix}`);
        continue;
      }
    }
    const rangeError = trustedProxyRangeError(canonical, prefix, family);
    if (rangeError) return { ok: false, error: `${rangeError}: ${part}` };
    normalized.push(slash === -1 ? canonical : `${canonical}/${prefix}`);
  }
  const value = normalized.join(',');
  if (!expressCanCompileTrustedProxy(value)) {
    return { ok: false, error: `Express cannot compile this trusted proxy value: ${text}` };
  }
  return { ok: true, value };
}

function expressCanCompileTrustedProxy(value) {
  try {
    const parts = String(value || '').split(',').map(part => part.trim()).filter(Boolean);
    if (!parts.length) return false;
    proxyaddr.compile(parts);
    return true;
  } catch {
    return false;
  }
}

function trustProxySetting(config) {
  const raw = config && typeof config.trustedProxy === 'string' ? config.trustedProxy.trim() : '';
  if (!raw) return 'loopback';
  const normalized = normalizeTrustedProxy(raw);
  if (!normalized.ok || !expressCanCompileTrustedProxy(normalized.value)) return 'loopback';
  return normalized.value;
}

function trustedProxyStartupWarning(config) {
  const raw = config && typeof config.trustedProxy === 'string' ? config.trustedProxy.trim() : '';
  if (!raw || raw === 'loopback') return '';
  const normalized = normalizeTrustedProxy(raw);
  if (normalized.ok) return '';
  return `WARNING: trustedProxy ${JSON.stringify(raw)} is invalid or a catch-all (${normalized.error}). Ignoring it and trusting loopback only.`;
}

function csvEscape(value) {
  if (value === null || value === undefined) return '';
  let text = String(value);
  // Spreadsheet formula injection: prefix cells that a CSV consumer may execute.
  if (/^[=+\-@\t\r]/.test(text)) {
    text = `'${text}`;
  }
  if (/[",\r\n]/.test(text)) {
    return `"${text.replace(/"/g, '""')}"`;
  }
  return text;
}

const EVENT_NAME_PATTERN = /^[\w][\w .,'&()+-]{0,99}$/;

function validateEventName(name) {
  if (typeof name !== 'string') return 'Event name is required';
  const trimmed = name.trim();
  if (!trimmed) return 'Event name is required';
  if (trimmed.length > 100) return 'Event name is too long';
  if (!EVENT_NAME_PATTERN.test(trimmed)) {
    return 'Event name may only contain letters, numbers, spaces, and basic punctuation';
  }
  return null;
}

function readOrCreateSecret(filePath, bytes = 32) {
  try {
    const existing = fs.readFileSync(filePath, 'utf8').trim();
    if (existing) return existing;
  } catch {
    // Create a new secret below.
  }
  const secret = crypto.randomBytes(bytes).toString('hex');
  writeSecretFile(filePath, `${secret}\n`);
  return secret;
}

function setupTokenPath(configDir) {
  return path.join(configDir, SETUP_TOKEN_NAME);
}

function ensureSetupToken(configDir) {
  ensureSecretDir(configDir);
  const filePath = setupTokenPath(configDir);
  if (fs.existsSync(filePath)) {
    try {
      fs.chmodSync(filePath, SECRET_FILE_MODE);
    } catch {
      // Ignore chmod failures on exotic filesystems.
    }
    return fs.readFileSync(filePath, 'utf8').trim();
  }
  const token = crypto.randomBytes(24).toString('hex');
  writeSecretFile(filePath, `${token}\n`);
  return token;
}

function readSetupToken(configDir) {
  try {
    return fs.readFileSync(setupTokenPath(configDir), 'utf8').trim();
  } catch {
    return '';
  }
}

function deleteSetupToken(configDir) {
  try {
    fs.unlinkSync(setupTokenPath(configDir));
  } catch {
    // Already gone.
  }
}

function tokensMatch(provided, expected) {
  if (!provided || !expected) return false;
  const a = Buffer.from(String(provided));
  const b = Buffer.from(String(expected));
  if (a.length !== b.length) return false;
  return crypto.timingSafeEqual(a, b);
}

function cookieSecretPath(configDir) {
  return path.join(configDir, COOKIE_SECRET_NAME);
}

function signUnifiClientCookie(secret, mac, expiresAt) {
  const payload = `${mac}|${expiresAt}`;
  const hmac = crypto.createHmac('sha256', secret).update(payload).digest('hex');
  return `${payload}|${hmac}`;
}

function verifyUnifiClientCookie(secret, value) {
  if (!secret || typeof value !== 'string') return null;
  const parts = value.split('|');
  if (parts.length !== 3) return null;
  const [mac, expiresRaw, hmac] = parts;
  const expiresAt = Number(expiresRaw);
  if (!mac || !Number.isFinite(expiresAt) || expiresAt < Date.now()) return null;
  const expected = crypto.createHmac('sha256', secret).update(`${mac}|${expiresAt}`).digest('hex');
  const a = Buffer.from(hmac);
  const b = Buffer.from(expected);
  if (a.length !== b.length || !crypto.timingSafeEqual(a, b)) return null;
  return { mac, expiresAt };
}

function securityHeaders(req) {
  const headers = {
    'X-Content-Type-Options': 'nosniff',
    'X-Frame-Options': 'DENY',
    'Referrer-Policy': 'strict-origin-when-cross-origin',
    'Permissions-Policy': 'camera=(), microphone=(), geolocation=()',
    'Content-Security-Policy': [
      "default-src 'self'",
      "img-src 'self' data: blob:",
      "style-src 'self'",
      "script-src 'self'",
      "connect-src 'self'",
      "frame-src 'self'",
      "object-src 'none'",
      "base-uri 'self'",
      "form-action 'self'"
    ].join('; ')
  };
  if (req && req.secure) {
    headers['Strict-Transport-Security'] = 'max-age=15552000; includeSubDomains';
  }
  return headers;
}

function corsOriginAllowed(origin, portalPublicUrl) {
  if (!origin) return false;
  const allowed = typeof portalPublicUrl === 'string' ? portalPublicUrl.trim().replace(/\/$/, '') : '';
  if (!allowed) return false;
  return origin === allowed;
}

module.exports = {
  SECRET_FILE_MODE,
  SECRET_DIR_MODE,
  BCRYPT_COST,
  JSON_BODY_LIMIT,
  SETUP_TOKEN_NAME,
  COOKIE_SECRET_NAME,
  UNIFI_CLIENT_COOKIE,
  UNIFI_CLIENT_TTL_MS,
  SECRET_FILE_NAMES,
  applyProcessUmask,
  writeSecretFile,
  ensureSecretDir,
  tightenSecretPermissions,
  normalizeClientIp,
  clientIpMatches,
  isBlockedCheckAddress,
  hostnameLooksBlocked,
  listenHostFromConfig,
  normalizeTrustedProxy,
  trustProxySetting,
  trustedProxyStartupWarning,
  expressCanCompileTrustedProxy,
  csvEscape,
  EVENT_NAME_PATTERN,
  validateEventName,
  readOrCreateSecret,
  setupTokenPath,
  ensureSetupToken,
  readSetupToken,
  deleteSetupToken,
  tokensMatch,
  cookieSecretPath,
  signUnifiClientCookie,
  verifyUnifiClientCookie,
  securityHeaders,
  corsOriginAllowed
};
