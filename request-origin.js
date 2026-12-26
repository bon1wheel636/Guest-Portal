// Request scheme/host helpers for reverse-proxy deployments (e.g. Nginx Proxy Manager).
// Extracted for unit tests; server.js is the production consumer.
// Forwarded headers are used only after Express trust proxy has accepted the hop.
// Prefer the stored public portal URL over request Host values.

function forwardedProto(req) {
  if (req && req.secure) return 'https';
  if (req && req.protocol) return String(req.protocol).split(',')[0].trim().toLowerCase();
  return 'http';
}

function requestHost(req) {
  // req.hostname already respects trust proxy. Do not read X-Forwarded-Host
  // from an untrusted hop.
  if (req && req.hostname) return String(req.hostname).trim();
  const raw = (req && typeof req.get === 'function' && req.get('Host')) || '';
  return String(raw).split(',')[0].trim().replace(/:\d+$/, '');
}

/**
 * Origin for absolute QR / handoff URLs when no explicit portal URL is stored.
 * Uses req.secure / trusted proxy data only, and upgrades a stored http://
 * portalPublicUrl to https when the incoming request is HTTPS.
 */
function publicBaseUrl(req, portalPublicUrl) {
  const configured = typeof portalPublicUrl === 'string' ? portalPublicUrl.trim() : '';
  if (configured) {
    try {
      const parsed = new URL(configured);
      const proto = forwardedProto(req);
      if (parsed.protocol === 'http:' && proto === 'https') {
        return `https://${parsed.host}`;
      }
      parsed.pathname = parsed.pathname.replace(/\/+$/, '');
      if (parsed.pathname && parsed.pathname !== '/') {
        throw new Error('not an origin');
      }
      parsed.pathname = '';
      parsed.search = '';
      parsed.hash = '';
      return parsed.toString().replace(/\/$/, '');
    } catch {
      return configured.replace(/\/$/, '');
    }
  }

  const hostHeader = (req && typeof req.get === 'function' && req.get('Host')) || requestHost(req);
  const host = String(hostHeader || '').split(',')[0].trim();
  if (!host) return '';
  return `${forwardedProto(req)}://${host}`;
}

function browserHandoffPath(code) {
  return `/guest/continue/${code}?c=${encodeURIComponent(code)}`;
}

function linkCodePath(linkCode) {
  return `/?linkCode=${encodeURIComponent(linkCode)}`;
}

module.exports = {
  forwardedProto,
  requestHost,
  publicBaseUrl,
  browserHandoffPath,
  linkCodePath
};
