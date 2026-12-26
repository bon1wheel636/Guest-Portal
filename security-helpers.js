'use strict';

const crypto = require('crypto');
const fs = require('fs');
const net = require('net');
const path = require('path');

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

function isLoopbackAddress(address) {
  if (!address) return false;
  const value = String(address).replace(/^::ffff:/, '');
  return value === '127.0.0.1' || value === '::1' || value === 'localhost';
}

function isLinkLocalAddress(address) {
  if (!address) return false;
  const value = String(address).replace(/^::ffff:/, '').toLowerCase();
  if (value.startsWith('169.254.')) return true;
  return value.startsWith('fe80:');
}

function isBlockedCheckAddress(address) {
  return isLoopbackAddress(address) || isLinkLocalAddress(address);
}

function hostnameLooksBlocked(hostname) {
  if (!hostname) return true;
  const host = hostname.replace(/^\[|\]$/g, '').toLowerCase();
  if (host === 'localhost' || host.endsWith('.localhost')) return true;
  if (net.isIP(host)) return isBlockedCheckAddress(host);
  return false;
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

function trustProxySetting(config) {
  const raw = config && typeof config.trustedProxy === 'string' ? config.trustedProxy.trim() : '';
  if (!raw) return 'loopback';
  return raw;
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
      "style-src 'self' 'unsafe-inline'",
      "script-src 'self' 'unsafe-inline'",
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
  isLoopbackAddress,
  isLinkLocalAddress,
  isBlockedCheckAddress,
  hostnameLooksBlocked,
  listenHostFromConfig,
  trustProxySetting,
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
