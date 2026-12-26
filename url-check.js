'use strict';

const dns = require('dns').promises;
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

async function resolveBlockedHost(hostname) {
  if (hostnameLooksBlocked(hostname)) return true;
  try {
    const records = await dns.lookup(hostname, { all: true });
    return records.some(record => isBlockedCheckAddress(record.address));
  } catch {
    // Unresolvable hosts fail later in fetch; do not treat DNS failure as loopback.
    return false;
  }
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
  if (hostnameLooksBlocked(parsed.hostname) || await resolveBlockedHost(parsed.hostname)) {
    return { ok: false, error: 'Loopback and link-local addresses are not allowed' };
  }
  if (allowedOrigins && allowedOrigins.size > 0 && !allowedOrigins.has(parsed.origin)) {
    return { ok: false, error: 'URL is not on the configured dashboard allowlist' };
  }
  if (!allowedOrigins || allowedOrigins.size === 0) {
    return { ok: false, error: 'No dashboard origin is configured' };
  }
  return { ok: true, parsed };
}

async function probe(url, signal) {
  const response = await fetch(url, {
    method: 'GET',
    redirect: 'manual',
    signal
  });
  if (response.body && typeof response.body.cancel === 'function') {
    try {
      await response.body.cancel();
    } catch {
      // The body may already be closed.
    }
  }
  return response.status;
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

  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), URL_CHECK_TIMEOUT_MS);

  try {
    const status = await probe(allowed.parsed.toString(), controller.signal);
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
