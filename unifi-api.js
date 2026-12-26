const crypto = require('crypto');
const https = require('https');

let insecureTlsWarned = false;

function normalizeFingerprint(raw) {
  if (raw == null || String(raw).trim() === '') return '';
  const compact = String(raw).trim().toLowerCase().replace(/[^0-9a-f]/g, '');
  if (compact.length !== 64) {
    throw new Error('UniFi certificate fingerprint must be a SHA-256 hex value');
  }
  return compact;
}

function warnInsecureTls() {
  if (insecureTlsWarned) return;
  insecureTlsWarned = true;
  console.warn('WARNING: UniFi TLS certificate verification is disabled (unifiTlsInsecure=true). Use this only for a self-signed console on a trusted LAN.');
}

function fingerprintBytes(value) {
  const compact = String(value || '').toLowerCase().replace(/[^0-9a-f]/g, '');
  if (compact.length !== 64) return null;
  return Buffer.from(compact, 'hex');
}

function fingerprintsMatch(actual, expected) {
  const left = fingerprintBytes(actual);
  const right = fingerprintBytes(expected);
  if (!left || !right || left.length !== right.length) return false;
  return crypto.timingSafeEqual(left, right);
}

function tlsRequestOptions({ tlsInsecure, tlsFingerprint }) {
  const pinned = tlsFingerprint ? normalizeFingerprint(tlsFingerprint) : '';
  // A configured pin is never ignored. Self-signed consoles cannot pass CA
  // verification, so pinning connects without CA trust and checks the cert
  // fingerprint before the API key is written.
  if (pinned) {
    return { rejectUnauthorized: false, pinned };
  }
  if (tlsInsecure) {
    warnInsecureTls();
    return { rejectUnauthorized: false, pinned: '' };
  }
  return { rejectUnauthorized: true, pinned: '' };
}

function readControllerFingerprint(consoleUrl) {
  const origin = normalizeConsoleUrl(consoleUrl);
  if (!origin) return Promise.reject(new Error('UniFi console URL is required'));
  const target = new URL(origin);
  return new Promise((resolve, reject) => {
    const req = https.request({
      protocol: target.protocol,
      hostname: target.hostname,
      port: target.port || 443,
      path: '/',
      method: 'GET',
      rejectUnauthorized: false,
      agent: false
    }, (res) => {
      res.resume();
      const cert = res.socket.getPeerCertificate();
      const fingerprint = cert && cert.fingerprint256 ? normalizeFingerprint(cert.fingerprint256) : '';
      if (!fingerprint) {
        reject(new Error('UniFi controller did not present a certificate fingerprint'));
        return;
      }
      resolve(fingerprint);
    });
    req.on('error', reject);
    req.end();
  });
}

function normalizeMac(value) {
  if (typeof value !== 'string') return null;
  const compact = value.trim().toLowerCase().replace(/[^0-9a-f]/g, '');
  if (!/^[0-9a-f]{12}$/.test(compact)) return null;
  return compact.match(/.{2}/g).join(':');
}

function normalizeClientId(value) {
  if (value == null || String(value).trim() === '') return '';
  const id = String(value).trim();
  if (!/^[A-Za-z0-9._-]{1,80}$/.test(id)) return '';
  return id;
}

function normalizeConsoleUrl(raw) {
  if (raw == null || String(raw).trim() === '') return null;
  if (typeof raw !== 'string' || raw.length > 500) {
    throw new Error('Invalid UniFi console URL');
  }
  let parsed;
  try {
    parsed = new URL(raw.trim());
  } catch {
    throw new Error('Invalid UniFi console URL');
  }
  if (parsed.protocol !== 'https:') {
    throw new Error('UniFi console URL must use https');
  }
  if (parsed.username || parsed.password) {
    throw new Error('UniFi console URL must not include a password');
  }
  return parsed.origin;
}

function normalizeSiteId(raw) {
  if (raw == null || String(raw).trim() === '') return '';
  const id = String(raw).trim();
  if (!/^[A-Za-z0-9._-]{1,80}$/.test(id)) {
    throw new Error('Invalid UniFi site id');
  }
  return id;
}

function normalizeApiKey(raw) {
  if (raw == null) return undefined;
  const key = String(raw).trim();
  if (!key) return undefined;
  if (key.length < 8 || key.length > 512 || /[\r\n]/.test(key)) {
    throw new Error('Invalid UniFi API key');
  }
  return key;
}

function minutesUntil(isoDate) {
  const ms = new Date(isoDate).getTime() - Date.now();
  if (!Number.isFinite(ms)) return 480;
  return Math.min(1000000, Math.max(1, Math.ceil(ms / 60000)));
}

function listFromBody(body) {
  if (Array.isArray(body)) return body;
  if (body && Array.isArray(body.data)) return body.data;
  return [];
}

function httpsRequest({ origin, path, method, headers, body, tlsInsecure, tlsFingerprint }) {
  const target = new URL(origin + path);
  const tlsOptions = tlsRequestOptions({ tlsInsecure, tlsFingerprint });
  const pinned = tlsOptions.pinned || '';
  return new Promise((resolve, reject) => {
    let settled = false;
    const fail = (err) => {
      if (settled) return;
      settled = true;
      reject(err);
    };
    const req = https.request({
      protocol: target.protocol,
      hostname: target.hostname,
      port: target.port || 443,
      path: `${target.pathname}${target.search}`,
      method,
      headers,
      rejectUnauthorized: tlsOptions.rejectUnauthorized,
      // A fresh handshake keeps the pin check on this request, before its API key is written.
      agent: false
    }, (res) => {
      let text = '';
      res.on('data', chunk => { text += chunk; });
      res.on('end', () => {
        if (settled) return;
        settled = true;
        resolve({ status: res.statusCode, text });
      });
    });
    req.on('error', fail);
    const send = () => {
      if (settled) return;
      if (body) req.write(body);
      req.end();
    };
    if (!pinned) {
      send();
      return;
    }
    req.on('socket', (socket) => {
      const verifyPin = () => {
        const cert = socket.getPeerCertificate();
        if (!fingerprintsMatch(cert && cert.fingerprint256, pinned)) {
          req.destroy();
          fail(new Error('UniFi certificate fingerprint does not match the pinned value'));
          return;
        }
        send();
      };
      // The socket event can fire while the handshake is still running and the
      // peer certificate is empty. Check the pin only after secureConnect.
      if (socket.encrypted && socket.getPeerCertificate() && socket.getPeerCertificate().fingerprint256) {
        verifyPin();
      } else {
        socket.once('secureConnect', verifyPin);
      }
    });
  });
}

async function unifiRequest({ origin, apiKey, path, method, body, tlsInsecure, tlsFingerprint, fetchImpl }) {
  const headers = {
    'X-API-KEY': apiKey,
    Accept: 'application/json',
    ...(body ? { 'Content-Type': 'application/json' } : {})
  };
  const payload = body ? JSON.stringify(body) : undefined;
  const requestPath = `/proxy/network/integration${path}`;
  let status;
  let text;
  if (fetchImpl) {
    const response = await fetchImpl(`${origin}${requestPath}`, {
      method,
      headers,
      body: payload
    });
    status = response.status;
    text = await response.text();
  } else {
    const response = await httpsRequest({
      origin,
      path: requestPath,
      method,
      headers,
      body: payload,
      tlsInsecure,
      tlsFingerprint
    });
    status = response.status;
    text = response.text;
  }
  let parsed = null;
  if (text) {
    try {
      parsed = JSON.parse(text);
    } catch {
      parsed = null;
    }
  }
  if (status < 200 || status >= 300) {
    const message = parsed && parsed.message
      ? parsed.message
      : `UniFi request failed (${status})`;
    throw new Error(message);
  }
  return parsed;
}

async function resolveSiteId({ origin, apiKey, siteId, tlsInsecure, tlsFingerprint, fetchImpl }) {
  if (siteId) return siteId;
  const body = await unifiRequest({
    origin,
    apiKey,
    path: '/v1/sites?limit=25',
    method: 'GET',
    tlsInsecure,
    tlsFingerprint,
    fetchImpl
  });
  const sites = listFromBody(body);
  if (sites.length === 1 && sites[0] && sites[0].id) return String(sites[0].id);
  throw new Error('UniFi returned more than one site. Enter the site id in Admin Settings.');
}

async function readClientById({ origin, apiKey, siteId, clientId, tlsInsecure, tlsFingerprint, fetchImpl }) {
  const id = normalizeClientId(clientId);
  if (!id) return null;
  try {
    const client = await unifiRequest({
      origin,
      apiKey,
      path: `/v1/sites/${encodeURIComponent(siteId)}/clients/${encodeURIComponent(id)}`,
      method: 'GET',
      tlsInsecure,
      tlsFingerprint,
      fetchImpl
    });
    return client && client.id ? client : null;
  } catch {
    return null;
  }
}

async function findClientByMac({ origin, apiKey, siteId, clientMac, tlsInsecure, tlsFingerprint, fetchImpl }) {
  const candidates = [clientMac, clientMac.toUpperCase()];
  for (const macFilter of candidates) {
    const filter = encodeURIComponent(`macAddress.eq('${macFilter}')`);
    const clientsBody = await unifiRequest({
      origin,
      apiKey,
      path: `/v1/sites/${encodeURIComponent(siteId)}/clients?limit=25&filter=${filter}`,
      method: 'GET',
      tlsInsecure,
      tlsFingerprint,
      fetchImpl
    });
    const client = listFromBody(clientsBody).find(entry => normalizeMac(entry && entry.macAddress) === clientMac);
    if (client && client.id) return client;
  }
  return null;
}

async function findUnifiClient({ consoleUrl, apiKey, siteId, mac, clientId, tlsInsecure, tlsFingerprint, fetchImpl }) {
  const origin = normalizeConsoleUrl(consoleUrl);
  const clientMac = normalizeMac(mac);
  if (!origin || !apiKey || !clientMac) {
    throw new Error('UniFi console, API key, and client MAC are required');
  }
  const resolvedSiteId = await resolveSiteId({
    origin,
    apiKey,
    siteId: normalizeSiteId(siteId),
    tlsInsecure,
    tlsFingerprint,
    fetchImpl
  });
  const byId = await readClientById({
    origin,
    apiKey,
    siteId: resolvedSiteId,
    clientId,
    tlsInsecure,
    tlsFingerprint,
    fetchImpl
  });
  if (byId) {
    return { origin, clientMac, siteId: resolvedSiteId, client: byId };
  }
  const client = await findClientByMac({
    origin,
    apiKey,
    siteId: resolvedSiteId,
    clientMac,
    tlsInsecure,
    tlsFingerprint,
    fetchImpl
  });
  return { origin, clientMac, siteId: resolvedSiteId, client };
}

function clientAccess(client) {
  const authorized = Boolean(client && client.access && client.access.authorized);
  const expiresAt = client && client.access && client.access.authorization
    ? client.access.authorization.expiresAt || null
    : null;
  return {
    state: authorized ? 'authorized' : 'unauthorized',
    expiresAt
  };
}

async function describeUnifiGuest(options) {
  const found = await findUnifiClient(options);
  if (!found.client) return { state: 'not-seen', expiresAt: null, siteId: found.siteId };
  return {
    ...clientAccess(found.client),
    siteId: found.siteId,
    clientId: found.client.id,
    ipAddress: found.client.ipAddress || found.client.ip || ''
  };
}

async function authorizeUnifiGuest(options) {
  const found = await findUnifiClient(options);
  if (!found.client) throw new Error('This phone is not in the UniFi guest list yet');
  const timeLimitMinutes = minutesUntil(options.checkoutDate);
  await unifiRequest({
    origin: found.origin,
    apiKey: options.apiKey,
    path: `/v1/sites/${encodeURIComponent(found.siteId)}/clients/${encodeURIComponent(found.client.id)}/actions`,
    method: 'POST',
    body: {
      action: 'AUTHORIZE_GUEST_ACCESS',
      timeLimitMinutes
    },
    tlsInsecure: options.tlsInsecure,
    tlsFingerprint: options.tlsFingerprint,
    fetchImpl: options.fetchImpl
  });
  return { ok: true, timeLimitMinutes, siteId: found.siteId, clientId: found.client.id };
}

async function unauthorizeUnifiGuest(options) {
  const found = await findUnifiClient(options);
  const clientId = (found.client && found.client.id) || normalizeClientId(options.clientId);
  if (!clientId) {
    throw new Error('This phone is not in the UniFi guest list, so internet could not be turned off');
  }
  await unifiRequest({
    origin: found.origin,
    apiKey: options.apiKey,
    path: `/v1/sites/${encodeURIComponent(found.siteId)}/clients/${encodeURIComponent(clientId)}/actions`,
    method: 'POST',
    body: { action: 'UNAUTHORIZE_GUEST_ACCESS' },
    tlsInsecure: options.tlsInsecure,
    tlsFingerprint: options.tlsFingerprint,
    fetchImpl: options.fetchImpl
  });
  return { ok: true, state: 'unauthorized', siteId: found.siteId, clientId };
}

module.exports = {
  normalizeMac,
  normalizeClientId,
  normalizeConsoleUrl,
  normalizeSiteId,
  normalizeApiKey,
  normalizeFingerprint,
  readControllerFingerprint,
  fingerprintsMatch,
  minutesUntil,
  tlsRequestOptions,
  httpsRequest,
  authorizeUnifiGuest,
  unauthorizeUnifiGuest,
  describeUnifiGuest,
  findUnifiClient
};
