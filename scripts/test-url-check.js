const http = require('http');
const assert = require('assert');
const { checkUrlReachability, reachabilityFromStatus } = require('../url-check');

function listen(handler) {
  const server = http.createServer(handler);
  return new Promise(resolve => {
    server.listen(0, '127.0.0.1', () => resolve(server));
  });
}

async function main() {
  assert.strictEqual(reachabilityFromStatus(405).reachable, false);
  assert.strictEqual(reachabilityFromStatus(404).reachable, false);
  assert.strictEqual(reachabilityFromStatus(500).reachable, false);
  assert.strictEqual(reachabilityFromStatus(200).reachable, true);
  assert.strictEqual(reachabilityFromStatus(302).reachable, true);
  assert.strictEqual(reachabilityFromStatus(401).authRequired, true);
  assert.strictEqual(reachabilityFromStatus(403).authRequired, true);

  const seen = [];
  const server = await listen((req, res) => {
    seen.push({ method: req.method, url: req.url });
    if (req.url === '/dashboard') {
      if (req.method === 'HEAD') {
        res.writeHead(405, { Allow: 'GET' });
        res.end();
        return;
      }
      res.writeHead(200, { 'Content-Type': 'text/html' });
      res.end('<html>dashboard</html>');
      return;
    }
    if (req.url === '/login') {
      res.writeHead(401);
      res.end('sign in');
      return;
    }
    if (req.url === '/missing') {
      res.writeHead(404);
      res.end('missing');
      return;
    }
    res.writeHead(405, { Allow: 'POST' });
    res.end();
  });

  const base = `http://127.0.0.1:${server.address().port}`;
  const blocked = await checkUrlReachability(`${base}/dashboard`, {
    rooms: [{ dashboardUrl: `${base}/dashboard` }]
  });
  assert.strictEqual(blocked.reachable, false);
  assert.match(blocked.error, /Loopback and link-local/);

  const allowed = new Set(['https://hass.example']);
  const offList = await checkUrlReachability('https://evil.example/dash', { allowedOrigins: allowed });
  assert.strictEqual(offList.reachable, false);
  assert.match(offList.error, /allowlist/);

  const empty = await checkUrlReachability('');
  assert.strictEqual(empty.checked, false);

  const badScheme = await checkUrlReachability('ftp://files.example/dash', {
    rooms: [{ dashboardUrl: 'https://hass.example/dash' }]
  });
  assert.strictEqual(badScheme.reachable, false);
  assert.match(badScheme.error, /http or https/);

  const linkLocal = await checkUrlReachability('http://169.254.1.1/dash', {
    rooms: [{ dashboardUrl: 'http://169.254.1.1/dash' }]
  });
  assert.strictEqual(linkLocal.reachable, false);

  await new Promise(resolve => server.close(resolve));
  console.log('url check ok');
}

main().catch(err => {
  console.error(err);
  process.exit(1);
});
