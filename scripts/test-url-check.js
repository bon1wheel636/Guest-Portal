const dns = require('dns').promises;
const http = require('http');
const assert = require('assert');
const { checkUrlReachability, reachabilityFromStatus, assertUrlAllowed } = require('../url-check');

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

  const bypasses = [
    'http://127.0.0.2/dash',
    'http://2130706434/dash',
    'http://0.0.0.0/dash',
    'http://[::]/dash',
    'http://[::ffff:127.0.0.1]/dash',
    'http://[::ffff:7f00:1]/dash',
    'http://[::ffff:a9fe:a9fe]/dash',
    'http://[fe90::1]/dash',
    'http://[febf::1]/dash',
    'http://[::7f00:1]/dash',
    'http://[::ffff:0:7f00:1]/dash',
    'http://[64:ff9b::7f00:1]/dash',
    'http://[2002:7f00:1::]/dash',
    'http://[2002:a9fe:a9fe::]/dash',
    'http://[64:ff9b:1:7f00:0:100::]/dash',
    'http://[0:0:0:0:ffff:0:7f00:1]/dash',
    'http://[2001:0:0:0:0:0:80ff:fffe]/dash'
  ];
  for (const rawUrl of bypasses) {
    const result = await assertUrlAllowed(rawUrl, new Set([new URL(rawUrl).origin]));
    assert.strictEqual(result.ok, false, rawUrl);
    assert.match(result.error, /Loopback and link-local/);
  }

  const documented = await assertUrlAllowed('http://192.0.2.10/dash', new Set(['http://192.0.2.10']));
  assert.strictEqual(documented.ok, true);

  await new Promise(resolve => server.close(resolve));
  await testPinnedConnect();
  console.log('url check ok');
}

function localUnblockedAddress() {
  const os = require('os');
  for (const entries of Object.values(os.networkInterfaces())) {
    for (const entry of entries || []) {
      if (entry.family === 'IPv4' && !entry.internal && !entry.address.startsWith('127.') && !entry.address.startsWith('169.254.')) {
        return entry.address;
      }
    }
  }
  return '';
}

async function testPinnedConnect() {
  const address = localUnblockedAddress();
  assert.ok(address, 'need a non-loopback IPv4 address to test DNS pin');
  const seen = [];
  const pinnedServer = http.createServer((req, res) => {
    seen.push({
      host: req.headers.host,
      local: req.socket.localAddress
    });
    res.writeHead(200, { 'Content-Type': 'text/html' });
    res.end('<html>dashboard</html>');
  });
  await new Promise(resolve => pinnedServer.listen(0, address, resolve));
  const port = pinnedServer.address().port;
  const originalLookup = dns.lookup;
  let lookups = 0;
  dns.lookup = async (hostname, options) => {
    if (hostname === 'dash.example') {
      lookups += 1;
      // First answer is the validated address. A later lookup would rebind to loopback.
      const chosen = lookups === 1 ? address : '127.0.0.1';
      if (options && options.all) return [{ address: chosen, family: 4 }];
      return { address: chosen, family: 4 };
    }
    return originalLookup(hostname, options);
  };
  try {
    const origin = `http://dash.example:${port}`;
    const result = await checkUrlReachability(`${origin}/dashboard`, {
      allowedOrigins: new Set([origin])
    });
    assert.strictEqual(result.reachable, true, result.error || 'pinned dashboard check');
    assert.strictEqual(lookups, 1, 'connect must reuse the validated lookup');
    assert.strictEqual(seen.length, 1);
    assert.strictEqual(seen[0].host, `dash.example:${port}`);
    assert.ok(seen[0].local === address || seen[0].local === `::ffff:${address}`);
  } finally {
    dns.lookup = originalLookup;
    await new Promise(resolve => pinnedServer.close(resolve));
  }
}

main().catch(err => {
  console.error(err);
  process.exit(1);
});
