// Request scheme/host helpers for reverse-proxy deployments (e.g. Nginx Proxy Manager).
// Extracted for unit tests; server.js is the production consumer.

function forwardedProto(req) {
  const raw =
    (req && typeof req.get === 'function' && req.get('X-Forwarded-Proto')) ||
    (req && req.protocol) ||
    'http';
  return String(raw).split(',')[0].trim().toLowerCase();
}

function requestHost(req) {
  const raw =
    (req && typeof req.get === 'function' && (req.get('X-Forwarded-Host') || req.get('Host'))) || '';
  return String(raw).split(',')[0].trim();
}

/**
 * Origin for absolute QR / handoff URLs when no explicit portal URL is stored.
 * Honors X-Forwarded-* when Express trust proxy is enabled, and upgrades a stored
 * http:// portalPublicUrl to https when the incoming request is HTTPS (common when
 * the admin saved the internal Node listener URL but guests use the public hostname).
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

  const host = requestHost(req);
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