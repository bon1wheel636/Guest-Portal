'use strict';

const dns = require('dns').promises;
const http = require('http');
const https = require('https');
const net = require('net');
const { hostnameLooksBlocked, isBlockedCheckAddress } = require('./security-helpers');

const URL_CHECK_TIMEOUT_MS = 2500;

function reachabilityFromStatus(status) {
  if (status >= 200 && status < 400) {
    return { checked: true, reachable: true, status, error: null, authRequired: false };
  }
  if (status === 401 || status === 403) {
    return { checked: true, reachable: true, status, error: null, authRequired: true };
  }
  return {
    checked: true,
    reachable: false,
    status,
    error: status === 405 ? 'Method not allowed' : `HTTP ${status}`,
    authRequired: false
  };
}

function originOf(rawUrl) {
  try {
    return new URL(rawUrl).origin;
  } catch {
    return '';
  }
}

function allowedOriginsFromRooms(rooms, extraAllowlist) {
  const origins = new Set();
  (rooms || []).forEach(room => {
    const origin = originOf(room && room.dashboardUrl);
    if (origin) origins.add(origin);
  });
  (extraAllowlist || []).forEach(entry => {
    const origin = originOf(entry) || (typeof entry === 'string' ? entry.replace(/\/$/, '') : '');
    if (origin) origins.add(origin);
  });
  return origins;
}

function bareHostname(hostname) {
  return String(hostname || '').replace(/^\[|\]$/g, '');
}

async function resolveCheckTarget(hostname) {
  if (hostnameLooksBlocked(hostname)) {
    return { blocked: true };
  }
  const bare = bareHostname(hostname);
  if (net.isIP(bare)) {
    if (isBlockedCheckAddress(bare)) return { blocked: true };
    return { blocked: false, address: bare };
  }
  let records;
  try {
    records = await dns.lookup(bare, { all: true });
  } catch {
    return { blocked: false, unresolved: true };
  }
  if (!records.length || records.some(record => isBlockedCheckAddress(record.address))) {
    return { blocked: true };
  }
  // Pin the later connect to this validated address so a second lookup cannot
  // rebind the name to loopback or link-local after the allow check.
  return { blocked: false, address: records[0].address };
}

async function assertUrlAllowed(rawUrl, allowedOrigins) {
  let parsed;
  try {
    parsed = new URL(rawUrl);
  } catch {
    return { ok: false, error: 'Invalid URL' };
  }
  if (!['http:', 'https:'].includes(parsed.protocol)) {
    return { ok: false, error: 'URL must use http or https' };
  }
  const target = await resolveCheckTarget(parsed.hostname);
  if (target.blocked) {
    return { ok: false, error: 'Loopback and link-local addresses are not allowed' };
  }
  if (allowedOrigins && allowedOrigins.size > 0 && !allowedOrigins.has(parsed.origin)) {
    return { ok: false, error: 'URL is not on the configured dashboard allowlist' };
  }
  if (!allowedOrigins || allowedOrigins.size === 0) {
    return { ok: false, error: 'No dashboard origin is configured' };
  }
  return { ok: true, parsed, address: target.address || '', unresolved: Boolean(target.unresolved) };
}

function probe(parsed, address, signal) {
  const hostname = bareHostname(parsed.hostname);
  const port = parsed.port || (parsed.protocol === 'https:' ? 443 : 80);
  const lib = parsed.protocol === 'https:' ? https : http;
  return new Promise((resolve, reject) => {
    const req = lib.request({
      protocol: parsed.protocol,
      host: address,
      port,
      path: `${parsed.pathname}${parsed.search}`,
      method: 'GET',
      headers: { Host: parsed.host },
      servername: net.isIP(hostname) ? undefined : hostname,
      signal
    }, (res) => {
      res.resume();
      resolve(res.statusCode);
    });
    req.on('error', reject);
    req.end();
  });
}

// Browsers open a dashboard with GET. Home Assistant and some proxies answer
// HEAD with 405 while the same URL still serves the page.
async function checkUrlReachability(rawUrl, options = {}) {
  if (!rawUrl) {
    return { checked: false, reachable: false, status: null, error: 'No URL configured', authRequired: false };
  }

  const allowedOrigins = options.allowedOrigins instanceof Set
    ? options.allowedOrigins
    : allowedOriginsFromRooms(options.rooms, options.allowlist);

  const allowed = await assertUrlAllowed(rawUrl, allowedOrigins);
  if (!allowed.ok) {
    return { checked: true, reachable: false, status: null, error: allowed.error, authRequired: false };
  }
  if (!allowed.address || isBlockedCheckAddress(allowed.address)) {
    return {
      checked: true,
      reachable: false,
      status: null,
      error: allowed.unresolved ? 'Dashboard host could not be resolved' : 'Loopback and link-local addresses are not allowed',
      authRequired: false
    };
  }

  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), URL_CHECK_TIMEOUT_MS);

  try {
    const status = await probe(allowed.parsed, allowed.address, controller.signal);
    return reachabilityFromStatus(status);
  } catch (err) {
    return {
      checked: true,
      reachable: false,
      status: null,
      error: err.name === 'AbortError' ? 'Timed out' : err.message,
      authRequired: false
    };
  } finally {
    clearTimeout(timeout);
  }
}

module.exports = {
  checkUrlReachability,
  reachabilityFromStatus,
  allowedOriginsFromRooms,
  assertUrlAllowed
};
