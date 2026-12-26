# Reverse Proxy and HTTPS Guide

Use a reverse proxy in front of the Guest Portal container. The app should stay on an internal HTTP listener, and the proxy should terminate HTTPS.

## Nginx Proxy Manager

Create a Proxy Host with these generic settings:

### Details

- Domain Names: `guestportal.example.com`
- Scheme: `http`
- Forward Hostname / IP: the Guest Portal LXC IP
- Forward Port: `3000`

New installs listen on `127.0.0.1` only. If Nginx Proxy Manager is on another host, set `listenHost` in `/etc/guest-portal/config.json` to the portal LXC address (example `192.0.2.10`) and set `trustedProxy` to the NPM address (example `192.0.2.8`), then restart `guest-portal`. Restrict TCP 3000 to that proxy.

Nginx Proxy Manager forwards **`X-Forwarded-Proto`** and **`Host`** by default. The proxy must append to `X-Forwarded-For` (`proxy_add_x_forwarded_for`) and must not pass a client-supplied `X-Forwarded-For` value through unchanged, or the UniFi client IP match can be spoofed. Guest Portal trusts only the configured proxy hop (`trustedProxy`, default loopback) so generated links and session cookies match the HTTPS hostname guests use. Use the proxy address or a CIDR of `/16` or stricter for IPv4 and `/32` or stricter for IPv6. Catch-all ranges are refused, and an invalid stored value falls back to loopback-only. You usually do not need a custom header block for those two fields. If downloads or QR links ever show an `http://` origin while the page is `https://`, open **Deployment Status** in admin and confirm **HTTPS detected**; then verify NPM is proxying to port `3000` with HTTPS termination on the proxy host.
- Cache Assets: off
- Block Common Exploits: on
- Websockets Support: on

### SSL

- Request a new SSL certificate.
- Enable Force SSL.
- Enable HTTP/2.
- Enable HSTS after the hostname is stable.
- For internal-only hostnames, use a DNS challenge provider rather than exposing the portal publicly.
- Store DNS provider API tokens in Nginx Proxy Manager only. Do not commit them to this repository.

### Advanced

Use generic hardening headers and an upload body size that matches your guest policy:

```nginx
client_max_body_size 50M;
add_header X-Content-Type-Options nosniff always;
add_header X-Frame-Options DENY always;
add_header Referrer-Policy strict-origin-when-cross-origin always;
add_header Permissions-Policy "camera=(), microphone=(), geolocation=()" always;
```

If your Home Assistant dashboard must frame the portal or the portal must frame another service, revisit `X-Frame-Options` and any Content Security Policy together. Do not loosen framing globally without a specific need.

## Internal DNS

For home deployments, prefer split DNS or an internal DNS override so guest devices resolve the portal hostname to the internal reverse proxy address.

Recommended flow:

1. Public DNS provider proves domain ownership for certificates with DNS challenge.
2. Internal DNS resolves `guestportal.example.com` to the NPM LXC address.
3. NPM forwards to the Guest Portal listener on port `3000`. That listener is `127.0.0.1` when the proxy is on the same host, or the LXC address after `listenHost` is set for a remote proxy.
4. UniFi guest VLAN firewall allows guests to reach DNS and DHCP, plus Nginx Proxy Manager on TCP 443 and 80. Home Assistant is published on that same proxy, so guests do not get a separate path to port 8123. See [UNIFI.md](UNIFI.md).

## Safety checklist

- Keep the Guest Portal LXC off the public internet unless you explicitly need remote access.
- Use HTTPS even for internal guest networks.
- Keep Cloudflare or DNS provider API tokens in NPM secrets/config only.
- Do not store real domains, tokens, or internal IPs in repository files.
- Guest-facing public endpoints live under `/guest/*` (for example `/guest/rooms`, `/guest/background`). Do not require guests to call `/admin-api/*` — some reverse-proxy setups protect that prefix with HTTP Basic Auth.
- Test `/health`, `/`, `/guest/rooms`, `/welcome.html`, `/photo.html`, and a PDF upload after proxy changes.
- In `/admin.html`, open **Deployment Status** and confirm HTTPS is detected from forwarded headers.
- Use **Check Dashboard URLs** to confirm configured Home Assistant dashboard URLs are reachable from the Guest Portal container. The check uses GET. A page or redirect counts as reachable, and a sign-in challenge (401 or 403) still counts as reachable. Method not allowed (405) does not.
- Guest Smart Home uses `/guest/home` on the portal hostname. The container fetches the stored dashboard URL, so Home Assistant only needs to be reachable from the portal LXC. Guests do not need a separate browser path to the Home Assistant hostname.
