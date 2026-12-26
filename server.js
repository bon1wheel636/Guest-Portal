
// server.js - v1.5.0 security hardened
const { applyProcessUmask } = require('./security-helpers');
applyProcessUmask();

const express = require('express');
const multer = require('multer');
const path = require('path');
const fs = require('fs');
const crypto = require('crypto');
const cors = require('cors');
const basicAuth = require('basic-auth');
const bcrypt = require('bcrypt');
const rateLimit = require('express-rate-limit');
// archiver 8 is ESM and no longer exports a factory function. ZipArchive keeps
// the same directory()/finalize() API used for admin photo downloads.
const { ZipArchive } = require('archiver');
const QRCode = require('qrcode');
const {
  normalizeMac,
  normalizeClientId,
  normalizeConsoleUrl,
  normalizeSiteId,
  normalizeApiKey,
  authorizeUnifiGuest,
  unauthorizeUnifiGuest,
  describeUnifiGuest,
  normalizeFingerprint,
  readControllerFingerprint
} = require('./unifi-api');
const {
  BCRYPT_COST,
  JSON_BODY_LIMIT,
  UNIFI_CLIENT_COOKIE,
  UNIFI_CLIENT_TTL_MS,
  tightenSecretPermissions,
  listenHostFromConfig,
  trustProxySetting,
  trustedProxyStartupWarning,
  csvEscape,
  validateEventName,
  ensureSetupToken,
  readSetupToken,
  deleteSetupToken,
  tokensMatch,
  readOrCreateSecret,
  cookieSecretPath,
  signUnifiClientCookie,
  verifyUnifiClientCookie,
  securityHeaders,
  corsOriginAllowed,
  clientIpMatches
} = require('./security-helpers');
const { checkUrlReachability } = require('./url-check');
const {
  COOKIE_NAME: DASH_COOKIE_NAME,
  GUEST_HOME_PATH,
  EMBED_PATH,
  looksLikeDashboardTraffic,
  handleDashboardRequest,
  handleDashboardUpgrade
} = require('./dashboard-proxy');
const {
  publicBaseUrl: resolvePublicBaseUrl,
  browserHandoffPath,
  linkCodePath
} = require('./request-origin');
const app = express();

// Behind Nginx Proxy Manager (or similar) the Node listener is plain HTTP. Trust
// only the configured proxy address (default: loopback) so req.protocol and
// req.secure match the guest HTTPS URL when X-Forwarded-Proto is set. Unique-local
// addresses are not trusted automatically. Do not expose :3000 directly.

// ─── Constants & Data Loading ───────────────────────────────────────────────

const port = 3000;
const configDir = '/etc/guest-portal';
const configPath = '/etc/guest-portal/config.json';
const dbPath = '/etc/guest-portal/storage.json';
const sessionFile = '/etc/guest-portal/sessions.json';
const guestTokensFile = '/etc/guest-portal/guest-tokens.json';
const adminSessionsFile = '/etc/guest-portal/admin-sessions.json';
const loginFailuresFile = '/etc/guest-portal/login-failures.json';
const GUEST_TOKEN_COOKIE = 'guestToken';
const ADMIN_PASSWORD_MIN = 12;
const MAX_GUEST_UPLOAD_SIZE_BYTES = 50 * 1024 * 1024;
const MAX_GUEST_UPLOAD_FILES = 10;
const MAX_GUEST_NOTE_LENGTH = 5000;
// Temporary per-stay folder for multipart uploads. eventName may appear after
// file parts in the stream, so destination cannot rely on req.body yet.
const INCOMING_UPLOAD_DIR = '.incoming';

// H2: Use JSON.parse(fs.readFileSync()) instead of require() to avoid module caching
tightenSecretPermissions(configDir);
const config = fs.existsSync(configPath) ? JSON.parse(fs.readFileSync(configPath, 'utf8')) : {};
const trustedProxyWarning = trustedProxyStartupWarning(config);
if (trustedProxyWarning) console.error(trustedProxyWarning);
try {
  app.set('trust proxy', trustProxySetting(config));
} catch (err) {
  console.error(`WARNING: trustedProxy could not be applied (${err.message}). Ignoring it and trusting loopback only.`);
  app.set('trust proxy', 'loopback');
}
const cookieSecret = readOrCreateSecret(cookieSecretPath(configDir));
if (!config.adminHash || config.adminHash === '<bcrypt_hash_placeholder>') {
  ensureSetupToken(configDir);
  console.log(`Admin setup token is in ${configDir}/setup-token (mode 0600).`);
}
let persistTlsUpgradeDefault = false;
if (config.unifiConsoleUrl && config.unifiTlsInsecure === undefined) {
  // Keep existing self-signed consoles working after upgrade.
  config.unifiTlsInsecure = true;
  persistTlsUpgradeDefault = true;
}
if (config.unifiTlsInsecure === true) {
  console.warn('WARNING: UniFi TLS certificate verification is disabled (unifiTlsInsecure=true).');
}
if (unifiTlsWouldSendKeyUnverified()) {
  console.warn('WARNING: UniFi API key would be sent over unverified TLS with no certificate pin. Capture and save the controller SHA-256 fingerprint in Admin Settings, or run the documented pin capture, before relying on this connection.');
}
const guestData = fs.existsSync(dbPath) ? JSON.parse(fs.readFileSync(dbPath, 'utf8')) : { rooms: [], guests: [], events: [], guestTypes: [], guestNotes: [] };
let sessionCodes = fs.existsSync(sessionFile) ? JSON.parse(fs.readFileSync(sessionFile, 'utf8')) : {};
let guestTokens = fs.existsSync(guestTokensFile) ? JSON.parse(fs.readFileSync(guestTokensFile, 'utf8')) : {};
let adminSessions = fs.existsSync(adminSessionsFile) ? JSON.parse(fs.readFileSync(adminSessionsFile, 'utf8')) : {};
const packageJsonPath = path.join(__dirname, 'package.json');
const packageInfo = fs.existsSync(packageJsonPath) ? JSON.parse(fs.readFileSync(packageJsonPath, 'utf8')) : {};

const DEFAULT_GUEST_TYPES = [
  {
    id: 'type_overnight',
    name: 'Overnight Guest',
    description: 'Staying one or more nights',
    visitMode: 'overnight',
    defaultStayDays: 7,
    requiresRoom: true,
    requiresEvent: false,
    enabled: true,
    permissions: {
      uploadPhotos: true,
      deleteOwnPhotos: true,
      viewPhotoGallery: true,
      smartHomeControls: false,
      linkDevice: true,
      extendStay: false,
      selectStayLength: true,
      selectEventAtRegistration: false,
      tagPhotosToEvent: true,
      createEventNames: true,
      viewWelcomeHub: true,
      signOut: true,
      leaveGuestNote: true
    }
  },
  {
    id: 'type_day_personal',
    name: 'Day Visitor — Personal',
    description: 'Friends and family visiting for the day',
    visitMode: 'day',
    defaultDayVisitHours: 8,
    requiresRoom: false,
    requiresEvent: true,
    enabled: true,
    permissions: {
      uploadPhotos: true,
      deleteOwnPhotos: true,
      viewPhotoGallery: true,
      smartHomeControls: false,
      linkDevice: true,
      extendStay: false,
      selectStayLength: false,
      selectEventAtRegistration: true,
      tagPhotosToEvent: true,
      createEventNames: true,
      viewWelcomeHub: true,
      signOut: true,
      leaveGuestNote: true
    }
  },
  {
    id: 'type_day_business',
    name: 'Day Visitor — Business',
    description: 'Sales, service, or business appointments',
    visitMode: 'day',
    defaultDayVisitHours: 4,
    requiresRoom: false,
    requiresEvent: false,
    enabled: true,
    permissions: {
      uploadPhotos: false,
      deleteOwnPhotos: false,
      viewPhotoGallery: false,
      smartHomeControls: false,
      linkDevice: false,
      extendStay: false,
      selectStayLength: false,
      selectEventAtRegistration: false,
      tagPhotosToEvent: false,
      createEventNames: false,
      viewWelcomeHub: true,
      signOut: true,
      leaveGuestNote: true
    }
  }
];

const PERMISSION_KEYS = [
  'uploadPhotos',
  'deleteOwnPhotos',
  'viewPhotoGallery',
  'smartHomeControls',
  'linkDevice',
  'extendStay',
  'selectStayLength',
  'selectEventAtRegistration',
  'tagPhotosToEvent',
  'createEventNames',
  'viewWelcomeHub',
  'signOut',
  'leaveGuestNote'
];

const RESTRICTED_FALLBACK_PERMISSIONS = {
  uploadPhotos: false,
  deleteOwnPhotos: false,
  viewPhotoGallery: false,
  smartHomeControls: false,
  linkDevice: false,
  extendStay: false,
  selectStayLength: false,
  selectEventAtRegistration: false,
  tagPhotosToEvent: false,
  createEventNames: false,
  viewWelcomeHub: true,
  signOut: true,
  leaveGuestNote: false
};

function ensureStorageDefaults() {
  let changed = false;
  if (!Array.isArray(guestData.events)) {
    guestData.events = [];
    changed = true;
  }
  if (!Array.isArray(guestData.guestNotes)) {
    guestData.guestNotes = [];
    changed = true;
  }
  if (!Array.isArray(guestData.guestTypes) || guestData.guestTypes.length === 0) {
    guestData.guestTypes = JSON.parse(JSON.stringify(DEFAULT_GUEST_TYPES));
    changed = true;
  } else {
    guestData.guestTypes.forEach(type => {
      if (type.permissions && !Object.prototype.hasOwnProperty.call(type.permissions, 'leaveGuestNote')) {
        type.permissions.leaveGuestNote = true;
        changed = true;
      }
      if (!Object.prototype.hasOwnProperty.call(type, 'requiresEvent')) {
        // Preserve previous behavior: selectEventAtRegistration also required an event.
        type.requiresEvent = Boolean(type.permissions && type.permissions.selectEventAtRegistration);
        changed = true;
      }
    });
  }
  if (changed) {
    saveGuestData();
  }
}

// ─── Utility Functions ──────────────────────────────────────────────────────

function getUploadsDir() {
  return config.uploadDir || path.join(__dirname, 'uploads');
}

// Reject prefix false-positives like /uploads_evil matching /uploads
function isResolvedPathInside(parentDir, candidatePath) {
  const resolvedParent = path.resolve(parentDir);
  const resolvedCandidate = path.resolve(candidatePath);
  return (
    resolvedCandidate === resolvedParent ||
    resolvedCandidate.startsWith(resolvedParent + path.sep)
  );
}

// Admin download/delete: folder param must be a single stay-folder name under uploads.
// Reject path separators, .. segments, the uploads root itself, and prefix siblings.
function resolveAdminUploadFolderPath(uploadsDir, folderName) {
  if (typeof folderName !== 'string' || !folderName || folderName === '.' || folderName === '..') {
    return null;
  }
  if (
    folderName.includes('\0') ||
    folderName.includes('/') ||
    folderName.includes('\\') ||
    folderName.includes('..') ||
    path.basename(folderName) !== folderName
  ) {
    return null;
  }

  const resolvedUploads = path.resolve(uploadsDir);
  const folderPath = path.resolve(path.join(uploadsDir, folderName));
  if (folderPath === resolvedUploads) {
    return null;
  }
  if (!folderPath.startsWith(resolvedUploads + path.sep)) {
    return null;
  }
  return folderPath;
}

function sanitizeFilename(filename) {
  return filename
    .replace(/[/\\]/g, '_')
    .replace(/\.\./g, '_')
    .replace(/\0/g, '')
    .replace(/[<>:"|?*]/g, '_')
    .substring(0, 255);
}

function sanitizeName(name) {
  return name
    .replace(/[^\w\s-]/g, '')
    .replace(/\s+/g, '-')
    .substring(0, 100);
}

function getExpirationMinutes() {
  return config.sessionExpirationMinutes || 10;
}

function formatExpirationLabel(minutes) {
  const value = Number(minutes);
  if (!Number.isFinite(value) || value <= 0) return '10 minutes';
  return value === 1 ? '1 minute' : `${value} minutes`;
}

function getLinkCodeExpirationMs() {
  return getExpirationMinutes() * 60 * 1000;
}

// L5: Async file writes to avoid blocking the event loop.
const { createSerializedJsonSaver } = require('./serialized-json-saver');

const saveConfig = createSerializedJsonSaver(configPath, 'config', () => config);
if (persistTlsUpgradeDefault) {
  saveConfig();
}
const saveAdminSessions = createSerializedJsonSaver(adminSessionsFile, 'admin-sessions', () => adminSessions);
const saveSessions = createSerializedJsonSaver(sessionFile, 'sessions', () => sessionCodes);
const saveGuestTokens = createSerializedJsonSaver(guestTokensFile, 'guest tokens', () => guestTokens);
const saveGuestData = createSerializedJsonSaver(dbPath, 'guest data', () => guestData);

async function flushPersistentState() {
  await Promise.all([
    saveConfig.flush(),
    saveAdminSessions.flush(),
    saveSessions.flush(),
    saveGuestTokens.flush(),
    saveGuestData.flush()
  ]);
}

// After savers exist: const bindings are not hoisted like the old function decls.
ensureStorageDefaults();

// C2: Use crypto.randomBytes instead of Math.random for secure token generation
function generateCode() {
  // 8 bytes = 16 hex characters. Still short enough to type, large enough to resist guessing.
  return crypto.randomBytes(8).toString('hex').toUpperCase();
}

function createDeviceLink(token, guest) {
  const linkCode = generateCode();
  sessionCodes[linkCode] = {
    type: 'device-link',
    guestToken: token,
    guestId: guest.id,
    expires: Date.now() + getLinkCodeExpirationMs()
  };
  saveSessions();
  return linkCode;
}

function createBrowserHandoff(token, guest) {
  const code = crypto.randomBytes(16).toString('hex').toUpperCase();
  sessionCodes[code] = {
    type: 'device-link',
    guestToken: token,
    guestId: guest.id,
    expires: Date.now() + getLinkCodeExpirationMs()
  };
  saveSessions();
  return code;
}

function browserHandoffUrl(req, code) {
  const relative = browserHandoffPath(code);
  const base = publicBaseUrl(req);
  return base ? `${base}${relative}` : relative;
}

function sessionCodeKey(code) {
  if (!code || typeof code !== 'string') return null;
  const trimmed = code.trim();
  if (!trimmed) return null;
  if (Object.prototype.hasOwnProperty.call(sessionCodes, trimmed)) return trimmed;
  const upper = trimmed.toUpperCase();
  if (upper !== trimmed && Object.prototype.hasOwnProperty.call(sessionCodes, upper)) return upper;
  return null;
}

function sessionCodeEntry(code) {
  const key = sessionCodeKey(code);
  return key ? sessionCodes[key] : null;
}

function findActiveTokenByUnifiMac(mac) {
  const clientMac = normalizeMac(mac);
  if (!clientMac) return null;
  const now = new Date();
  const matches = Object.entries(guestTokens)
    .filter(([, guest]) => (
      guest
      && normalizeMac(guest.unifiClientMac) === clientMac
      && new Date(guest.checkoutDate) >= now
    ))
    .sort((a, b) => String(b[1].createdAt || '').localeCompare(String(a[1].createdAt || '')));
  return matches[0] || null;
}

async function claimGuestVisit(req, token, guest) {
  if (!Array.isArray(guest.devices)) {
    guest.devices = [];
  }
  const userAgent = req.get('User-Agent') || 'Unknown';
  const returningDevice = isReturningDevice(guest, userAgent);
  if (!returningDevice) {
    guest.devices.push({
      addedAt: new Date().toISOString(),
      userAgent
    });
    saveGuestTokens();
  }
  let internet = { skipped: true };
  try {
    internet = await authorizeStoredUnifiClient(guest);
  } catch (err) {
    console.error('UniFi authorize failed:', err.message);
    internet = { ok: false, error: 'Internet access could not be turned on' };
  }
  return {
    token,
    returningDevice,
    guest: formatGuestResponse(guest),
    internet
  };
}

function rememberUnifiClient(guest, result) {
  const clientId = normalizeClientId(result && result.clientId);
  const siteId = result && result.siteId ? String(result.siteId) : '';
  let changed = false;
  if (clientId && guest.unifiClientId !== clientId) {
    guest.unifiClientId = clientId;
    changed = true;
  }
  if (siteId && guest.unifiSiteId !== siteId) {
    guest.unifiSiteId = siteId;
    changed = true;
  }
  if (changed) saveGuestTokens();
}

async function authorizeStoredUnifiClient(guest) {
  if (!guest || !guest.unifiClientMac) return { skipped: true };
  const connection = unifiConnection();
  if (!connection) {
    return { skipped: true, reason: 'not-configured' };
  }
  const result = await authorizeUnifiGuest({
    ...connection,
    siteId: guest.unifiSiteId || connection.siteId,
    clientId: guest.unifiClientId || '',
    mac: guest.unifiClientMac,
    checkoutDate: guest.checkoutDate
  });
  rememberUnifiClient(guest, result);
  return { ok: true, minutes: result.timeLimitMinutes };
}

function unifiTlsInsecureEnabled() {
  if (config.unifiTlsInsecure === true) return true;
  if (config.unifiTlsInsecure === false) return false;
  // Upgrade path: older configs never stored the flag. Keep skip-verify so a
  // self-signed console still works until the host opts into verification.
  return Boolean(config.unifiConsoleUrl);
}

function unifiTlsWouldSendKeyUnverified() {
  return Boolean(config.unifiConsoleUrl && config.unifiApiKey && unifiTlsInsecureEnabled() && !config.unifiTlsFingerprint);
}

function unifiConnection() {
  if (!config.unifiConsoleUrl || !config.unifiApiKey) return null;
  const tlsInsecure = unifiTlsInsecureEnabled();
  return {
    consoleUrl: config.unifiConsoleUrl,
    apiKey: config.unifiApiKey,
    siteId: config.unifiSiteId || '',
    tlsInsecure,
    tlsFingerprint: config.unifiTlsFingerprint || ''
  };
}

function mustVerifyUnifiClient() {
  // A configured UniFi console always requires a controller-verified client.
  // The explicit flag covers production installs that have not saved UniFi yet.
  if (unifiConnection()) return true;
  return config.requireVerifiedUnifiClient === true;
}

function readUnifiClientCookie(req) {
  return verifyUnifiClientCookie(cookieSecret, readCookieSafe(req, UNIFI_CLIENT_COOKIE));
}

function readCookieSafe(req, name) {
  const header = (req.get && req.get('Cookie')) || req.headers.cookie || '';
  for (const part of header.split(';')) {
    const separator = part.indexOf('=');
    if (separator === -1) continue;
    if (part.slice(0, separator).trim() === name) {
      return decodeURIComponent(part.slice(separator + 1).trim());
    }
  }
  return '';
}

function setUnifiClientCookie(res, req, mac) {
  const expiresAt = Date.now() + UNIFI_CLIENT_TTL_MS;
  const value = signUnifiClientCookie(cookieSecret, mac, expiresAt);
  const parts = [
    `${UNIFI_CLIENT_COOKIE}=${encodeURIComponent(value)}`,
    'HttpOnly',
    'SameSite=Lax',
    'Path=/',
    `Max-Age=${Math.floor(UNIFI_CLIENT_TTL_MS / 1000)}`
  ];
  if (req.secure) parts.push('Secure');
  res.setHeader('Set-Cookie', parts.join('; '));
}

function unifiAllowNatClientIp() {
  // NAT fallback is off unless the admin explicitly opts in.
  return config.unifiAllowNatClientIp === true;
}

async function verifyControllerClient(mac, req) {
  const clientMac = normalizeMac(mac);
  if (!clientMac) {
    return { ok: false, status: 400, message: 'A verified guest Wi-Fi client is required.' };
  }
  const connection = unifiConnection();
  if (!connection) {
    return {
      ok: false,
      status: 503,
      message: 'Guest Wi-Fi verification is unavailable. Ask your host to check the UniFi connection.'
    };
  }
  try {
    const result = await describeUnifiGuest({
      ...connection,
      mac: clientMac
    });
    if (!result || result.state === 'not-seen') {
      return {
        ok: false,
        status: 403,
        message: 'This phone is not on the guest network right now. Reconnect to guest Wi-Fi and try again.'
      };
    }
    // Fail closed unless this request's IP is the address the controller
    // currently lists for that MAC. A guessed MAC must not mint a cookie.
    if (!unifiAllowNatClientIp() && !clientIpMatches(clientAddress(req), result.ipAddress)) {
      return {
        ok: false,
        status: 403,
        message: 'This phone is not on the guest network right now. Reconnect to guest Wi-Fi and try again.'
      };
    }
    return { ok: true, mac: clientMac, result };
  } catch (err) {
    console.error('UniFi client verification failed:', err.message);
    return {
      ok: false,
      status: 503,
      message: 'Guest Wi-Fi verification is unavailable. Ask your host to check the UniFi connection.'
    };
  }
}

async function resolveVerifiedClientMac(req, bodyMac) {
  const cookie = readUnifiClientCookie(req);
  const claimed = normalizeMac(bodyMac);
  // Never trust a JSON MAC by itself. Prefer the signed landing cookie, then
  // confirm the controller currently lists that client.
  const mac = cookie ? cookie.mac : null;
  if (claimed && mac && claimed !== mac) {
    return { ok: false, status: 403, message: 'This phone could not be verified on the guest network.' };
  }
  if (!mac) {
    if (claimed || mustVerifyUnifiClient()) {
      return {
        ok: false,
        status: 403,
        message: 'Connect through the guest Wi-Fi portal so this phone can be verified.'
      };
    }
    return { ok: true, mac: null };
  }
  return verifyControllerClient(mac, req);
}

async function unauthorizeStoredUnifiClient(guest) {
  if (!guest || !guest.unifiClientMac) return { skipped: true, reason: 'not-linked' };
  const connection = unifiConnection();
  if (!connection) return { skipped: true, reason: 'not-configured' };
  const result = await unauthorizeUnifiGuest({
    ...connection,
    siteId: guest.unifiSiteId || connection.siteId,
    clientId: guest.unifiClientId || '',
    mac: guest.unifiClientMac
  });
  rememberUnifiClient(guest, result);
  return { ok: true, state: result.state };
}

async function describeStoredUnifiClient(guest) {
  if (!guest || !guest.unifiClientMac) return { linked: false, state: 'not-linked' };
  const connection = unifiConnection();
  if (!connection) return { linked: true, state: 'not-configured' };
  try {
    const result = await describeUnifiGuest({
      ...connection,
      siteId: guest.unifiSiteId || connection.siteId,
      clientId: guest.unifiClientId || '',
      mac: guest.unifiClientMac
    });
    rememberUnifiClient(guest, result);
    return { linked: true, state: result.state, expiresAt: result.expiresAt };
  } catch (err) {
    console.error('UniFi status failed:', err.message);
    return { linked: true, state: 'unknown' };
  }
}

function generateToken() {
  return crypto.randomBytes(32).toString('hex');
}

function getGuestSession(token) {
  if (!token || !guestTokens[token]) {
    return { status: 401, message: 'Valid guest session required' };
  }

  const guest = guestTokens[token];
  if (new Date(guest.checkoutDate) < new Date()) {
    return { status: 410, message: 'Guest session expired' };
  }

  return { guest };
}

function validateGuestName(name) {
  if (!name || typeof name !== 'string') {
    return 'Invalid name';
  }
  if (/[^\w\s]/.test(name)) {
    return 'Invalid name';
  }
  return null;
}

function validateGuestRoom(room) {
  if (!room || typeof room !== 'string') {
    return 'Invalid room';
  }
  if (/[^\w\s]/.test(room)) {
    return 'Invalid room';
  }
  return null;
}

function validateGuestNameAndRoom(name, room) {
  const nameError = validateGuestName(name);
  if (nameError) return nameError;
  const roomError = validateGuestRoom(room);
  if (roomError) return roomError;
  return null;
}

function validateGuestNoteText(text) {
  if (typeof text !== 'string') {
    return { error: 'Note text is required', status: 400 };
  }
  const trimmed = text.trim();
  if (!trimmed) {
    return { error: 'Note text cannot be empty', status: 400 };
  }
  if (trimmed.length > MAX_GUEST_NOTE_LENGTH) {
    return { error: `Note text must be ${MAX_GUEST_NOTE_LENGTH} characters or fewer`, status: 400 };
  }
  return { text: trimmed };
}

function formatGuestNoteForResponse(note) {
  return {
    id: note.id,
    guestId: note.guestId,
    guestName: note.guestName,
    room: note.room || '',
    guestTypeId: note.guestTypeId || '',
    eventName: note.eventName || '',
    text: note.text,
    createdAt: note.createdAt,
    updatedAt: note.updatedAt
  };
}

function getGuestNoteByGuestId(guestId) {
  return (guestData.guestNotes || []).find(note => note.guestId === guestId) || null;
}

function getGuestNoteById(id) {
  return (guestData.guestNotes || []).find(note => note.id === id) || null;
}

function upsertGuestNote(guest, text) {
  if (!Array.isArray(guestData.guestNotes)) {
    guestData.guestNotes = [];
  }
  const now = new Date().toISOString();
  const existing = getGuestNoteByGuestId(guest.id);
  if (existing) {
    existing.text = text;
    existing.updatedAt = now;
    existing.guestName = guest.name || existing.guestName;
    existing.room = guest.room || '';
    existing.guestTypeId = guest.guestTypeId || existing.guestTypeId || '';
    existing.eventName = guest.eventName || '';
    saveGuestData();
    return existing;
  }

  const note = {
    id: `note_${Date.now()}_${crypto.randomBytes(4).toString('hex')}`,
    guestId: guest.id,
    guestName: guest.name || '',
    room: guest.room || '',
    guestTypeId: guest.guestTypeId || '',
    eventName: guest.eventName || '',
    text,
    createdAt: now,
    updatedAt: now
  };
  guestData.guestNotes.push(note);
  saveGuestData();
  return note;
}

function deleteGuestNoteByGuestId(guestId) {
  const notes = guestData.guestNotes || [];
  const index = notes.findIndex(note => note.guestId === guestId);
  if (index < 0) {
    return false;
  }
  notes.splice(index, 1);
  saveGuestData();
  return true;
}

function deleteGuestNoteById(id) {
  const notes = guestData.guestNotes || [];
  const index = notes.findIndex(note => note.id === id);
  if (index < 0) {
    return false;
  }
  notes.splice(index, 1);
  saveGuestData();
  return true;
}

function getGuestTypeById(id) {
  return (guestData.guestTypes || []).find(type => type.id === id) || null;
}

function getLegacyGuestType() {
  return getGuestTypeById('type_overnight') || DEFAULT_GUEST_TYPES[0];
}

function isGuestTypeMissing(guest) {
  if (!guest || !guest.guestTypeId) {
    return false;
  }
  const type = getGuestTypeById(guest.guestTypeId);
  return !type || !type.enabled;
}

function writePermissionsSnapshot(guest, guestType) {
  guest.permissionsSnapshot = normalizeGuestTypePermissions(
    guestType.permissions,
    guestType.visitMode
  );
}

function resolveGuestType(guest) {
  if (!guest) return getLegacyGuestType();
  if (!guest.guestTypeId) return getLegacyGuestType();

  const type = getGuestTypeById(guest.guestTypeId);
  if (type && type.enabled) {
    return type;
  }

  return {
    id: guest.guestTypeId,
    name: 'Unknown (restricted)',
    description: '',
    visitMode: guest.visitMode || 'overnight',
    requiresRoom: false,
    requiresEvent: false,
    enabled: false,
    permissions: getGuestPermissions(guest)
  };
}

function getGuestPermissions(guest) {
  if (!guest) {
    return { ...RESTRICTED_FALLBACK_PERMISSIONS };
  }
  if (!guest.guestTypeId) {
    return { ...getLegacyGuestType().permissions };
  }

  const type = getGuestTypeById(guest.guestTypeId);
  if (type && type.enabled) {
    return { ...type.permissions };
  }

  // Type missing or disabled: always restricted. Do not re-apply
  // permissionsSnapshot — that freezes registration-time grants and would
  // restore upload/Smart Home after an admin lockdown or type disable.
  // Snapshot is still written on registration/type change for audit/future use.
  return { ...RESTRICTED_FALLBACK_PERMISSIONS };
}

function getEnabledGuestTypeById(id) {
  const type = getGuestTypeById(id);
  if (!type || !type.enabled) return null;
  return type;
}

function normalizeGuestTypePermissions(permissions = {}, visitMode = 'overnight') {
  const normalized = {};
  PERMISSION_KEYS.forEach(key => {
    normalized[key] = Boolean(permissions[key]);
  });
  if (visitMode === 'day') {
    normalized.selectStayLength = false;
    normalized.extendStay = false;
  }
  return normalized;
}

function sanitizeGuestTypeInput(body, existing = null) {
  const visitMode = body.visitMode === 'day' ? 'day' : 'overnight';
  const type = {
    id: existing ? existing.id : (typeof body.id === 'string' && body.id.trim() ? body.id.trim() : `type_${Date.now()}_${crypto.randomBytes(3).toString('hex')}`),
    name: typeof body.name === 'string' ? body.name.trim().substring(0, 100) : '',
    description: typeof body.description === 'string' ? body.description.trim().substring(0, 500) : '',
    visitMode,
    requiresRoom: Boolean(body.requiresRoom),
    requiresEvent: Object.prototype.hasOwnProperty.call(body, 'requiresEvent')
      ? Boolean(body.requiresEvent)
      : Boolean(existing && existing.requiresEvent),
    enabled: body.enabled !== false,
    permissions: normalizeGuestTypePermissions(body.permissions || {}, visitMode)
  };

  if (!type.name) {
    return { error: 'Guest type name is required' };
  }

  if (visitMode === 'overnight') {
    type.defaultStayDays = Math.min(Math.max(parseInt(body.defaultStayDays, 10) || 7, 1), 30);
  } else {
    type.defaultDayVisitHours = Math.min(Math.max(parseInt(body.defaultDayVisitHours, 10) || 8, 1), 24);
  }

  return { type };
}

function formatGuestTypeForPublic(type) {
  return {
    id: type.id,
    name: type.name,
    description: type.description || '',
    visitMode: type.visitMode,
    defaultStayDays: type.defaultStayDays,
    defaultDayVisitHours: type.defaultDayVisitHours,
    requiresRoom: Boolean(type.requiresRoom),
    requiresEvent: Boolean(type.requiresEvent),
    permissions: {
      selectStayLength: Boolean(type.permissions.selectStayLength),
      selectEventAtRegistration: Boolean(type.permissions.selectEventAtRegistration),
      tagPhotosToEvent: Boolean(type.permissions.tagPhotosToEvent),
      createEventNames: Boolean(type.permissions.createEventNames)
    }
  };
}

function formatGuestResponse(guest) {
  const guestType = resolveGuestType(guest);
  const permissions = getGuestPermissions(guest);
  const missingType = isGuestTypeMissing(guest);
  return {
    id: guest.id,
    name: guest.name,
    room: guest.room || '',
    dashboardUrl: permissions.smartHomeControls && dashboardUrlForGuest(guest) ? GUEST_HOME_PATH : null,
    checkoutDate: guest.checkoutDate,
    guestTypeId: guest.guestTypeId || guestType.id,
    guestTypeName: missingType ? 'Unknown (restricted)' : guestType.name,
    visitMode: guest.visitMode || guestType.visitMode,
    eventName: guest.eventName || null,
    permissions
  };
}

function sanitizeEventSlug(name) {
  const slug = sanitizeName(name || 'General');
  const normalized = slug || 'General';
  // Fold case so general / GENERAL / general!!! all resolve to the shared
  // untagged folder — required on case-insensitive NAS (SMB) mounts.
  if (normalized.toLowerCase() === 'general') {
    return 'General';
  }
  return normalized;
}

// "General" is the shared untagged upload folder, not a real event-owned
// directory. Names that sanitize to it (*** / ... / General!!! / general)
// must never create/merge/rename as if they owned that folder.
function isReservedEventSlug(slug) {
  return !slug || String(slug).toLowerCase() === 'general';
}

function resolveEventNameFromSlug(eventSlug) {
  const slug = sanitizeEventSlug(eventSlug);
  if (slug === 'General') {
    return 'General';
  }
  const match = (guestData.events || []).find(event => sanitizeEventSlug(event.name) === slug);
  return match ? match.name : slug.replace(/-/g, ' ');
}

function findEventByName(name) {
  const trimmed = (name || '').trim();
  if (!trimmed) return null;
  return (guestData.events || []).find(event => event.name.toLowerCase() === trimmed.toLowerCase()) || null;
}

function findEventById(id) {
  return (guestData.events || []).find(event => event.id === id) || null;
}

function findEventBySlug(slug, excludeId = null) {
  const normalized = sanitizeEventSlug(slug);
  if (isReservedEventSlug(normalized)) {
    return null;
  }
  const normalizedKey = normalized.toLowerCase();
  return (guestData.events || []).find(event => {
    if (excludeId && event.id === excludeId) {
      return false;
    }
    // Case-insensitive: Foo and foo share one directory on SMB/NAS mounts.
    return sanitizeEventSlug(event.name).toLowerCase() === normalizedKey;
  }) || null;
}

function createEventRecord(name, createdBy = 'admin') {
  const charsetError = validateEventName(name);
  if (charsetError) {
    return { error: charsetError };
  }
  const trimmed = (name || '').trim().substring(0, 100);
  if (isReservedEventSlug(sanitizeEventSlug(trimmed))) {
    return { error: 'Event name must include letters or numbers (cannot reserve the General upload folder)' };
  }
  if (findEventByName(trimmed)) {
    return { error: 'Event already exists' };
  }
  // Folder names are slug-based; colliding names like "Hello World" and
  // "Hello-World" would share one directory and corrupt merges/renames.
  const slugConflict = findEventBySlug(trimmed);
  if (slugConflict) {
    return { error: `Event folder name conflicts with existing event "${slugConflict.name}"` };
  }

  const event = {
    id: `event_${Date.now()}_${crypto.randomBytes(4).toString('hex')}`,
    name: trimmed,
    createdAt: new Date().toISOString(),
    createdBy: createdBy || 'admin'
  };
  guestData.events.push(event);
  saveGuestData();
  return { event };
}

function forEachStayUploadFolder(callback) {
  const uploadsDir = getUploadsDir();
  if (!fs.existsSync(uploadsDir)) {
    return;
  }

  fs.readdirSync(uploadsDir, { withFileTypes: true })
    .filter(entry => entry.isDirectory() && entry.name !== 'backgrounds')
    .forEach(entry => callback(path.join(uploadsDir, entry.name)));
}

function countEventFilesOnDisk(eventSlug) {
  let count = 0;
  forEachStayUploadFolder(stayPath => {
    const eventDir = path.join(stayPath, eventSlug);
    if (!fs.existsSync(eventDir) || !fs.statSync(eventDir).isDirectory()) {
      return;
    }
    fs.readdirSync(eventDir, { withFileTypes: true }).forEach(entry => {
      if (entry.isFile()) {
        count += 1;
      }
    });
  });
  return count;
}

function uniqueMergedFilename(targetDir, filename) {
  const ext = path.extname(filename);
  const base = path.basename(filename, ext);
  let candidate = filename;
  while (fs.existsSync(path.join(targetDir, candidate))) {
    candidate = `${base}-merged-${crypto.randomBytes(3).toString('hex')}${ext}`;
  }
  return candidate;
}

function sameDirectoryOnDisk(pathA, pathB) {
  try {
    if (!fs.existsSync(pathA) || !fs.existsSync(pathB)) {
      return false;
    }
    const statA = fs.statSync(pathA);
    const statB = fs.statSync(pathB);
    return statA.isDirectory() && statB.isDirectory() && statA.dev === statB.dev && statA.ino === statB.ino;
  } catch {
    return false;
  }
}

function renameEventFoldersOnDisk(oldSlug, newSlug) {
  if (!oldSlug || !newSlug || oldSlug === newSlug) {
    return;
  }

  // Case-only slug changes ("Birthday-Party" → "birthday-party"): on
  // case-insensitive NAS/SMB volumes these paths are the same directory.
  // Falling through to the merge branch makes uniqueMergedFilename treat every
  // file as a conflict with itself and rename all photos to *-merged-*.
  const caseOnlySlugChange = oldSlug.toLowerCase() === newSlug.toLowerCase();

  forEachStayUploadFolder(stayPath => {
    const resolvedStay = path.resolve(stayPath);
    const oldPath = path.resolve(path.join(stayPath, oldSlug));
    const newPath = path.resolve(path.join(stayPath, newSlug));
    if (
      !(oldPath === resolvedStay || oldPath.startsWith(resolvedStay + path.sep)) ||
      !(newPath === resolvedStay || newPath.startsWith(resolvedStay + path.sep))
    ) {
      return;
    }
    if (!fs.existsSync(oldPath) || !fs.statSync(oldPath).isDirectory()) {
      return;
    }

    if (caseOnlySlugChange || sameDirectoryOnDisk(oldPath, newPath)) {
      // Update dentry casing when the FS supports it; never merge-into-self.
      if (oldPath !== newPath) {
        try {
          fs.renameSync(oldPath, newPath);
        } catch (err) {
          console.error('Failed case-only event folder rename (metadata still updated):', err);
        }
      }
      return;
    }

    if (fs.existsSync(newPath)) {
      fs.readdirSync(oldPath, { withFileTypes: true }).forEach(entry => {
        if (!entry.isFile()) {
          return;
        }
        const source = path.join(oldPath, entry.name);
        const targetName = uniqueMergedFilename(newPath, entry.name);
        fs.renameSync(source, path.join(newPath, targetName));
      });
      // Only remove the source folder after every file was moved. Never delete
      // conflicting photos in place (previous recursive rmdir lost them).
      if (fs.readdirSync(oldPath).length === 0) {
        fs.rmdirSync(oldPath);
      }
      return;
    }
    fs.renameSync(oldPath, newPath);
  });
}

function mergeEventFoldersOnDisk(sourceSlug, targetSlug) {
  if (!sourceSlug || !targetSlug || sourceSlug === targetSlug) {
    return;
  }
  renameEventFoldersOnDisk(sourceSlug, targetSlug);
}

function getOrCreateEvent(eventName, createdBy, guestType) {
  if (validateEventName(eventName)) return null;
  const trimmed = (eventName || '').trim().substring(0, 100);
  if (!trimmed) return null;

  const existing = findEventByName(trimmed);
  if (existing) return existing;

  // Punctuation-only / "General" names map to the shared untagged folder.
  // Never create an event record that pretends to own it.
  if (isReservedEventSlug(sanitizeEventSlug(trimmed))) {
    return null;
  }

  // Reuse the event that already owns this on-disk folder slug.
  const slugMatch = findEventBySlug(trimmed);
  if (slugMatch) return slugMatch;

  if (!guestType.permissions.createEventNames) {
    return null;
  }

  const event = {
    id: `event_${Date.now()}_${crypto.randomBytes(4).toString('hex')}`,
    name: trimmed,
    createdAt: new Date().toISOString(),
    createdBy: createdBy || 'guest'
  };
  guestData.events.push(event);
  saveGuestData();
  return event;
}

function formatEventForAdmin(event) {
  const eventSlug = sanitizeEventSlug(event.name);
  return {
    id: event.id,
    name: event.name,
    eventSlug,
    createdAt: event.createdAt,
    createdBy: event.createdBy || 'unknown',
    // Reserved General slug is shared untagged storage — not this event's files.
    uploadFileCount: isReservedEventSlug(eventSlug) ? 0 : countEventFilesOnDisk(eventSlug)
  };
}

function resolveUploadEventName(guest, requestedEventName) {
  const guestType = resolveGuestType(guest);
  if (!guestType.permissions.tagPhotosToEvent) {
    return 'General';
  }

  const candidate = (requestedEventName || guest.eventName || '').trim();
  if (!candidate) {
    return 'General';
  }

  const event = getOrCreateEvent(candidate, guest.id, guestType);
  if (!event) {
    const existing = findEventByName(candidate);
    if (existing) {
      return sanitizeEventSlug(existing.name);
    }
    return 'General';
  }

  return sanitizeEventSlug(event.name);
}

function getGuestStayFolder(guest) {
  const uploadsDir = getUploadsDir();
  const name = sanitizeName(guest.name || guest.id);
  const datePart = guest.createdAt
    ? guest.createdAt.split('T')[0]
    : new Date().toISOString().split('T')[0];
  const folderName = `${name}-${guest.id}-${datePart}`;
  const dir = path.join(uploadsDir, folderName);
  if (!isResolvedPathInside(uploadsDir, dir) || path.resolve(dir) === path.resolve(uploadsDir)) {
    throw new Error('Invalid upload path');
  }
  return dir;
}

function resolveRoomDashboard(roomName) {
  const roomData = guestData.rooms.find(r => r.name === roomName);
  return roomData ? roomData.dashboardUrl : null;
}

function dashboardUrlForGuest(guest) {
  if (guest.room) {
    const live = resolveRoomDashboard(guest.room);
    if (live) return live;
  }
  return guest.dashboardUrl || null;
}

function normalizeDashboardUrl(dashboardUrl) {
  if (!dashboardUrl || typeof dashboardUrl !== 'string' || dashboardUrl.trim().length === 0 || dashboardUrl.length > 500) {
    return { error: 'Invalid dashboard URL' };
  }
  const trimmed = dashboardUrl.trim();
  try {
    const parsed = new URL(trimmed);
    if (!['http:', 'https:'].includes(parsed.protocol)) {
      return { error: 'Dashboard URL must use http or https' };
    }
  } catch {
    return { error: 'Invalid dashboard URL format' };
  }
  return { url: trimmed };
}

function setRoomDashboardUrl(name, dashboardUrl) {
  const index = guestData.rooms.findIndex(r => r.name === name);
  if (index < 0) return false;
  guestData.rooms[index].dashboardUrl = dashboardUrl;
  saveGuestData();
  let tokensChanged = false;
  Object.values(guestTokens).forEach(guest => {
    if (guest && guest.room === name && guest.dashboardUrl !== dashboardUrl) {
      guest.dashboardUrl = dashboardUrl;
      tokensChanged = true;
    }
  });
  if (tokensChanged) saveGuestTokens();
  return true;
}

function findGuestTokenEntryByGuestId(guestId) {
  return Object.entries(guestTokens).find(([_, guest]) => guest.id === guestId) || null;
}

function isReturningDevice(guest, userAgent) {
  const ua = userAgent || 'Unknown';
  return (guest.devices || []).some(device => device.userAgent === ua);
}

function escapeRegExp(value) {
  return String(value).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function getGuestUploadFolders(guestId) {
  const uploadsDir = getUploadsDir();
  if (!fs.existsSync(uploadsDir) || !guestId || typeof guestId !== 'string') {
    return [];
  }

  // Stay folders are `${sanitizeName(name)}-${guestId}-${YYYY-MM-DD}`.
  // Match that trailing `-guestId-date` segment only — a plain includes()
  // check let guests embed another guest's id in their display name, upload
  // files, and have those files appear in the victim's gallery (victim folder
  // scan matched the attacker's stay folder).
  const stayFolderPattern = new RegExp(`-${escapeRegExp(guestId)}-\\d{4}-\\d{2}-\\d{2}$`);
  return fs.readdirSync(uploadsDir, { withFileTypes: true })
    .filter(entry => entry.isDirectory() && entry.name !== 'backgrounds' && stayFolderPattern.test(entry.name))
    .map(entry => path.join(uploadsDir, entry.name));
}

function listGuestUploadFiles(guestId) {
  const files = [];

  getGuestUploadFolders(guestId).forEach(folderPath => {
    fs.readdirSync(folderPath).forEach(name => {
      // Skip staging/hidden dirs (e.g. .incoming used during multipart upload).
      if (name.startsWith('.')) {
        return;
      }
      const entryPath = path.join(folderPath, name);
      const stat = fs.statSync(entryPath);
      if (stat.isFile()) {
        files.push({
          name,
          size: stat.size,
          uploadedAt: stat.mtime.toISOString(),
          event: 'General',
          eventSlug: 'General'
        });
        return;
      }

      if (!stat.isDirectory()) {
        return;
      }

      fs.readdirSync(entryPath).forEach(fileName => {
        const filePath = path.join(entryPath, fileName);
        const fileStat = fs.statSync(filePath);
        if (!fileStat.isFile()) {
          return;
        }
        files.push({
          name: fileName,
          size: fileStat.size,
          uploadedAt: fileStat.mtime.toISOString(),
          event: resolveEventNameFromSlug(name),
          eventSlug: name
        });
      });
    });
  });

  return files.sort((a, b) => b.uploadedAt.localeCompare(a.uploadedAt));
}

function isSafeUploadFilename(filename) {
  const safeName = path.basename(filename);
  return safeName === filename && !safeName.includes('..');
}

function findGuestUploadFile(guestId, filename, eventSlug) {
  if (!isSafeUploadFilename(filename)) {
    return null;
  }

  const safeName = path.basename(filename);
  const normalizedSlug = sanitizeEventSlug(eventSlug);

  for (const folderPath of getGuestUploadFolders(guestId)) {
    const scopedPath = path.resolve(path.join(folderPath, normalizedSlug, safeName));
    if (
      isResolvedPathInside(folderPath, scopedPath) &&
      fs.existsSync(scopedPath) &&
      fs.statSync(scopedPath).isFile()
    ) {
      return scopedPath;
    }

    if (normalizedSlug === 'General') {
      const rootPath = path.resolve(path.join(folderPath, safeName));
      if (
        isResolvedPathInside(folderPath, rootPath) &&
        fs.existsSync(rootPath) &&
        fs.statSync(rootPath).isFile()
      ) {
        return rootPath;
      }
    }
  }

  return null;
}

function getStayFolderFromUploadPath(filePath, guestId) {
  const resolvedFile = path.resolve(filePath);
  for (const folderPath of getGuestUploadFolders(guestId)) {
    const resolvedFolder = path.resolve(folderPath);
    if (resolvedFile === resolvedFolder || resolvedFile.startsWith(resolvedFolder + path.sep)) {
      return folderPath;
    }
  }
  return null;
}

function resolveRetagTargetEvent(guest, body) {
  const guestType = resolveGuestType(guest);

  if (body?.clearEvent === true) {
    return { event: { name: 'General' } };
  }

  let event = null;

  if (body?.eventId) {
    event = findEventById(body.eventId);
    if (!event) {
      return { error: 'Target event not found', status: 400 };
    }
    return { event };
  }

  const trimmed = typeof body?.eventName === 'string' ? body.eventName.trim() : '';
  if (!trimmed) {
    return { error: 'Target event is required', status: 400 };
  }

  if (trimmed.toLowerCase() === 'general') {
    return { event: { name: 'General' } };
  }

  event = findEventByName(trimmed);
  if (!event) {
    event = getOrCreateEvent(trimmed, guest.id, guestType);
  }
  if (!event) {
    return { error: 'Unknown event name', status: 400 };
  }
  return { event };
}

function moveGuestUploadFile(guestId, sourcePath, targetEventName) {
  const stayFolder = getStayFolderFromUploadPath(sourcePath, guestId);
  if (!stayFolder) {
    return { error: 'Invalid source path', status: 500 };
  }

  const filename = path.basename(sourcePath);
  const targetSlug = sanitizeEventSlug(targetEventName);
  const targetDir = path.join(stayFolder, targetSlug);
  const targetPath = path.resolve(path.join(targetDir, filename));
  const resolvedStayFolder = path.resolve(stayFolder);

  if (!targetPath.startsWith(resolvedStayFolder + path.sep)) {
    return { error: 'Invalid target path', status: 500 };
  }

  if (path.resolve(sourcePath) === targetPath) {
    return { path: targetPath, eventSlug: targetSlug };
  }

  if (fs.existsSync(targetPath)) {
    return { error: 'A file with that name already exists in the target event', status: 409 };
  }

  fs.mkdirSync(targetDir, { recursive: true });
  fs.renameSync(sourcePath, targetPath);

  const sourceDir = path.dirname(sourcePath);
  if (sourceDir !== stayFolder && fs.existsSync(sourceDir)) {
    try {
      if (fs.readdirSync(sourceDir).length === 0) {
        fs.rmdirSync(sourceDir);
      }
    } catch (err) {
      console.error('Failed to remove empty event folder after re-tag:', err);
    }
  }

  return { path: targetPath, eventSlug: targetSlug };
}

function resolveLegacyGuestUploadFile(guestId, filename) {
  if (!isSafeUploadFilename(filename)) {
    return { status: 404 };
  }

  const safeName = path.basename(filename);
  let flatPath = null;
  let nestedMatches = 0;

  for (const folderPath of getGuestUploadFolders(guestId)) {
    const flatCandidates = [
      path.resolve(path.join(folderPath, safeName)),
      path.resolve(path.join(folderPath, 'General', safeName))
    ];

    flatCandidates.forEach(candidate => {
      if (
        isResolvedPathInside(folderPath, candidate) &&
        fs.existsSync(candidate) &&
        fs.statSync(candidate).isFile()
      ) {
        if (flatPath && flatPath !== candidate) {
          flatPath = 'ambiguous';
        } else if (flatPath !== 'ambiguous') {
          flatPath = candidate;
        }
      }
    });

    fs.readdirSync(folderPath, { withFileTypes: true })
      .filter(entry => entry.isDirectory() && entry.name !== 'General' && !entry.name.startsWith('.'))
      .forEach(subdir => {
        const nestedPath = path.resolve(path.join(folderPath, subdir.name, safeName));
        if (
          isResolvedPathInside(folderPath, nestedPath) &&
          fs.existsSync(nestedPath) &&
          fs.statSync(nestedPath).isFile()
        ) {
          nestedMatches += 1;
        }
      });
  }

  if (flatPath === 'ambiguous' || nestedMatches > 0) {
    return {
      status: 409,
      message: 'Ambiguous file path; use /guest/uploads/:eventSlug/:filename'
    };
  }
  if (!flatPath) {
    return { status: 404 };
  }
  return { status: 200, path: flatPath };
}

function publicBaseUrl(req) {
  return resolvePublicBaseUrl(req, config.portalPublicUrl || '');
}

const MIME_BY_UPLOAD_EXT = {
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.png': 'image/png',
  '.gif': 'image/gif',
  '.webp': 'image/webp',
  '.heic': 'image/heic',
  '.heif': 'image/heif',
  '.pdf': 'application/pdf',
  '.txt': 'text/plain; charset=utf-8',
  '.csv': 'text/csv; charset=utf-8',
  '.zip': 'application/zip'
};

function safeAttachmentFilename(name) {
  const base = path.basename(String(name || 'download'));
  const cleaned = base.replace(/[^\w.\- ()[\]]+/g, '_').replace(/"/g, '');
  return cleaned || 'download';
}

function contentTypeForUpload(filename) {
  const ext = path.extname(String(filename || '')).toLowerCase();
  return MIME_BY_UPLOAD_EXT[ext] || 'application/octet-stream';
}

function setDownloadResponseHeaders(res, filename, contentType) {
  const safeName = safeAttachmentFilename(filename);
  res.setHeader('Content-Type', contentType || 'application/octet-stream');
  res.setHeader('Content-Disposition', `attachment; filename="${safeName}"`);
  res.setHeader('X-Content-Type-Options', 'nosniff');
}

function sendGuestUploadFile(res, filePath, options = {}) {
  const filename = path.basename(filePath);
  const type = contentTypeForUpload(filename);
  if (options.attachment) {
    setDownloadResponseHeaders(res, filename, type);
  } else {
    res.setHeader('Content-Type', type);
    res.setHeader('X-Content-Type-Options', 'nosniff');
  }
  res.sendFile(filePath, { dotfiles: 'deny' }, err => {
    if (!err) return;
    if (!res.headersSent) {
      res.status(err.statusCode === 404 ? 404 : 500).send(err.code === 'ENOENT' ? 'File not found' : 'Failed to send file');
    }
  });
}

function normalizePortalPublicUrl(rawUrl) {
  if (!rawUrl || typeof rawUrl !== 'string' || rawUrl.trim() === '') {
    return null;
  }
  if (rawUrl.length > 500) {
    throw new Error('Portal URL is too long');
  }

  let parsed;
  try {
    parsed = new URL(rawUrl.trim());
  } catch {
    throw new Error('Invalid portal URL format');
  }

  if (!['http:', 'https:'].includes(parsed.protocol)) {
    throw new Error('Portal URL must use http or https');
  }

  parsed.pathname = parsed.pathname.replace(/\/+$/, '');
  if (parsed.pathname && parsed.pathname !== '/') {
    throw new Error('Portal URL must be an origin only, such as https://guestportal.example.com');
  }
  parsed.pathname = '';
  parsed.search = '';
  parsed.hash = '';
  return parsed.toString().replace(/\/$/, '');
}

// csvEscape is imported from security-helpers (formula-injection guard).

function sendCsv(res, filename, columns, rows) {
  const header = columns.map(column => csvEscape(column.header)).join(',');
  const body = rows.map(row => columns.map(column => csvEscape(row[column.key])).join(',')).join('\n');
  const csv = `${header}\n${body}${body ? '\n' : ''}`;
  setDownloadResponseHeaders(res, filename, 'text/csv; charset=utf-8');
  res.send(csv);
}

function getGuestSessionRows() {
  const now = new Date();
  return Object.entries(guestTokens)
    .map(([token, guest]) => {
      const checkout = new Date(guest.checkoutDate);
      const guestType = resolveGuestType(guest);
      return {
        token: token.substring(0, 8) + '...',
        guestId: guest.id,
        name: guest.name,
        room: guest.room || '',
        guestTypeId: guest.guestTypeId || guestType.id,
        guestTypeName: guestType.name,
        visitMode: guest.visitMode || guestType.visitMode,
        eventName: guest.eventName || '',
        createdAt: guest.createdAt || '',
        checkoutDate: guest.checkoutDate || '',
        active: checkout >= now ? 'yes' : 'no',
        daysRemaining: Math.ceil((checkout - now) / (1000 * 60 * 60 * 24)),
        deviceCount: (guest.devices || []).length
      };
    })
    .sort((a, b) => new Date(b.createdAt) - new Date(a.createdAt));
}

function getRegistrationHistoryRows() {
  const now = new Date();
  const activeGuestIds = new Set(
    Object.values(guestTokens)
      .filter(guest => new Date(guest.checkoutDate) >= now)
      .map(guest => guest.id)
  );

  return (guestData.guests || [])
    .map(entry => {
      const guestType = entry.guestTypeId ? getGuestTypeById(entry.guestTypeId) : getLegacyGuestType();
      return {
        guestId: entry.guestId || '',
        name: entry.name || '',
        room: entry.room || '',
        guestTypeId: entry.guestTypeId || guestType.id,
        guestTypeName: guestType.name,
        visitMode: entry.visitMode || guestType.visitMode,
        timestamp: entry.timestamp || '',
        hasActiveSession: activeGuestIds.has(entry.guestId) ? 'yes' : 'no'
      };
    })
    .sort((a, b) => new Date(b.timestamp) - new Date(a.timestamp));
}

function countGuestSessionsByExpiry() {
  const now = new Date();
  let active = 0;
  let expired = 0;
  Object.values(guestTokens).forEach(guest => {
    if (new Date(guest.checkoutDate) >= now) {
      active += 1;
    } else {
      expired += 1;
    }
  });
  return { active, expired };
}

function createGuestRegistration(name, guestTypeId, options = {}, userAgent) {
  const guestType = guestTypeId
    ? getEnabledGuestTypeById(guestTypeId)
    : getEnabledGuestTypeById('type_overnight');

  if (!guestType) {
    return { error: 'Invalid or disabled guest type' };
  }

  const nameError = validateGuestName(name);
  if (nameError) {
    return { error: nameError };
  }

  const room = typeof options.room === 'string' ? options.room.trim() : '';
  if (guestType.requiresRoom) {
    const roomError = validateGuestRoom(room);
    if (roomError) {
      return { error: roomError };
    }
  } else if (room) {
    const roomError = validateGuestRoom(room);
    if (roomError) {
      return { error: roomError };
    }
  }

  if (room && !(guestData.rooms || []).some(entry => entry.name === room)) {
    return { error: 'Room not found' };
  }

  const checkoutDate = new Date();
  if (guestType.visitMode === 'day') {
    const hours = guestType.defaultDayVisitHours || 8;
    checkoutDate.setTime(checkoutDate.getTime() + hours * 60 * 60 * 1000);
  } else {
    const defaultDays = guestType.defaultStayDays || 7;
    const days = guestType.permissions.selectStayLength
      ? Math.min(Math.max(parseInt(options.stayDays, 10) || defaultDays, 1), 30)
      : defaultDays;
    checkoutDate.setDate(checkoutDate.getDate() + days);
  }

  // Guest types can require an event (`requiresEvent`) or only offer an
  // optional picker (`selectEventAtRegistration` / `tagPhotosToEvent`).
  // Persist a provided name in both cases — previously optional eventName
  // was dropped, so welcome prefill / history / notes lost the association
  // and "+ Add new event" names were never created.
  let eventName = null;
  const requestedEvent = typeof options.eventName === 'string' ? options.eventName.trim() : '';
  const requireEvent = Boolean(guestType.requiresEvent);
  const allowOptionalEvent = Boolean(
    guestType.permissions.selectEventAtRegistration ||
    guestType.permissions.tagPhotosToEvent
  );
  if (requireEvent && !requestedEvent) {
    return { error: 'Event name is required for this guest type' };
  }
  if (requestedEvent && (requireEvent || allowOptionalEvent)) {
    const event = getOrCreateEvent(requestedEvent, 'registration', guestType);
    if (!event) {
      return { error: 'Event not found or creation not permitted' };
    }
    eventName = event.name;
  }

  const token = generateToken();
  const guestId = `guest_${Date.now()}_${crypto.randomBytes(4).toString('hex')}`;
  const dashboardUrl = room ? resolveRoomDashboard(room) : null;
  const createdAt = new Date().toISOString();

  guestTokens[token] = {
    id: guestId,
    name,
    room: room || '',
    dashboardUrl,
    checkoutDate: checkoutDate.toISOString(),
    guestTypeId: guestType.id,
    visitMode: guestType.visitMode,
    eventName,
    createdAt,
    devices: [{ addedAt: createdAt, userAgent: userAgent || 'Unknown' }]
  };
  writePermissionsSnapshot(guestTokens[token], guestType);
  saveGuestTokens();

  guestData.guests.push({
    name,
    room: room || '',
    guestTypeId: guestType.id,
    visitMode: guestType.visitMode,
    eventName,
    timestamp: createdAt,
    guestId
  });
  saveGuestData();

  return {
    token,
    guestId,
    guest: formatGuestResponse(guestTokens[token])
  };
}

function bufferStartsWith(buffer, signature) {
  return signature.every((byte, index) => buffer[index] === byte);
}

function readFileHeader(filePath) {
  const fd = fs.openSync(filePath, 'r');
  try {
    const buffer = Buffer.alloc(4100);
    const bytesRead = fs.readSync(fd, buffer, 0, buffer.length, 0);
    return buffer.subarray(0, bytesRead);
  } finally {
    fs.closeSync(fd);
  }
}

function hasExpectedFileSignature(file) {
  const header = readFileHeader(file.path);
  const ascii = header.toString('ascii');

  switch (file.mimetype) {
    case 'image/jpeg':
      return bufferStartsWith(header, [0xff, 0xd8, 0xff]);
    case 'image/png':
      return bufferStartsWith(header, [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
    case 'image/gif':
      return ascii.startsWith('GIF87a') || ascii.startsWith('GIF89a');
    case 'image/webp':
      return ascii.startsWith('RIFF') && ascii.substring(8, 12) === 'WEBP';
    case 'application/pdf':
      return ascii.startsWith('%PDF-');
    case 'video/webm':
      return bufferStartsWith(header, [0x1a, 0x45, 0xdf, 0xa3]);
    case 'video/mp4':
    case 'video/quicktime':
    case 'image/heic':
    case 'image/heif':
      return ascii.substring(4, 8) === 'ftyp';
    default:
      return false;
  }
}

function removeUploadedFiles(files = []) {
  files.forEach(file => {
    fs.promises.unlink(file.path).catch(err => {
      console.error('Failed to remove rejected upload:', err);
    });
  });
}

function finalizeGuestUploadFiles(guest, files, requestedEventName) {
  const stayDir = getGuestStayFolder(guest);
  const eventSlug = resolveUploadEventName(guest, requestedEventName);
  const targetDir = path.join(stayDir, eventSlug);
  const resolvedStay = path.resolve(stayDir);
  const resolvedTarget = path.resolve(targetDir);

  if (!(resolvedTarget === resolvedStay || resolvedTarget.startsWith(resolvedStay + path.sep))) {
    throw new Error('Invalid upload path');
  }

  fs.mkdirSync(targetDir, { recursive: true });

  files.forEach(file => {
    const destination = path.resolve(path.join(targetDir, path.basename(file.filename)));
    if (!destination.startsWith(resolvedTarget + path.sep)) {
      throw new Error('Invalid upload filename');
    }
    fs.renameSync(file.path, destination);
    file.path = destination;
    file.destination = targetDir;
  });

  const incomingDir = path.join(stayDir, INCOMING_UPLOAD_DIR);
  if (fs.existsSync(incomingDir)) {
    try {
      if (fs.readdirSync(incomingDir).length === 0) {
        fs.rmdirSync(incomingDir);
      }
    } catch (err) {
      console.error('Failed to remove empty incoming upload folder:', err);
    }
  }

  return eventSlug;
}

function getDirectoryStatus(dirPath) {
  const resolved = path.resolve(dirPath);
  const status = {
    path: resolved,
    exists: false,
    isDirectory: false,
    writable: false,
    error: null
  };

  try {
    status.exists = fs.existsSync(resolved);
    if (!status.exists) return status;

    const stat = fs.statSync(resolved);
    status.isDirectory = stat.isDirectory();
    if (!status.isDirectory) return status;

    fs.accessSync(resolved, fs.constants.W_OK);
    status.writable = true;
  } catch (err) {
    status.error = err.message;
  }

  return status;
}

function getReverseProxyStatus(req) {
  // Only report forwarded headers that Express accepted from a trusted proxy.
  const forwardedProto = req.secure ? 'https' : (req.protocol || null);
  const host = req.get('Host') || null;

  return {
    host,
    forwardedHost: req.hostname || null,
    forwardedProto,
    forwardedForPresent: Boolean(req.ip && req.ip !== req.socket?.remoteAddress),
    usingForwardedHeaders: Boolean(req.secure || (req.ips && req.ips.length)),
    httpsDetected: Boolean(req.secure)
  };
}

function getGuestEntryHealth() {
  const rooms = guestData.rooms || [];
  const frontendDir = path.join(__dirname, 'frontend');
  const checks = [
    { path: '/health', ok: true, detail: 'Health endpoint is registered' },
    { path: '/', ok: fs.existsSync(path.join(frontendDir, 'index.html')), detail: 'Guest registration page is present' },
    { path: '/guest/rooms', ok: Array.isArray(rooms), detail: `${rooms.length} room${rooms.length === 1 ? '' : 's'} available` },
    { path: '/welcome.html', ok: fs.existsSync(path.join(frontendDir, 'welcome.html')), detail: 'Guest welcome hub is present' },
    { path: '/photo.html', ok: fs.existsSync(path.join(frontendDir, 'photo.html')), detail: 'Guest photo gallery is present' },
    { path: GUEST_HOME_PATH, ok: fs.existsSync(path.join(frontendDir, 'home.html')), detail: 'Guest Smart Home shell is present' }
  ];
  const roomsConfigured = rooms.length > 0;
  const endpointsOk = checks.every(check => check.ok);

  return {
    ok: endpointsOk && roomsConfigured,
    roomsConfigured,
    roomCount: rooms.length,
    summary: endpointsOk && roomsConfigured
      ? 'Guest registration should be usable.'
      : 'Guest registration needs attention.',
    checks
  };
}

function collectStayFolderFiles(stayFolderPath, stayFolderName, uploadsDir) {
  const files = [];
  const entries = fs.readdirSync(stayFolderPath, { withFileTypes: true });

  entries.forEach(entry => {
    // Skip staging/hidden dirs (e.g. .incoming used during multipart upload).
    if (entry.name.startsWith('.')) {
      return;
    }
    const entryPath = path.join(stayFolderPath, entry.name);
    if (entry.isFile()) {
      const stat = fs.statSync(entryPath);
      files.push({
        name: entry.name,
        size: stat.size,
        uploadedAt: stat.mtime.toISOString(),
        event: 'General',
        url: `/admin/uploads/${encodeURIComponent(stayFolderName)}/${encodeURIComponent(entry.name)}`
      });
      return;
    }

    if (!entry.isDirectory()) {
      return;
    }

    fs.readdirSync(entryPath, { withFileTypes: true }).forEach(fileEntry => {
      if (!fileEntry.isFile()) {
        return;
      }
      const filePath = path.join(entryPath, fileEntry.name);
      const stat = fs.statSync(filePath);
      files.push({
        name: fileEntry.name,
        size: stat.size,
        uploadedAt: stat.mtime.toISOString(),
        event: resolveEventNameFromSlug(entry.name),
        eventSlug: entry.name,
        url: `/admin/uploads/${encodeURIComponent(stayFolderName)}/${encodeURIComponent(entry.name)}/${encodeURIComponent(fileEntry.name)}`
      });
    });
  });

  return files;
}

// ─── Middleware ──────────────────────────────────────────────────────────────

app.use((req, res, next) => {
  const headers = securityHeaders(req);
  Object.entries(headers).forEach(([name, value]) => res.setHeader(name, value));
  next();
});

app.use(cors({
  origin(origin, callback) {
    callback(null, corsOriginAllowed(origin, config.portalPublicUrl || ''));
  }
}));

// Rate limiter runs before JSON parsing so oversized bodies cannot skip it.
const limiter = rateLimit({
  windowMs: 60 * 1000,
  max: 200,
  skip: (req) => {
    const pathname = req.path || '';
    if (pathname === GUEST_HOME_PATH || pathname === '/guest/home-session' || pathname === EMBED_PATH) {
      return true;
    }
    const dashToken = readCookie(req, DASH_COOKIE_NAME);
    const dashGuest = dashToken ? getGuestSession(dashToken).guest : null;
    const guest = getGuestSession(guestTokenFromRequest(req)).guest;
    return (Boolean(dashGuest) || Boolean(guest)) && looksLikeDashboardTraffic(pathname);
  }
});
app.use(limiter);
app.use(express.json({ limit: JSON_BODY_LIMIT }));

function adminSessionMs() {
  const minutes = Number(config.adminSessionTimeoutMinutes);
  if (Number.isFinite(minutes) && minutes > 0) {
    return Math.min(minutes, 24 * 60) * 60 * 1000;
  }
  return 12 * 60 * 60 * 1000;
}
const loginFailures = loadLoginFailures();
const dummyAdminHash = bcrypt.hashSync(crypto.randomBytes(16).toString('hex'), BCRYPT_COST);

function clientAddress(req) {
  return req.ip || req.socket?.remoteAddress || 'unknown';
}

function readCookie(req, name) {
  const header = (req.get && req.get('Cookie')) || req.headers.cookie || '';
  for (const part of header.split(';')) {
    const separator = part.indexOf('=');
    if (separator === -1) continue;
    if (part.slice(0, separator).trim() === name) {
      return decodeURIComponent(part.slice(separator + 1).trim());
    }
  }
  return '';
}

function pruneAdminSessions() {
  const now = Date.now();
  let changed = false;
  for (const [token, session] of Object.entries(adminSessions)) {
    if (!session || session.expiresAt < now) {
      delete adminSessions[token];
      changed = true;
    }
  }
  if (changed) saveAdminSessions();
}

function adminSessionFromRequest(req) {
  pruneAdminSessions();
  const token = readCookie(req, 'adminSession');
  if (!token || !adminSessions[token]) return null;
  return adminSessions[token];
}

function setAdminSessionCookie(res, req, token) {
  const parts = [
    `adminSession=${encodeURIComponent(token)}`,
    'HttpOnly',
    'SameSite=Lax',
    'Path=/',
    `Max-Age=${Math.floor(adminSessionMs() / 1000)}`
  ];
  if (req.secure) parts.push('Secure');
  res.setHeader('Set-Cookie', parts.join('; '));
}

function clearAdminSessionCookie(res) {
  // A Secure cookie is only removed by a Secure Set-Cookie. The portal sets
  // Secure when the proxy forwarded https, so expire both forms.
  const expired = 'adminSession=; HttpOnly; SameSite=Lax; Path=/; Max-Age=0';
  res.setHeader('Set-Cookie', [expired, `${expired}; Secure`]);
}

function guestDashboardContext(req) {
  const token = readCookie(req, DASH_COOKIE_NAME) || guestTokenFromRequest(req);
  const session = getGuestSession(token);
  if (!session.guest) return session;
  if (!getGuestPermissions(session.guest).smartHomeControls) {
    return { status: 403, message: 'Smart Home is not available for your guest type' };
  }
  const dashboardUrl = dashboardUrlForGuest(session.guest);
  if (!dashboardUrl) {
    return { status: 404, message: 'No dashboard is assigned' };
  }
  return { guest: session.guest, dashboardUrl, token };
}

function setDashCookie(res, req, token) {
  const parts = [
    `${DASH_COOKIE_NAME}=${encodeURIComponent(token)}`,
    'HttpOnly',
    'SameSite=Lax',
    'Path=/',
    'Max-Age=43200'
  ];
  if (req.secure) parts.push('Secure');
  res.setHeader('Set-Cookie', parts.join('; '));
}

function loadLoginFailures() {
  const failures = new Map();
  try {
    if (!fs.existsSync(loginFailuresFile)) return failures;
    const raw = JSON.parse(fs.readFileSync(loginFailuresFile, 'utf8'));
    const now = Date.now();
    for (const [address, entry] of Object.entries(raw || {})) {
      if (entry && Number(entry.resetAt) > now && Number(entry.count) > 0) {
        failures.set(address, { count: Number(entry.count), resetAt: Number(entry.resetAt) });
      }
    }
  } catch (err) {
    console.error('Failed to read login lockout state:', err.message);
  }
  return failures;
}

function saveLoginFailures() {
  const payload = {};
  for (const [address, entry] of loginFailures.entries()) payload[address] = entry;
  try {
    fs.writeFileSync(loginFailuresFile, JSON.stringify(payload, null, 2), { mode: 0o600 });
    fs.chmodSync(loginFailuresFile, 0o600);
  } catch (err) {
    console.error('Failed to save login lockout state:', err.message);
  }
}

function guestTokenFromRequest(req) {
  const header = (req.get && req.get('X-Guest-Token')) || req.headers?.['x-guest-token'] || '';
  if (header) return String(header).trim();
  const bodyToken = req.body && typeof req.body.token === 'string' ? req.body.token.trim() : '';
  if (bodyToken) return bodyToken;
  return readCookie(req, GUEST_TOKEN_COOKIE);
}

function setGuestTokenCookie(res, req, token) {
  const parts = [
    `${GUEST_TOKEN_COOKIE}=${encodeURIComponent(token)}`,
    'HttpOnly',
    'SameSite=Lax',
    'Path=/',
    'Max-Age=2592000'
  ];
  if (req.secure) parts.push('Secure');
  res.append('Set-Cookie', parts.join('; '));
}

function tooManyLoginFailures(address) {
  const entry = loginFailures.get(address);
  if (!entry) return false;
  if (Date.now() > entry.resetAt) {
    loginFailures.delete(address);
    saveLoginFailures();
    return false;
  }
  return entry.count >= 8;
}

function recordLoginFailure(address) {
  const current = loginFailures.get(address);
  if (!current || Date.now() > current.resetAt) {
    loginFailures.set(address, { count: 1, resetAt: Date.now() + 10 * 60 * 1000 });
  } else {
    current.count += 1;
  }
  saveLoginFailures();
}

function clearLoginFailures(address) {
  if (loginFailures.delete(address)) saveLoginFailures();
}

// Session cookie or HTTP Basic. No WWW-Authenticate header, so the browser
// does not open its basic-auth prompt over the admin login form.
// The admin page sends X-Admin-UI so a password saved from the old browser
// prompt cannot keep the page signed in after Sign out.
function authMiddleware(req, res, next) {
  if (adminSessionFromRequest(req)) return next();
  if (req.get('X-Admin-UI') === '1') {
    return res.status(401).send('Authentication required.');
  }
  const address = clientAddress(req);
  if (tooManyLoginFailures(address)) {
    return res.status(429).send('Too many sign-in attempts. Wait a few minutes.');
  }
  const user = basicAuth(req);
  const expectedUser = (config.adminUser || '').trim();
  if (!user) {
    return res.status(401).send('Authentication required.');
  }
  if (!config.adminHash || config.adminHash === '<bcrypt_hash_placeholder>') {
    return res.status(401).send('Admin account not configured.');
  }
  const userMatches = user.name.trim() === expectedUser;
  const hash = userMatches ? config.adminHash : dummyAdminHash;
  bcrypt.compare(user.pass || '', hash, (err, result) => {
    if (err) return res.status(500).send('Authentication error.');
    if (userMatches && result) {
      clearLoginFailures(address);
      return next();
    }
    recordLoginFailure(address);
    return res.status(401).send('Access denied.');
  });
}

function adminSetupRequired() {
  return !config.adminHash || config.adminHash === '<bcrypt_hash_placeholder>';
}

app.get('/admin.html', (req, res) => {
  res.sendFile(path.join(__dirname, 'frontend', 'admin.html'));
});

app.get('/admin-api/me', authMiddleware, (req, res) => {
  res.json({ username: config.adminUser || 'admin' });
});

app.post('/admin-api/login', (req, res) => {
  if (adminSetupRequired()) return res.status(409).send('Admin account is not set up yet.');
  const address = clientAddress(req);
  if (tooManyLoginFailures(address)) {
    return res.status(429).send('Too many sign-in attempts. Wait a few minutes.');
  }
  const username = typeof req.body?.username === 'string' ? req.body.username.trim() : '';
  const password = typeof req.body?.password === 'string' ? req.body.password : '';
  const expectedUser = (config.adminUser || '').trim();
  const userMatches = Boolean(username) && username === expectedUser;
  const hash = userMatches && config.adminHash ? config.adminHash : dummyAdminHash;
  bcrypt.compare(password || '', hash, (err, result) => {
    if (err) return res.status(500).send('Authentication error.');
    if (!userMatches || !password || !result) {
      recordLoginFailure(address);
      return res.status(401).send('Access denied.');
    }
    clearLoginFailures(address);
    const token = crypto.randomBytes(32).toString('hex');
    adminSessions[token] = { username, expiresAt: Date.now() + adminSessionMs() };
    saveAdminSessions();
    setAdminSessionCookie(res, req, token);
    res.json({ username });
  });
});

app.post('/admin-api/logout', (req, res) => {
  const token = readCookie(req, 'adminSession');
  if (token && adminSessions[token]) {
    delete adminSessions[token];
    saveAdminSessions();
  }
  clearAdminSessionCookie(res);
  res.json({ success: true });
});

app.use(express.static('frontend'));

// UniFi external portal redirect. The controller sends unauthorized guests to
// /guest/s/<site>/?... and the phone's temporary browser stays open only while
// the client remains unauthorized. Send them to the registration page on /.
function unifiGuestLandingTarget(query) {
  const params = new URLSearchParams();
  const limits = { ap: 32, id: 32, t: 16, ssid: 64 };
  for (const key of Object.keys(limits)) {
    const value = query[key];
    if (typeof value !== 'string' || value.length > limits[key] || /[\r\n]/.test(value)) continue;
    params.set(key, value);
  }
  const qs = params.toString();
  return qs ? `/?${qs}` : '/';
}

app.get(['/guest/s/:site', '/guest/s/:site/'], async (req, res) => {
  if (!/^[A-Za-z0-9._-]{1,64}$/.test(req.params.site)) {
    return res.status(404).send('Not found.');
  }
  const mac = normalizeMac(req.query.id);
  if (mac && unifiConnection()) {
    const verified = await verifyControllerClient(mac, req);
    if (!verified.ok) {
      return res.redirect(302, `/?unifiError=${verified.status === 503 ? 'controller' : 'client'}`);
    }
    setUnifiClientCookie(res, req, verified.mac);
  }
  res.redirect(302, unifiGuestLandingTarget(req.query));
});

// Opened from the captive browser's "Open in Safari or Chrome" button.
// The page claims the existing visit. It does not show registration.
app.get('/guest/continue/:code', (req, res) => {
  if (!/^[A-Za-z0-9]{6,64}$/.test(req.params.code)) {
    return res.status(404).send('Not found.');
  }
  res.sendFile(path.join(__dirname, 'frontend', 'continue.html'));
});

// ─── Multer Storage Config ──────────────────────────────────────────────────

const storage = multer.diskStorage({
  destination: (req, file, cb) => {
    try {
      const guest = req.guestSession.guest;
      const stayDir = getGuestStayFolder(guest);
      // Stage first: multipart fields after the file part are not in req.body yet.
      const dir = path.join(stayDir, INCOMING_UPLOAD_DIR);
      if (!isResolvedPathInside(getUploadsDir(), dir)) {
        return cb(new Error('Invalid upload path'));
      }
      fs.mkdirSync(dir, { recursive: true });
      cb(null, dir);
    } catch (err) {
      cb(err);
    }
  },
  filename: (req, file, cb) => {
    // Date.now() alone collides when multiple parts are stored in the same ms
    // (common for multi-select uploads with identical original names). Shared
    // staging names overwrite each other, then finalize rename fails and the
    // error path deletes any file already moved out of .incoming.
    const uniquePrefix = `${Date.now()}-${crypto.randomBytes(4).toString('hex')}-`;
    const maxBaseLen = Math.max(1, 255 - Buffer.byteLength(uniquePrefix, 'utf8'));
    const safeName = sanitizeFilename(file.originalname).substring(0, maxBaseLen);
    cb(null, `${uniquePrefix}${safeName}`);
  }
});

const GUEST_UPLOAD_TYPES = {
  'image/jpeg': ['.jpg', '.jpeg'],
  'image/png': ['.png'],
  'image/gif': ['.gif'],
  'image/webp': ['.webp'],
  'image/heic': ['.heic'],
  'image/heif': ['.heif'],
  'video/mp4': ['.mp4'],
  'video/quicktime': ['.mov', '.qt'],
  'video/webm': ['.webm'],
  'application/pdf': ['.pdf']
};

const upload = multer({
  storage,
  fileFilter: (req, file, cb) => {
    const allowedExts = GUEST_UPLOAD_TYPES[file.mimetype];
    const ext = path.extname(file.originalname).toLowerCase();
    if (!allowedExts || !allowedExts.includes(ext)) {
      return cb(new Error('Only photos, videos, and PDF files are allowed'));
    }
    cb(null, true);
  },
  limits: {
    fileSize: MAX_GUEST_UPLOAD_SIZE_BYTES,
    files: MAX_GUEST_UPLOAD_FILES
  }
});

function validateGuestUploadToken(req, res, next) {
  const token = guestTokenFromRequest(req);
  const session = getGuestSession(token);
  if (!session.guest) {
    return res.status(session.status).send(session.message);
  }
  req.guestSession = { token, guest: session.guest };
  next();
}

function requireGuestPermission(permissionKey) {
  return (req, res, next) => {
    const permissions = getGuestPermissions(req.guestSession.guest);
    if (!permissions[permissionKey]) {
      return res.status(403).send('Not permitted for your guest type');
    }
    next();
  };
}

function handleGuestUpload(req, res, next) {
  upload.array('photos', MAX_GUEST_UPLOAD_FILES)(req, res, err => {
    if (!err) return next();

    if (err instanceof multer.MulterError) {
      if (err.code === 'LIMIT_FILE_SIZE') {
        return res.status(413).send('File too large');
      }
      if (err.code === 'LIMIT_FILE_COUNT') {
        return res.status(400).send(`Upload up to ${MAX_GUEST_UPLOAD_FILES} files at a time`);
      }
      return res.status(400).send(err.message);
    }

    return res.status(400).send(err.message);
  });
}

// L1: Map MIME types to allowed extensions to prevent mismatches
const MIME_TO_EXT = {
  'image/jpeg': '.jpg',
  'image/png': '.png',
  'image/gif': '.gif',
  'image/webp': '.webp'
};

const bgStorage = multer.diskStorage({
  destination: (req, file, cb) => {
    const dir = path.join(getUploadsDir(), 'backgrounds');
    fs.mkdirSync(dir, { recursive: true });
    cb(null, dir);
  },
  filename: (req, file, cb) => {
    const ext = MIME_TO_EXT[file.mimetype] || '.jpg';
    cb(null, `background${ext}`);
  }
});
const bgUpload = multer({
  storage: bgStorage,
  fileFilter: (req, file, cb) => {
    if (MIME_TO_EXT[file.mimetype]) {
      cb(null, true);
    } else {
      cb(new Error('Only image files are allowed (JPG, PNG, GIF, WebP)'));
    }
  },
  limits: { fileSize: 5 * 1024 * 1024 }
});

// ─── Public Routes ──────────────────────────────────────────────────────────

app.get('/health', (req, res) => {
  res.json({ status: 'ok' });
});

function isAdminConfigured() {
  return Boolean(config.adminHash && config.adminHash !== '<bcrypt_hash_placeholder>');
}

// Check if admin setup is needed (no password configured)
app.get('/admin-api/setup-required', (req, res) => {
  res.json({ setupRequired: !isAdminConfigured() });
});

// Reject concurrent first-run setup while bcrypt.hash is in flight (TOCTOU).
let adminSetupInProgress = false;

// First-run admin setup (only works if no password is set)
function setupRequestAllowed(req) {
  const provided = typeof req.body?.setupToken === 'string' ? req.body.setupToken.trim() : '';
  const expected = readSetupToken(configDir);
  if (tokensMatch(provided, expected)) return true;
  // Direct loopback with no proxy headers is the operator on the box.
  // Any forwarded client or proto header means the request came through a proxy.
  const remote = req.socket && req.socket.remoteAddress;
  const proxied = ['Forwarded', 'X-Forwarded-For', 'X-Real-IP', 'X-Forwarded-Proto', 'X-Forwarded-Host']
    .some(name => req.get(name));
  if (!proxied && (remote === '127.0.0.1' || remote === '::1' || remote === '::ffff:127.0.0.1')) {
    return true;
  }
  return false;
}

app.post('/admin-api/setup', async (req, res) => {
  if (isAdminConfigured()) {
    return res.status(403).send('Admin already configured. Use setup-local.sh to reset.');
  }
  if (!setupRequestAllowed(req)) {
    return res.status(403).send('Setup requires the install token from /etc/guest-portal/setup-token.');
  }

  const username = typeof req.body.username === 'string' ? req.body.username.trim() : '';
  const { password } = req.body;

  if (!username || username.length < 3 || username.length > 50) {
    return res.status(400).send('Username must be 3-50 characters');
  }
  if (!password || typeof password !== 'string' || password.length < ADMIN_PASSWORD_MIN) {
    return res.status(400).send('Password must be at least 12 characters');
  }
  if (!/^[a-zA-Z0-9_-]+$/.test(username)) {
    return res.status(400).send('Username can only contain letters, numbers, underscores, and hyphens');
  }

  // Single-threaded: set before any await so a second request cannot enter hashing.
  if (adminSetupInProgress) {
    return res.status(409).send('Admin setup already in progress');
  }
  adminSetupInProgress = true;

  try {
    const hash = await bcrypt.hash(password, BCRYPT_COST);
    // Recheck after await in case config was replaced out-of-band.
    if (isAdminConfigured()) {
      return res.status(403).send('Admin already configured. Use setup-local.sh to reset.');
    }
    config.adminUser = username;
    config.adminHash = hash;
    await saveConfig();
    deleteSetupToken(configDir);
    res.json({ success: true, username, message: 'Admin account created successfully' });
  } catch (err) {
    res.status(500).send('Failed to create admin account');
  } finally {
    adminSetupInProgress = false;
  }
});

// Public guest endpoints (do not place under /admin-api — proxies may require auth there)
// Registration only needs room names. Never expose dashboardUrl here — that would
// bypass smartHomeControls and leak internal smart-home links to anyone on the LAN.
app.get('/guest/rooms', (req, res) => {
  res.json((guestData.rooms || []).map(room => ({ name: room.name })));
});

app.get('/guest/background', (req, res) => {
  res.json({ backgroundImage: config.backgroundImage || null });
});

// Admin room list includes dashboardUrl; requires auth (unlike the public name-only list).
app.get('/admin-api/rooms', authMiddleware, (req, res) => res.json(guestData.rooms || []));

// Public: background image info needed by guest pages
app.get('/admin-api/background', (req, res) => {
  res.json({ backgroundImage: config.backgroundImage || null });
});

// Serve background images publicly (dynamic path via config)
app.use('/uploads/backgrounds', (req, res, next) => {
  express.static(path.join(getUploadsDir(), 'backgrounds'))(req, res, next);
});

app.get('/guest/guest-types', (req, res) => {
  const types = (guestData.guestTypes || [])
    .filter(type => type.enabled)
    .map(formatGuestTypeForPublic);
  res.json(types);
});

app.get('/guest/events', (req, res) => {
  res.json((guestData.events || []).map(event => ({
    id: event.id,
    name: event.name
  })));
});

app.post('/guest/events', (req, res) => {
  const token = guestTokenFromRequest(req);
  const session = getGuestSession(token);
  if (!session.guest) {
    return res.status(session.status).send(session.message);
  }

  const guestType = resolveGuestType(session.guest);
  if (!guestType.permissions.createEventNames) {
    return res.status(403).send('Not permitted to create event names');
  }

  const event = getOrCreateEvent(req.body?.name, session.guest.id, guestType);
  if (!event) {
    return res.status(400).send('Invalid event name');
  }

  res.json({ id: event.id, name: event.name });
});

app.post('/register', async (req, res) => {
  const { name, room, stayDays, guestTypeId, eventName } = req.body;

  if (!guestTypeId) {
    const validationError = validateGuestNameAndRoom(name, room);
    if (validationError) {
      return res.status(400).send(validationError);
    }
  }

  const verified = await resolveVerifiedClientMac(req, req.body?.clientMac);
  if (!verified.ok) {
    return res.status(verified.status).send(verified.message);
  }

  const registration = createGuestRegistration(
    name,
    guestTypeId || 'type_overnight',
    { room, stayDays, eventName },
    req.get('User-Agent') || 'Unknown'
  );

  if (registration.error) {
    return res.status(400).send(registration.error);
  }

  let browserUrl = null;
  let continueCode = null;
  if (verified.mac) {
    const stored = guestTokens[registration.token];
    stored.unifiClientMac = verified.mac;
    saveGuestTokens();
    continueCode = createBrowserHandoff(registration.token, stored);
    // Relative path keeps captive-browser handoff on the same HTTPS origin as the page.
    browserUrl = browserHandoffPath(continueCode);
  }

  setGuestTokenCookie(res, req, registration.token);
  res.json({
    guest: registration.guest,
    returningDevice: false,
    browserUrl,
    continueCode
  });
});

app.post('/guest/validate', (req, res) => {
  const token = guestTokenFromRequest(req);
  const session = getGuestSession(token);
  if (session.status === 410) {
    return res.status(410).json({ valid: false, error: 'Session expired (checkout passed)' });
  }
  if (!session.guest) {
    return res.status(404).json({ valid: false, error: 'Invalid token' });
  }

  const guest = session.guest;
  const guestPayload = formatGuestResponse(guest);
  if (!guestPayload.permissions.viewWelcomeHub) {
    return res.status(403).json({ valid: false, error: 'Welcome hub not available for your guest type' });
  }

  res.json({
    valid: true,
    returningDevice: isReturningDevice(guest, req.get('User-Agent')),
    guest: guestPayload
  });
});

app.post('/guest/home-session', (req, res) => {
  const token = guestTokenFromRequest(req);
  const session = getGuestSession(token);
  if (!session.guest) {
    return res.status(session.status || 401).send(session.message || 'Valid guest session required');
  }
  if (!getGuestPermissions(session.guest).smartHomeControls) {
    return res.status(403).send('Smart Home is not available for your guest type');
  }
  if (!dashboardUrlForGuest(session.guest)) {
    return res.status(404).send('No dashboard is assigned');
  }
  setDashCookie(res, req, token);
  res.json({ ok: true, embedPath: EMBED_PATH });
});

app.get(GUEST_HOME_PATH, (req, res) => {
  res.sendFile(path.join(__dirname, 'frontend', 'home.html'));
});

app.post('/guest/link-code', async (req, res) => {
  const token = guestTokenFromRequest(req);
  const session = getGuestSession(token);
  if (!session.guest) {
    return res.status(session.status).send(session.message);
  }

  const guest = session.guest;
  if (!getGuestPermissions(guest).linkDevice) {
    return res.status(403).send('Not permitted for your guest type');
  }
  const linkCode = generateCode();
  const expirationMinutes = getExpirationMinutes();
  const expires = Date.now() + getLinkCodeExpirationMs();

  sessionCodes[linkCode] = {
    type: 'device-link',
    guestToken: token,
    guestId: guest.id,
    expires
  };
  saveSessions();

  const linkPath = linkCodePath(linkCode);
  const linkUrl = publicBaseUrl(req) ? `${publicBaseUrl(req)}${linkPath}` : linkPath;
  const expiresIn = formatExpirationLabel(expirationMinutes);
  try {
    const qrSvg = await QRCode.toString(linkUrl, {
      type: 'svg',
      errorCorrectionLevel: 'M',
      margin: 1,
      width: 180
    });
    res.json({ code: linkCode, linkUrl, linkPath, qrSvg, expiresIn, expiresAt: expires });
  } catch (err) {
    console.error('Failed to generate link QR:', err);
    res.json({ code: linkCode, linkUrl, linkPath, expiresIn, expiresAt: expires });
  }
});

app.post('/guest/link-device', async (req, res) => {
  const { code } = req.body;
  const entry = sessionCodeEntry(code);

  if (!entry || entry.expires < Date.now() || entry.type !== 'device-link') {
    return res.status(404).send('Invalid or expired link code');
  }

  const guest = guestTokens[entry.guestToken];
  if (!guest) {
    return res.status(404).send('Guest session not found');
  }
  if (new Date(guest.checkoutDate) < new Date()) {
    return res.status(410).send('Guest session expired');
  }

  if (!entry.reuse) {
    const key = sessionCodeKey(code);
    if (key) delete sessionCodes[key];
    saveSessions();
  }

  const claimed = await claimGuestVisit(req, entry.guestToken, guest);
  setGuestTokenCookie(res, req, entry.guestToken);
  res.json(claimed);
});

app.post('/guest/resume', async (req, res) => {
  const name = typeof req.body?.name === 'string' ? req.body.name.trim() : '';
  const verified = await resolveVerifiedClientMac(req, req.body?.clientMac);
  if (!verified.ok) {
    return res.status(verified.status).send(verified.message);
  }
  if (!verified.mac) {
    return res.status(404).send('That visit was not found. Use a device link code from the phone you registered on.');
  }
  const found = findActiveTokenByUnifiMac(verified.mac);
  if (!found) {
    return res.status(404).send('That visit was not found. Use a device link code from the phone you registered on.');
  }
  const [token, guest] = found;
  // Cookie plus an empty body must not return another guest's session.
  // Device-link codes use /guest/link, not this route.
  if (!name || guest.name.trim().toLowerCase() !== name.toLowerCase()) {
    return res.status(404).send('That visit was not found. Use a device link code from the phone you registered on.');
  }
  const claimed = await claimGuestVisit(req, token, guest);
  setGuestTokenCookie(res, req, token);
  res.json(claimed);
});

app.post('/guest/unifi-authorize', async (req, res) => {
  const token = guestTokenFromRequest(req);
  const session = getGuestSession(token);
  if (!session.guest) {
    return res.status(session.status).send(session.message);
  }
  try {
    res.json(await authorizeStoredUnifiClient(session.guest));
  } catch (err) {
    console.error('UniFi authorize failed:', err.message);
    res.status(502).send('Internet access could not be turned on. Ask your host to check the UniFi connection.');
  }
});

// H4: Validate guest token on upload
app.post('/upload', validateGuestUploadToken, requireGuestPermission('uploadPhotos'), handleGuestUpload, (req, res) => {
  if (!req.files || req.files.length === 0) {
    return res.status(400).send('At least one file is required');
  }
  const invalidFile = req.files.find(file => !hasExpectedFileSignature(file));
  if (invalidFile) {
    removeUploadedFiles(req.files);
    return res.status(400).send('Uploaded file content does not match an allowed file type');
  }

  try {
    // req.body.eventName is reliable here even when the file parts preceded it.
    finalizeGuestUploadFiles(req.guestSession.guest, req.files, req.body?.eventName);
  } catch (err) {
    console.error('Failed to finalize guest upload:', err);
    // Only wipe files still in .incoming. Finalized destinations must stay —
    // otherwise a mid-batch finalize failure deletes photos already stored.
    try {
      const incomingDir = path.resolve(
        path.join(getGuestStayFolder(req.guestSession.guest), INCOMING_UPLOAD_DIR)
      );
      removeUploadedFiles((req.files || []).filter(file => {
        const resolved = path.resolve(file.path);
        return resolved === incomingDir || resolved.startsWith(incomingDir + path.sep);
      }));
    } catch (cleanupErr) {
      console.error('Failed to clean staging uploads after finalize error:', cleanupErr);
    }
    return res.status(500).send('Failed to store upload');
  }

  res.sendStatus(200);
});

app.get('/guest/uploads', validateGuestUploadToken, requireGuestPermission('viewPhotoGallery'), (req, res) => {
  const files = listGuestUploadFiles(req.guestSession.guest.id);
  res.json({ files });
});

app.get('/guest/uploads/:eventSlug/:filename', validateGuestUploadToken, requireGuestPermission('viewPhotoGallery'), (req, res) => {
  const filePath = findGuestUploadFile(
    req.guestSession.guest.id,
    req.params.filename,
    req.params.eventSlug
  );
  if (!filePath) {
    return res.status(404).send('File not found');
  }
  sendGuestUploadFile(res, filePath, { attachment: req.query.download === '1' });
});

app.delete('/guest/uploads/:eventSlug/:filename', validateGuestUploadToken, requireGuestPermission('deleteOwnPhotos'), (req, res) => {
  const filePath = findGuestUploadFile(
    req.guestSession.guest.id,
    req.params.filename,
    req.params.eventSlug
  );
  if (!filePath) {
    return res.status(404).send('File not found');
  }

  try {
    fs.unlinkSync(filePath);
    res.json({ success: true });
  } catch (err) {
    console.error('Failed to delete guest upload:', err);
    res.status(500).send('Failed to delete file');
  }
});

app.patch('/guest/uploads/:eventSlug/:filename', validateGuestUploadToken, requireGuestPermission('tagPhotosToEvent'), (req, res) => {
  const guest = req.guestSession.guest;
  const filePath = findGuestUploadFile(guest.id, req.params.filename, req.params.eventSlug);
  if (!filePath) {
    return res.status(404).send('File not found');
  }

  const targetResult = resolveRetagTargetEvent(guest, req.body);
  if (targetResult.error) {
    return res.status(targetResult.status || 400).send(targetResult.error);
  }

  const targetSlug = sanitizeEventSlug(targetResult.event.name);
  const sourceSlug = sanitizeEventSlug(req.params.eventSlug);
  if (targetSlug === sourceSlug) {
    const stat = fs.statSync(filePath);
    return res.json({
      name: path.basename(filePath),
      eventSlug: targetSlug,
      event: targetResult.event.name,
      size: stat.size,
      uploadedAt: stat.mtime.toISOString()
    });
  }

  try {
    const moveResult = moveGuestUploadFile(guest.id, filePath, targetResult.event.name);
    if (moveResult.error) {
      return res.status(moveResult.status || 500).send(moveResult.error);
    }
    const stat = fs.statSync(moveResult.path);
    res.json({
      name: path.basename(moveResult.path),
      eventSlug: targetSlug,
      event: targetResult.event.name,
      size: stat.size,
      uploadedAt: stat.mtime.toISOString()
    });
  } catch (err) {
    console.error('Failed to re-tag guest upload:', err);
    res.status(500).send('Failed to move file');
  }
});

app.get('/guest/uploads/:filename', validateGuestUploadToken, requireGuestPermission('viewPhotoGallery'), (req, res) => {
  const result = resolveLegacyGuestUploadFile(req.guestSession.guest.id, req.params.filename);
  if (result.status === 409) {
    res.set('Deprecation', 'true');
    return res.status(409).send(result.message);
  }
  if (result.status !== 200) {
    return res.status(404).send('File not found');
  }
  res.set('Deprecation', 'true');
  sendGuestUploadFile(res, result.path, { attachment: req.query.download === '1' });
});

app.delete('/guest/uploads/:filename', validateGuestUploadToken, requireGuestPermission('deleteOwnPhotos'), (req, res) => {
  const result = resolveLegacyGuestUploadFile(req.guestSession.guest.id, req.params.filename);
  if (result.status === 409) {
    res.set('Deprecation', 'true');
    return res.status(409).send(result.message);
  }
  if (result.status !== 200) {
    return res.status(404).send('File not found');
  }

  try {
    res.set('Deprecation', 'true');
    fs.unlinkSync(result.path);
    res.json({ success: true });
  } catch (err) {
    console.error('Failed to delete guest upload:', err);
    res.status(500).send('Failed to delete file');
  }
});

app.get('/guest/note', validateGuestUploadToken, requireGuestPermission('leaveGuestNote'), (req, res) => {
  const note = getGuestNoteByGuestId(req.guestSession.guest.id);
  res.json({ note: note ? formatGuestNoteForResponse(note) : null });
});

app.put('/guest/note', validateGuestUploadToken, requireGuestPermission('leaveGuestNote'), (req, res) => {
  const validation = validateGuestNoteText(req.body?.text);
  if (validation.error) {
    return res.status(validation.status || 400).send(validation.error);
  }
  const note = upsertGuestNote(req.guestSession.guest, validation.text);
  res.json({ note: formatGuestNoteForResponse(note) });
});

app.delete('/guest/note', validateGuestUploadToken, requireGuestPermission('leaveGuestNote'), (req, res) => {
  const deleted = deleteGuestNoteByGuestId(req.guestSession.guest.id);
  if (!deleted) {
    return res.status(404).send('Note not found');
  }
  res.json({ success: true });
});

// Legacy GET remains for already-issued non-link codes. POST /session was
// unauthenticated and stored unvalidated name/room, so it is removed.
app.get('/session/:code', (req, res) => {
  const { code } = req.params;
  const entry = sessionCodes[code];
  // Device-link codes must only be redeemed via POST /guest/link-device.
  // Consuming them here burned valid QR/link codes (empty 200) when clients
  // fell back to this legacy route after link-device rate-limits or errors.
  if (!entry || entry.expires < Date.now() || entry.type === 'device-link' || !entry.guest) {
    return res.status(404).send('Invalid or expired code');
  }
  const guest = entry.guest;
  delete sessionCodes[code];
  saveSessions();
  res.json(guest);
});

// ─── Admin-Protected Routes ─────────────────────────────────────────────────
// C1: All admin endpoints below require authMiddleware

app.get('/admin-api/deployment-status', authMiddleware, async (req, res) => {
  const checkUrls = req.query.checkUrls === 'true';
  const rooms = guestData.rooms || [];

  const dashboardChecks = await Promise.all(rooms.map(async room => ({
    name: room.name,
    dashboardUrl: room.dashboardUrl || null,
    ...(checkUrls
      ? await checkUrlReachability(room.dashboardUrl, {
        rooms: guestData.rooms,
        allowlist: config.dashboardUrlAllowlist
      })
      : { checked: false, reachable: null, status: null, error: null })
  })));

  const now = new Date();
  const sessionCounts = countGuestSessionsByExpiry();

  res.json({
    generatedAt: now.toISOString(),
    app: {
      status: 'ok',
      version: packageInfo.version || 'unknown',
      nodeVersion: process.version,
      environment: process.env.NODE_ENV || 'development',
      uptimeSeconds: Math.round(process.uptime())
    },
    storage: getDirectoryStatus(getUploadsDir()),
    reverseProxy: getReverseProxyStatus(req),
    data: {
      rooms: rooms.length,
      registrationHistory: (guestData.guests || []).length,
      guestNotes: (guestData.guestNotes || []).length,
      activeGuestSessions: sessionCounts.active,
      expiredGuestSessions: sessionCounts.expired,
      pendingSessionCodes: Object.values(sessionCodes).filter(entry => entry.expires > Date.now()).length
    },
    guestEntry: getGuestEntryHealth(),
    admin: {
      username: config.adminUser || 'admin'
    },
    portal: {
      publicUrl: config.portalPublicUrl || null
    },
    dashboards: {
      checked: checkUrls,
      rooms: dashboardChecks
    }
  });
});

app.post('/admin-api/rooms', authMiddleware, (req, res) => {
  const { name, dashboardUrl } = req.body;
  if (!name || typeof name !== 'string' || name.length > 100 || /[^\w\s-]/.test(name)) {
    return res.status(400).send('Invalid room name');
  }
  const parsed = normalizeDashboardUrl(dashboardUrl);
  if (parsed.error) return res.status(400).send(parsed.error);
  const index = guestData.rooms.findIndex(r => r.name === name);
  if (index >= 0) setRoomDashboardUrl(name, parsed.url);
  else {
    guestData.rooms.push({ name, dashboardUrl: parsed.url });
    saveGuestData();
  }
  res.sendStatus(200);
});

app.patch('/admin-api/rooms/:name', authMiddleware, (req, res) => {
  const name = req.params.name;
  if (!guestData.rooms.some(r => r.name === name)) {
    return res.status(404).send('Room not found');
  }
  const parsed = normalizeDashboardUrl(req.body && req.body.dashboardUrl);
  if (parsed.error) return res.status(400).send(parsed.error);
  setRoomDashboardUrl(name, parsed.url);
  res.sendStatus(200);
});

app.delete('/admin-api/rooms/:name', authMiddleware, (req, res) => {
  guestData.rooms = guestData.rooms.filter(r => r.name !== req.params.name);
  saveGuestData();
  res.sendStatus(200);
});

app.use('/admin/uploads', authMiddleware, (req, res, next) => {
  res.setHeader('X-Content-Type-Options', 'nosniff');
  const basename = req.path ? path.basename(decodeURIComponent(req.path)) : '';
  if (basename && basename !== '.' && basename !== '..') {
    const type = contentTypeForUpload(basename);
    if (req.query.download === '1') {
      setDownloadResponseHeaders(res, basename, type);
    } else if (type !== 'application/octet-stream') {
      res.setHeader('Content-Type', type);
    }
  }
  express.static(getUploadsDir(), { dotfiles: 'deny' })(req, res, next);
});

// Upload path configuration
app.get('/admin-api/upload-path', authMiddleware, (req, res) => {
  const uploadsDir = getUploadsDir();
  let writable = false;
  let exists = false;
  try {
    exists = fs.existsSync(uploadsDir);
    if (exists) {
      fs.accessSync(uploadsDir, fs.constants.W_OK);
      writable = true;
    }
  } catch {}
  res.json({ path: uploadsDir, exists, writable });
});

app.post('/admin-api/upload-path', authMiddleware, (req, res) => {
  const { path: newPath } = req.body;

  // Empty path resets to default
  if (!newPath || newPath.trim() === '') {
    delete config.uploadDir;
    saveConfig();
    const defaultDir = path.join(__dirname, 'uploads');
    fs.mkdirSync(path.join(defaultDir, 'backgrounds'), { recursive: true });
    return res.json({ success: true, path: defaultDir });
  }

  if (typeof newPath !== 'string' || newPath.length > 500) {
    return res.status(400).send('Invalid path');
  }

  const resolved = path.resolve(newPath);

  // Validate the directory exists and is writable
  if (!fs.existsSync(resolved)) {
    return res.status(400).send('Directory does not exist. Create it and mount your NFS/SMB share first.');
  }

  try {
    fs.accessSync(resolved, fs.constants.W_OK);
  } catch {
    return res.status(400).send('Directory is not writable. Check permissions.');
  }

  config.uploadDir = resolved;
  saveConfig();

  // Ensure backgrounds subdirectory exists
  const bgDir = path.join(resolved, 'backgrounds');
  fs.mkdirSync(bgDir, { recursive: true });

  res.json({ success: true, path: resolved });
});

// List guest photo folders
app.get('/admin-api/uploads', authMiddleware, (req, res) => {
  const uploadsDir = getUploadsDir();
  if (!fs.existsSync(uploadsDir)) {
    return res.json({ folders: [] });
  }

  try {
    const entries = fs.readdirSync(uploadsDir, { withFileTypes: true });
    const folders = entries
      .filter(e => e.isDirectory() && e.name !== 'backgrounds')
      .map(e => {
        const folderPath = path.join(uploadsDir, e.name);
        const files = collectStayFolderFiles(folderPath, e.name, uploadsDir);
        const totalSize = files.reduce((sum, file) => sum + file.size, 0);
        return {
          name: e.name,
          fileCount: files.length,
          totalSize,
          files
        };
      })
      .filter(f => f.fileCount > 0)
      .sort((a, b) => b.name.localeCompare(a.name));

    res.json({ folders });
  } catch (err) {
    console.error('Failed to list uploads:', err);
    res.status(500).send('Failed to list uploads');
  }
});

// Download a single guest folder as zip
app.get('/admin-api/uploads/download/:folder', authMiddleware, (req, res) => {
  const uploadsDir = getUploadsDir();
  const folderName = req.params.folder;
  const folderPath = resolveAdminUploadFolderPath(uploadsDir, folderName);

  if (!folderPath) {
    return res.status(400).send('Invalid folder');
  }
  if (!fs.existsSync(folderPath) || !fs.statSync(folderPath).isDirectory()) {
    return res.status(404).send('Folder not found');
  }

  setDownloadResponseHeaders(res, `${folderName}.zip`, 'application/zip');

  const archive = new ZipArchive({ zlib: { level: 5 } });
  archive.on('error', err => {
    console.error('Archive error:', err);
    if (!res.headersSent) res.status(500).send('Archive failed');
  });
  archive.pipe(res);
  archive.directory(folderPath, folderName);
  archive.finalize();
});

// Download all guest photos as zip
app.get('/admin-api/uploads/download-all', authMiddleware, (req, res) => {
  const uploadsDir = getUploadsDir();
  if (!fs.existsSync(uploadsDir)) {
    return res.status(404).send('No uploads directory');
  }

  const entries = fs.readdirSync(uploadsDir, { withFileTypes: true });
  const folders = entries.filter(e => e.isDirectory() && e.name !== 'backgrounds');

  if (folders.length === 0) {
    return res.status(404).send('No guest photos to download');
  }

  const date = new Date().toISOString().split('T')[0];
  setDownloadResponseHeaders(res, `guest-photos-${date}.zip`, 'application/zip');

  const archive = new ZipArchive({ zlib: { level: 5 } });
  archive.on('error', err => {
    console.error('Archive error:', err);
    if (!res.headersSent) res.status(500).send('Archive failed');
  });
  archive.pipe(res);

  folders.forEach(e => {
    archive.directory(path.join(uploadsDir, e.name), e.name);
  });
  archive.finalize();
});

// Delete a single guest photo folder
app.delete('/admin-api/uploads/:folder', authMiddleware, (req, res) => {
  const uploadsDir = getUploadsDir();
  const folderName = req.params.folder;
  const folderPath = resolveAdminUploadFolderPath(uploadsDir, folderName);

  if (!folderPath) {
    return res.status(400).send('Invalid folder');
  }
  if (folderName === 'backgrounds') {
    return res.status(400).send('Cannot delete backgrounds folder');
  }
  if (!fs.existsSync(folderPath) || !fs.statSync(folderPath).isDirectory()) {
    return res.status(404).send('Folder not found');
  }

  try {
    fs.rmSync(folderPath, { recursive: true, force: true });
    res.json({ success: true });
  } catch (err) {
    console.error('Failed to delete folder:', err);
    res.status(500).send('Failed to delete folder');
  }
});

// Delete all guest photo folders
app.delete('/admin-api/uploads', authMiddleware, (req, res) => {
  const uploadsDir = getUploadsDir();
  if (!fs.existsSync(uploadsDir)) {
    return res.json({ success: true, deleted: 0 });
  }

  try {
    const entries = fs.readdirSync(uploadsDir, { withFileTypes: true });
    const folders = entries.filter(e => e.isDirectory() && e.name !== 'backgrounds');
    let deleted = 0;

    folders.forEach(e => {
      const folderPath = path.join(uploadsDir, e.name);
      fs.rmSync(folderPath, { recursive: true, force: true });
      deleted++;
    });

    res.json({ success: true, deleted });
  } catch (err) {
    console.error('Failed to delete folders:', err);
    res.status(500).send('Failed to delete folders');
  }
});

app.get('/admin-api/unifi', authMiddleware, (req, res) => {
  res.json({
    consoleUrl: config.unifiConsoleUrl || '',
    siteId: config.unifiSiteId || '',
    apiKeyConfigured: Boolean(config.unifiApiKey),
    tlsInsecure: Boolean(config.unifiConsoleUrl) && unifiTlsInsecureEnabled(),
    tlsFingerprint: config.unifiTlsFingerprint || '',
    tlsUnverifiedWarning: unifiTlsWouldSendKeyUnverified()
  });
});

app.post('/admin-api/unifi', authMiddleware, (req, res) => {
  try {
    const consoleUrl = normalizeConsoleUrl(req.body?.consoleUrl);
    const siteId = normalizeSiteId(req.body?.siteId);
    const apiKey = normalizeApiKey(req.body?.apiKey);
    const fingerprint = req.body?.tlsFingerprint == null || req.body.tlsFingerprint === ''
      ? ''
      : normalizeFingerprint(req.body.tlsFingerprint);
    if (consoleUrl) config.unifiConsoleUrl = consoleUrl;
    else {
      delete config.unifiConsoleUrl;
      delete config.unifiApiKey;
    }
    if (siteId) config.unifiSiteId = siteId;
    else delete config.unifiSiteId;
    if (apiKey) config.unifiApiKey = apiKey;
    if (typeof req.body?.tlsInsecure === 'boolean') {
      config.unifiTlsInsecure = req.body.tlsInsecure;
    } else if (config.unifiTlsInsecure === undefined) {
      config.unifiTlsInsecure = false;
    }
    if (fingerprint) config.unifiTlsFingerprint = fingerprint;
    else delete config.unifiTlsFingerprint;
    saveConfig();
    res.json({
      success: true,
      consoleUrl: config.unifiConsoleUrl || '',
      siteId: config.unifiSiteId || '',
      apiKeyConfigured: Boolean(config.unifiApiKey),
      tlsInsecure: Boolean(config.unifiConsoleUrl) && unifiTlsInsecureEnabled(),
      tlsFingerprint: config.unifiTlsFingerprint || '',
      tlsUnverifiedWarning: unifiTlsWouldSendKeyUnverified()
    });
  } catch (err) {
    res.status(400).send(err.message);
  }
});

app.post('/admin-api/unifi/capture-pin', authMiddleware, async (req, res) => {
  try {
    const consoleUrl = normalizeConsoleUrl(req.body?.consoleUrl || config.unifiConsoleUrl);
    if (!consoleUrl) return res.status(400).send('UniFi console URL is required');
    const fingerprint = await readControllerFingerprint(consoleUrl);
    config.unifiConsoleUrl = consoleUrl;
    config.unifiTlsFingerprint = fingerprint;
    saveConfig();
    res.json({
      success: true,
      tlsFingerprint: fingerprint,
      tlsUnverifiedWarning: unifiTlsWouldSendKeyUnverified()
    });
  } catch (err) {
    res.status(400).send(err.message || 'Could not read the UniFi certificate');
  }
});

app.get('/admin-api/portal-url', authMiddleware, (req, res) => {
  res.json({ portalPublicUrl: config.portalPublicUrl || '' });
});

app.post('/admin-api/portal-url', authMiddleware, (req, res) => {
  try {
    const normalized = normalizePortalPublicUrl(req.body?.portalPublicUrl);
    if (normalized) {
      config.portalPublicUrl = normalized;
    } else {
      delete config.portalPublicUrl;
    }
    saveConfig();
    res.json({ success: true, portalPublicUrl: config.portalPublicUrl || '' });
  } catch (err) {
    res.status(400).send(err.message);
  }
});

app.post('/admin-api/background', authMiddleware, bgUpload.single('background'), (req, res) => {
  if (!req.file) {
    return res.status(400).send('No image uploaded');
  }
  if (!hasExpectedFileSignature(req.file)) {
    fs.promises.unlink(req.file.path).catch(() => {});
    return res.status(400).send('Uploaded file content does not match an allowed file type');
  }
  config.backgroundImage = `/uploads/backgrounds/${req.file.filename}`;
  saveConfig();
  res.json({ success: true, path: config.backgroundImage });
});

// C6: Validate resolved path stays within uploads directory
app.delete('/admin-api/background', authMiddleware, (req, res) => {
  if (config.backgroundImage) {
    const uploadsDir = path.resolve(getUploadsDir());
    const bgPath = path.resolve(path.join(uploadsDir, 'backgrounds', path.basename(config.backgroundImage)));
    if (isResolvedPathInside(uploadsDir, bgPath) && fs.existsSync(bgPath)) {
      fs.unlinkSync(bgPath);
    }
    delete config.backgroundImage;
    saveConfig();
  }
  res.json({ success: true });
});

app.get('/admin-api/session-expiration', authMiddleware, (req, res) => {
  res.json({ minutes: getExpirationMinutes() });
});

app.post('/admin-api/session-expiration', authMiddleware, (req, res) => {
  const minutes = parseInt(req.body?.minutes, 10);
  if (!Number.isFinite(minutes) || minutes <= 0) {
    return res.status(400).send('Invalid expiration minutes');
  }
  config.sessionExpirationMinutes = minutes;
  saveConfig();
  res.json({ success: true, minutes });
});

// C4: Remove fullToken from response
app.get('/admin-api/guest-sessions', authMiddleware, async (req, res) => {
  const sessions = await Promise.all(getGuestSessionRows().map(async row => {
    const guestEntry = findGuestTokenEntryByGuestId(row.guestId)?.[1];
    const guestType = resolveGuestType(guestEntry);
    return {
      token: row.token,
      id: row.guestId,
      name: row.name,
      room: row.room,
      guestTypeId: row.guestTypeId,
      guestTypeName: row.guestTypeName,
      visitMode: row.visitMode,
      eventName: row.eventName || null,
      createdAt: row.createdAt,
      checkoutDate: row.checkoutDate,
      devices: guestEntry?.devices || [],
      isExpired: row.active !== 'yes',
      daysRemaining: row.daysRemaining,
      permissions: guestEntry ? getGuestPermissions(guestEntry) : guestType.permissions,
      internet: await describeStoredUnifiClient(guestEntry)
    };
  }));
  res.json(sessions);
});

app.get('/admin-api/guest-sessions.csv', authMiddleware, (req, res) => {
  sendCsv(res, 'active-guest-sessions.csv', [
    { key: 'guestId', header: 'Guest ID' },
    { key: 'name', header: 'Name' },
    { key: 'room', header: 'Room' },
    { key: 'guestTypeId', header: 'Guest Type ID' },
    { key: 'guestTypeName', header: 'Guest Type' },
    { key: 'visitMode', header: 'Visit Mode' },
    { key: 'createdAt', header: 'Created At' },
    { key: 'checkoutDate', header: 'Checkout Date' },
    { key: 'active', header: 'Active' },
    { key: 'daysRemaining', header: 'Days Remaining' },
    { key: 'deviceCount', header: 'Device Count' },
    { key: 'token', header: 'Token Prefix' }
  ], getGuestSessionRows());
});

app.post('/admin-api/guest-sessions/:guestId/link-code', authMiddleware, async (req, res) => {
  const { guestId } = req.params;
  const entry = findGuestTokenEntryByGuestId(guestId);
  if (!entry) {
    return res.status(404).send('Guest not found');
  }

  const [guestToken, guest] = entry;
  const linkCode = generateCode();
  const expirationMinutes = getExpirationMinutes();
  const expires = Date.now() + getLinkCodeExpirationMs();

  sessionCodes[linkCode] = {
    type: 'device-link',
    guestToken,
    guestId: guest.id,
    expires
  };
  saveSessions();

  const linkPath = linkCodePath(linkCode);
  const linkUrl = publicBaseUrl(req) ? `${publicBaseUrl(req)}${linkPath}` : linkPath;
  const expiresIn = formatExpirationLabel(expirationMinutes);
  try {
    const qrSvg = await QRCode.toString(linkUrl, {
      type: 'svg',
      errorCorrectionLevel: 'M',
      margin: 1,
      width: 180
    });
    res.json({ code: linkCode, linkUrl, linkPath, qrSvg, expiresIn, expiresAt: expires });
  } catch (err) {
    console.error('Failed to generate admin link QR:', err);
    res.json({ code: linkCode, linkUrl, linkPath, expiresIn, expiresAt: expires });
  }
});

app.post('/admin-api/guest-sessions/:guestId/extend', authMiddleware, async (req, res) => {
  const { guestId } = req.params;
  const { days } = req.body;

  const entry = findGuestTokenEntryByGuestId(guestId);
  if (!entry) {
    return res.status(404).send('Guest not found');
  }

  const [, guest] = entry;
  const newCheckout = new Date(guest.checkoutDate);
  newCheckout.setDate(newCheckout.getDate() + (parseInt(days, 10) || 1));
  guest.checkoutDate = newCheckout.toISOString();
  saveGuestTokens();

  let internet = { skipped: true };
  try {
    internet = await authorizeStoredUnifiClient(guest);
  } catch (err) {
    console.error('UniFi extend failed:', err.message);
    internet = { ok: false, error: 'Stay extended, but internet access was not updated' };
  }

  res.json({ success: true, newCheckoutDate: guest.checkoutDate, internet });
});

app.patch('/admin-api/guest-sessions/:guestId', authMiddleware, (req, res) => {
  const { guestId } = req.params;
  const { room, guestTypeId } = req.body;

  const entry = findGuestTokenEntryByGuestId(guestId);
  if (!entry) {
    return res.status(404).send('Guest not found');
  }

  const [, guest] = entry;

  if (guestTypeId !== undefined) {
    if (guestTypeId === null || guestTypeId === '') {
      delete guest.guestTypeId;
      delete guest.permissionsSnapshot;
    } else {
      const guestType = getGuestTypeById(guestTypeId);
      if (!guestType) {
        return res.status(400).send('Guest type not found');
      }
      guest.guestTypeId = guestType.id;
      guest.visitMode = guestType.visitMode;
      writePermissionsSnapshot(guest, guestType);

      if (guestType.visitMode === 'day') {
        const checkoutDate = new Date();
        checkoutDate.setTime(checkoutDate.getTime() + (guestType.defaultDayVisitHours || 8) * 60 * 60 * 1000);
        guest.checkoutDate = checkoutDate.toISOString();
      } else {
        const checkoutDate = new Date(guest.checkoutDate);
        const minCheckout = new Date();
        minCheckout.setDate(minCheckout.getDate() + (guestType.defaultStayDays || 7));
        if (checkoutDate < minCheckout) {
          guest.checkoutDate = minCheckout.toISOString();
        }
      }
    }
  }

  if (room !== undefined) {
    const validationError = validateGuestRoom(room);
    if (validationError) {
      return res.status(400).send('Invalid room');
    }
    if (!guestData.rooms.some(r => r.name === room)) {
      return res.status(400).send('Room not found');
    }
    guest.room = room;
    guest.dashboardUrl = resolveRoomDashboard(room);
  }

  saveGuestTokens();

  const historyEntry = (guestData.guests || []).find(g => g.guestId === guestId);
  if (historyEntry) {
    if (room !== undefined) historyEntry.room = room;
    if (guestTypeId !== undefined) {
      historyEntry.guestTypeId = guest.guestTypeId;
      historyEntry.visitMode = guest.visitMode;
    }
    saveGuestData();
  }

  res.json({
    success: true,
    guest: formatGuestResponse(guest)
  });
});

app.delete('/admin-api/guest-sessions/:guestId/devices', authMiddleware, (req, res) => {
  const { guestId } = req.params;
  const entry = findGuestTokenEntryByGuestId(guestId);
  if (!entry) {
    return res.status(404).send('Guest not found');
  }

  const [, guest] = entry;
  guest.devices = [];
  saveGuestTokens();

  res.json({ success: true, devicesCleared: true });
});

app.post('/admin-api/guest-sessions/:guestId/internet/revoke', authMiddleware, async (req, res) => {
  const entry = findGuestTokenEntryByGuestId(req.params.guestId);
  if (!entry) return res.status(404).send('Guest not found');
  try {
    res.json(await unauthorizeStoredUnifiClient(entry[1]));
  } catch (err) {
    console.error('UniFi revoke failed:', err.message);
    res.status(502).send('Internet access could not be turned off.');
  }
});

app.delete('/admin-api/guest-sessions/:guestId', authMiddleware, async (req, res) => {
  const { guestId } = req.params;

  const entry = findGuestTokenEntryByGuestId(guestId);
  if (!entry) {
    return res.status(404).send('Guest not found');
  }

  const [token, guest] = entry;
  let internet = { skipped: true };
  try {
    internet = await unauthorizeStoredUnifiClient(guest);
  } catch (err) {
    console.error('UniFi checkout revoke failed:', err.message);
    return res.status(502).send('Internet access could not be turned off. The visit was not checked out.');
  }
  delete guestTokens[token];
  saveGuestTokens();

  res.json({ success: true, internet });
});

app.post('/admin-api/guest-sessions/purge-expired', authMiddleware, async (req, res) => {
  const now = new Date();
  const expired = Object.entries(guestTokens).filter(([, guest]) => new Date(guest.checkoutDate) < now);
  for (const [token, guest] of expired) {
    try {
      await unauthorizeStoredUnifiClient(guest);
    } catch (err) {
      console.error('UniFi purge revoke failed:', err.message);
      continue;
    }
    delete guestTokens[token];
  }
  if (expired.length > 0) {
    saveGuestTokens();
  }
  res.json({ success: true, removed: expired.length });
});

app.get('/admin-api/guests', authMiddleware, (req, res) => {
  const guests = getRegistrationHistoryRows().map(row => ({
    guestId: row.guestId,
    name: row.name,
    room: row.room,
    guestTypeId: row.guestTypeId,
    guestTypeName: row.guestTypeName,
    visitMode: row.visitMode,
    timestamp: row.timestamp,
    hasActiveSession: row.hasActiveSession === 'yes'
  }));

  res.json(guests);
});

app.get('/admin-api/guests.csv', authMiddleware, (req, res) => {
  sendCsv(res, 'registration-history.csv', [
    { key: 'guestId', header: 'Guest ID' },
    { key: 'name', header: 'Name' },
    { key: 'room', header: 'Room' },
    { key: 'guestTypeId', header: 'Guest Type ID' },
    { key: 'guestTypeName', header: 'Guest Type' },
    { key: 'visitMode', header: 'Visit Mode' },
    { key: 'timestamp', header: 'Registered At' },
    { key: 'hasActiveSession', header: 'Has Active Session' }
  ], getRegistrationHistoryRows());
});

app.get('/admin-api/guest-notes', authMiddleware, (req, res) => {
  const notes = (guestData.guestNotes || [])
    .slice()
    .sort((a, b) => new Date(b.updatedAt || b.createdAt) - new Date(a.updatedAt || a.createdAt))
    .map(formatGuestNoteForResponse);
  res.json({ notes });
});

app.delete('/admin-api/guest-notes/:id', authMiddleware, (req, res) => {
  const note = getGuestNoteById(req.params.id);
  if (!note) {
    return res.status(404).send('Note not found');
  }
  deleteGuestNoteById(req.params.id);
  res.json({ success: true });
});

app.get('/admin-api/guest-types', authMiddleware, (req, res) => {
  res.json(guestData.guestTypes || []);
});

app.get('/admin-api/events', authMiddleware, (req, res) => {
  res.json((guestData.events || []).map(formatEventForAdmin));
});

app.post('/admin-api/events', authMiddleware, (req, res) => {
  const result = createEventRecord(req.body?.name, 'admin');
  if (result.error) {
    return res.status(400).send(result.error);
  }
  res.json({ success: true, event: formatEventForAdmin(result.event) });
});

app.patch('/admin-api/events/:id', authMiddleware, (req, res) => {
  const event = findEventById(req.params.id);
  if (!event) {
    return res.status(404).send('Event not found');
  }

  if (req.body?.mergeIntoId) {
    const target = findEventById(req.body.mergeIntoId);
    if (!target) {
      return res.status(400).send('Target event not found');
    }
    if (target.id === event.id) {
      return res.status(400).send('Cannot merge an event into itself');
    }
    const sourceSlug = sanitizeEventSlug(event.name);
    // Events whose names sanitize to General never owned that shared folder.
    // Drop the record only — moving General/ would steal every guest's untagged photos.
    if (isReservedEventSlug(sourceSlug)) {
      guestData.events = (guestData.events || []).filter(entry => entry.id !== event.id);
      saveGuestData();
      return res.json({ success: true, mergedInto: target.id, event: formatEventForAdmin(target) });
    }
    // Pre-existing slug collisions share one folder; merging would move
    // the sibling event's photos too. Block until the names are disambiguated.
    const slugSibling = findEventBySlug(sourceSlug, event.id);
    if (slugSibling) {
      return res.status(409).send(
        `Cannot merge: another event ("${slugSibling.name}") shares the same upload folder. Rename one of them first.`
      );
    }
    const targetSlug = sanitizeEventSlug(target.name);
    if (!isReservedEventSlug(targetSlug)) {
      mergeEventFoldersOnDisk(sourceSlug, targetSlug);
    } else {
      // Target is a legacy General-slug event: move into shared untagged storage.
      mergeEventFoldersOnDisk(sourceSlug, 'General');
    }
    guestData.events = (guestData.events || []).filter(entry => entry.id !== event.id);
    saveGuestData();
    return res.json({ success: true, mergedInto: target.id, event: formatEventForAdmin(target) });
  }

  const newName = typeof req.body?.name === 'string' ? req.body.name.trim() : '';
  if (!newName) {
    return res.status(400).send('Event name is required');
  }
  const trimmedName = newName.substring(0, 100);
  const duplicate = findEventByName(trimmedName);
  if (duplicate && duplicate.id !== event.id) {
    return res.status(400).send('Event name already exists');
  }
  const newSlug = sanitizeEventSlug(trimmedName);
  if (isReservedEventSlug(newSlug)) {
    return res.status(400).send(
      'Event name must include letters or numbers (cannot reserve the General upload folder)'
    );
  }
  const slugConflict = findEventBySlug(trimmedName, event.id);
  if (slugConflict) {
    return res.status(400).send(`Event folder name conflicts with existing event "${slugConflict.name}"`);
  }

  const oldSlug = sanitizeEventSlug(event.name);
  // Pre-existing slug collisions share one folder. Moving it on rename would
  // steal the sibling event's photos — the failure mode the merge 409 warns
  // about when it says "Rename one of them first." Disambiguate metadata only
  // so the remaining slug owner keeps the folder.
  // Legacy General-slug events never owned General/; rename metadata only.
  const slugSibling = findEventBySlug(oldSlug, event.id);
  // Rename on disk before mutating metadata. If disk rename throws, keep the
  // old name so countEventFilesOnDisk still finds photos (and DELETE stays blocked).
  if (!isReservedEventSlug(oldSlug) && !slugSibling) {
    try {
      renameEventFoldersOnDisk(oldSlug, newSlug);
    } catch (err) {
      console.error('Failed to rename event folders on disk:', err);
      return res.status(500).send('Failed to rename event folders on disk');
    }
  }
  event.name = trimmedName;
  saveGuestData();
  res.json({
    success: true,
    event: formatEventForAdmin(event),
    ...(slugSibling ? { photosLeftWith: slugSibling.name } : {})
  });
});

app.delete('/admin-api/events/:id', authMiddleware, (req, res) => {
  const event = findEventById(req.params.id);
  if (!event) {
    return res.status(404).send('Event not found');
  }

  const eventSlug = sanitizeEventSlug(event.name);
  // General is shared untagged storage — do not treat its files as owned by this event.
  if (!isReservedEventSlug(eventSlug) && countEventFilesOnDisk(eventSlug) > 0) {
    return res.status(409).send('Event has uploaded photos. Rename or merge it before deleting.');
  }

  guestData.events = (guestData.events || []).filter(entry => entry.id !== event.id);
  saveGuestData();
  res.json({ success: true });
});

app.post('/admin-api/guest-types', authMiddleware, (req, res) => {
  const parsed = sanitizeGuestTypeInput(req.body);
  if (parsed.error) {
    return res.status(400).send(parsed.error);
  }
  if ((guestData.guestTypes || []).some(type => type.id === parsed.type.id)) {
    return res.status(400).send('Guest type ID already exists');
  }
  guestData.guestTypes.push(parsed.type);
  saveGuestData();
  res.json({ success: true, guestType: parsed.type });
});

app.patch('/admin-api/guest-types/:id', authMiddleware, (req, res) => {
  const index = (guestData.guestTypes || []).findIndex(type => type.id === req.params.id);
  if (index < 0) {
    return res.status(404).send('Guest type not found');
  }
  const parsed = sanitizeGuestTypeInput(req.body, guestData.guestTypes[index]);
  if (parsed.error) {
    return res.status(400).send(parsed.error);
  }
  guestData.guestTypes[index] = parsed.type;
  saveGuestData();
  res.json({ success: true, guestType: parsed.type });
});

app.delete('/admin-api/guest-types/:id', authMiddleware, (req, res) => {
  const index = (guestData.guestTypes || []).findIndex(type => type.id === req.params.id);
  if (index < 0) {
    return res.status(404).send('Guest type not found');
  }
  guestData.guestTypes[index].enabled = false;
  saveGuestData();
  res.json({ success: true });
});

app.post('/admin-api/guest-types/reorder', authMiddleware, (req, res) => {
  const { order } = req.body || {};
  if (!Array.isArray(order)) {
    return res.status(400).send('Order must be an array of guest type IDs');
  }
  // Length-only checks accepted duplicates (same id twice) and omitted another
  // type — reordered.length still matched, and the omitted type was hard-deleted
  // from storage (worse than DELETE, which only sets enabled=false).
  const typeIds = (guestData.guestTypes || []).map(type => type.id);
  if (
    order.length !== typeIds.length ||
    new Set(order).size !== order.length ||
    !order.every(id => typeIds.includes(id))
  ) {
    return res.status(400).send('Order must include every guest type ID exactly once');
  }
  const typeMap = new Map((guestData.guestTypes || []).map(type => [type.id, type]));
  guestData.guestTypes = order.map(id => typeMap.get(id));
  saveGuestData();
  res.json({ success: true, guestTypes: guestData.guestTypes });
});

app.post('/admin-api/guests', authMiddleware, (req, res) => {
  const { name, room, stayDays, guestTypeId, eventName } = req.body;

  if (!guestTypeId) {
    const validationError = validateGuestNameAndRoom(name, room);
    if (validationError) {
      return res.status(400).send(validationError);
    }
    if (!guestData.rooms.some(r => r.name === room)) {
      return res.status(400).send('Room not found');
    }
  }

  const registration = createGuestRegistration(
    name,
    guestTypeId || 'type_overnight',
    { room, stayDays, eventName },
    'Admin registration'
  );

  if (registration.error) {
    return res.status(400).send(registration.error);
  }

  res.json({
    success: true,
    token: registration.token,
    guest: registration.guest
  });
});

app.delete('/admin-api/guests/:guestId', authMiddleware, async (req, res) => {
  const { guestId } = req.params;
  const endSession = req.query.endSession === 'true';

  const historyExists = (guestData.guests || []).some(g => g.guestId === guestId);
  if (!historyExists) {
    return res.status(404).send('Registration history entry not found');
  }

  let sessionEnded = false;
  let internet = { skipped: true };
  if (endSession) {
    const entry = findGuestTokenEntryByGuestId(guestId);
    if (entry) {
      const [token, guest] = entry;
      try {
        internet = await unauthorizeStoredUnifiClient(guest);
      } catch (err) {
        console.error('UniFi history checkout failed:', err.message);
        return res.status(502).send('Internet access could not be turned off. The visit was not ended.');
      }
      delete guestTokens[token];
      saveGuestTokens();
      sessionEnded = true;
    }
  }

  guestData.guests = (guestData.guests || []).filter(g => g.guestId !== guestId);
  saveGuestData();

  res.json({ success: true, sessionEnded, internet });
});

app.post('/admin-api/guests/purge-history', authMiddleware, (req, res) => {
  const { inactiveOnly } = req.body || {};
  const now = new Date();
  const activeGuestIds = new Set(
    Object.values(guestTokens)
      .filter(guest => new Date(guest.checkoutDate) >= now)
      .map(guest => guest.id)
  );

  const beforeCount = (guestData.guests || []).length;
  if (inactiveOnly) {
    guestData.guests = (guestData.guests || []).filter(entry => activeGuestIds.has(entry.guestId));
  } else {
    guestData.guests = [];
  }
  const removed = beforeCount - guestData.guests.length;
  saveGuestData();

  res.json({ success: true, removed });
});

app.get('/api/guests', authMiddleware, (req, res) => res.json(guestData));

app.get('/admin-api/sessions', authMiddleware, (req, res) => {
  const now = Date.now();
  const result = Object.entries(sessionCodes).map(([code, entry]) => {
    const guest = entry && entry.guest && typeof entry.guest === 'object' ? entry.guest : null;
    const type = entry && typeof entry.type === 'string' && entry.type
      ? entry.type
      : (guest ? 'session' : 'device-link');
    return {
      code,
      type,
      guest,
      minutesLeft: ((entry && entry.expires) - now) / 60000
    };
  }).filter(s => s.minutesLeft > 0);
  res.json(result);
});

app.delete('/admin-api/sessions/:code', authMiddleware, (req, res) => {
  delete sessionCodes[req.params.code];
  saveSessions();
  res.sendStatus(200);
});

// ─── Start Server ───────────────────────────────────────────────────────────

app.use((req, res, next) => {
  const pathname = req.path || '';
  if (pathname === GUEST_HOME_PATH) return next();
  if (pathname === EMBED_PATH) {
    return handleDashboardRequest(req, res, guestDashboardContext(req));
  }
  if (!looksLikeDashboardTraffic(pathname)) return next();
  const context = guestDashboardContext(req);
  if (!context.guest) return next();
  return handleDashboardRequest(req, res, context);
});

const listenHost = listenHostFromConfig(config);
const server = app.listen(port, listenHost, () => {
  console.log(`Guest Portal backend is running at http://${listenHost}:${port}`);
  const storedListen = typeof config.listenHost === 'string' ? config.listenHost.trim() : '';
  if (!storedListen && config.adminHash && config.adminHash !== '<bcrypt_hash_placeholder>') {
    console.warn('WARNING: this upgraded config has no listenHost, so the portal is listening on every interface. Set listenHost to the portal address and allow TCP 3000 only from the reverse proxy. The bind address is unchanged until you set listenHost.');
  }
});

server.on('upgrade', (req, socket, head) => {
  let pathname = '/';
  try {
    pathname = new URL(req.url, 'http://portal.local').pathname;
  } catch {
    socket.destroy();
    return;
  }
  if (pathname !== '/api/websocket' && !pathname.startsWith('/api/')) {
    socket.destroy();
    return;
  }
  handleDashboardUpgrade(req, socket, head, guestDashboardContext(req));
});

// L4: Graceful shutdown — close server and flush pending writes
function shutdown(signal) {
  console.log(`\n${signal} received. Shutting down gracefully...`);
  server.close(async () => {
    try {
      await flushPersistentState();
    } catch (err) {
      console.error('Failed to flush persistent state during shutdown:', err);
    }
    console.log('Server closed.');
    process.exit(0);
  });
  setTimeout(() => {
    console.error('Forced shutdown after timeout.');
    process.exit(1);
  }, 5000);
}

process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT', () => shutdown('SIGINT'));
