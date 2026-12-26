'use strict';

const assert = require('assert');
const express = require('express');
const proxyaddr = require('proxy-addr');
const fs = require('fs');
const os = require('os');
const path = require('path');
const {
  csvEscape,
  validateEventName,
  listenHostFromConfig,
  trustProxySetting,
  normalizeTrustedProxy,
  trustedProxyStartupWarning,
  expressCanCompileTrustedProxy,
  hostnameLooksBlocked,
  clientIpMatches,
  signUnifiClientCookie,
  verifyUnifiClientCookie,
  tokensMatch,
  corsOriginAllowed,
  securityHeaders,
  tightenSecretPermissions,
  ensureSetupToken,
  readSetupToken,
  deleteSetupToken
} = require('../security-helpers');
const { tlsRequestOptions, normalizeFingerprint } = require('../unifi-api');

function main() {
  assert.strictEqual(csvEscape('=1+1'), "'=1+1");
  assert.strictEqual(csvEscape('+cmd'), "'+cmd");
  assert.strictEqual(csvEscape('hello'), 'hello');
  assert.strictEqual(csvEscape('a,b'), '"a,b"');

  assert.strictEqual(validateEventName('Birthday Party'), null);
  assert.ok(validateEventName('<script>'));
  assert.ok(validateEventName(''));

  assert.strictEqual(listenHostFromConfig({}), '127.0.0.1');
  assert.strictEqual(listenHostFromConfig({ listenHost: '192.0.2.10' }), '192.0.2.10');
  assert.strictEqual(listenHostFromConfig({ adminHash: 'already-configured' }), '0.0.0.0');
  assert.strictEqual(trustProxySetting({}), 'loopback');
  assert.strictEqual(trustProxySetting({ trustedProxy: '192.0.2.8' }), '192.0.2.8');
  assert.strictEqual(trustProxySetting({ trustedProxy: '::ffff:0.0.0.0/96' }), 'loopback');
  assert.strictEqual(trustProxySetting({ trustedProxy: '0.0.0.0' }), 'loopback');
  assert.ok(trustedProxyStartupWarning({ trustedProxy: '::/0' }).includes('trusting loopback only'));
  assert.strictEqual(trustedProxyStartupWarning({ trustedProxy: '192.0.2.8' }), '');
  assert.strictEqual(normalizeTrustedProxy('192.0.2.8,2001:db8::8').ok, true);
  assert.strictEqual(normalizeTrustedProxy('::ffff:0.0.0.0/96').ok, false);
  assert.strictEqual(normalizeTrustedProxy('::FFFF:0.0.0.0/96').ok, false);
  assert.strictEqual(normalizeTrustedProxy('::0.0.0.0/96').ok, false);
  assert.strictEqual(normalizeTrustedProxy('192.0.2.8,::0.0.0.0/96').ok, false);
  assert.strictEqual(normalizeTrustedProxy('::ffff:0.0.0.0/96,2001:db8::8').ok, false);
  assert.strictEqual(normalizeTrustedProxy('::ffff:0.0.0.0').ok, false);
  assert.strictEqual(normalizeTrustedProxy('2001:db8::8%eth0').ok, false);
  assert.strictEqual(normalizeTrustedProxy('2001:db8::/32').ok, true);
  assert.strictEqual(normalizeTrustedProxy('192.0.2.0/16').ok, true);
  assert.strictEqual(normalizeTrustedProxy('::ffff:192.0.2.0/97').ok, false);
  assert.strictEqual(normalizeTrustedProxy('::ffff:192.0.2.8').value, '192.0.2.8');
  assert.strictEqual(normalizeTrustedProxy('::ffff:192.0.2.0/112').value, '192.0.2.0/16');
  assert.strictEqual(normalizeTrustedProxy('::ffff:0:0:0:0/96').ok, false);
  assert.strictEqual(normalizeTrustedProxy('0:0:ffff::/96').ok, false);
  assert.strictEqual(normalizeTrustedProxy('::1').value, '::1');
  assert.strictEqual(normalizeTrustedProxy('::').ok, false);

  const embeddings = [
    ['mapped', '::ffff:'],
    ['compat', '::'],
    ['siit', '::ffff:0:']
  ];
  for (const [label, prefixText] of embeddings) {
    for (let length = 96; length <= 128; length += 1) {
      const input = `${prefixText}192.0.2.8/${length}`;
      const result = normalizeTrustedProxy(input);
      const ipv4Prefix = length - 96;
      const shouldAccept = length > 96 && ipv4Prefix >= 16;
      assert.strictEqual(result.ok, shouldAccept, `${label} ${input}`);
      if (shouldAccept) {
        const expected = ipv4Prefix === 32 ? '192.0.2.8' : `192.0.2.8/${ipv4Prefix}`;
        assert.strictEqual(result.value, expected, `${label} canonical ${input}`);
        const trust = proxyaddr.compile(result.value.split(','));
        assert.strictEqual(trust('198.51.100.9', 0), false, `${label} outside ${input}`);
        assert.strictEqual(trust('::ffff:198.51.100.9', 0), false, `${label} mapped outside ${input}`);
        assert.strictEqual(trust('192.0.2.8', 0), true, `${label} inside ${input}`);
      }
    }
  }
  assert.strictEqual(expressCanCompileTrustedProxy('192.0.2.8'), true);
  assert.strictEqual(expressCanCompileTrustedProxy('::0.0.0.0/96'), false);
  assert.strictEqual(trustProxySetting({ trustedProxy: '::0.0.0.0/96' }), 'loopback');
  const trustApp = express();
  assert.doesNotThrow(() => trustApp.set('trust proxy', trustProxySetting({ trustedProxy: '::0.0.0.0/96' })));
  assert.doesNotThrow(() => trustApp.set('trust proxy', trustProxySetting({ trustedProxy: 'not-a-proxy' })));

  assert.strictEqual(hostnameLooksBlocked('127.0.0.1'), true);
  assert.strictEqual(hostnameLooksBlocked('localhost'), true);
  assert.strictEqual(hostnameLooksBlocked('169.254.1.1'), true);
  assert.strictEqual(hostnameLooksBlocked('hass.example'), false);
  assert.strictEqual(hostnameLooksBlocked('192.0.2.10'), false);
  assert.strictEqual(hostnameLooksBlocked('64:ff9b::c000:20a'), false);
  assert.strictEqual(hostnameLooksBlocked('2001:db8::7f00:1'), false);

  const blockedHosts = [
    '127.0.0.2',
    '2130706434',
    '0.0.0.0',
    '::',
    '[::]',
    '::ffff:127.0.0.1',
    '[::ffff:127.0.0.1]',
    '::ffff:7f00:1',
    '[::ffff:7f00:1]',
    '::ffff:a9fe:a9fe',
    '[::ffff:a9fe:a9fe]',
    'fe90::1',
    '[fe90::1]',
    'febf::1',
    '[febf::1]',
    '::7f00:1',
    '[::7f00:1]',
    '::ffff:0:7f00:1',
    '[::ffff:0:7f00:1]',
    '64:ff9b::7f00:1',
    '[64:ff9b::7f00:1]',
    '2002:7f00:1::',
    '[2002:7f00:1::]',
    '2002:a9fe:a9fe::',
    '[2002:a9fe:a9fe::]',
    '64:ff9b:1:7f00:0:100::',
    '[64:ff9b:1:7f00:0:100::]',
    '0:0:0:0:ffff:0:7f00:1',
    '::ffff:0:0:0:7f00:1',
    '[::ffff:0:0:0:7f00:1]',
    '2001:0:0:0:0:0:80ff:fffe'
  ];
  for (const host of blockedHosts) {
    assert.strictEqual(hostnameLooksBlocked(host), true, host);
  }

  assert.strictEqual(clientIpMatches('127.0.0.1', '::ffff:127.0.0.1'), true);
  assert.strictEqual(clientIpMatches('127.0.0.1', '192.0.2.50'), false);
  assert.strictEqual(clientIpMatches('127.0.0.1', ''), false);

  const secret = 'a'.repeat(64);
  const cookie = signUnifiClientCookie(secret, 'aa:bb:cc:dd:ee:ff', Date.now() + 60000);
  assert.strictEqual(verifyUnifiClientCookie(secret, cookie).mac, 'aa:bb:cc:dd:ee:ff');
  assert.strictEqual(verifyUnifiClientCookie(secret, cookie + 'x'), null);
  assert.strictEqual(verifyUnifiClientCookie('other', cookie), null);

  assert.strictEqual(tokensMatch('abc', 'abc'), true);
  assert.strictEqual(tokensMatch('abc', 'abd'), false);

  assert.strictEqual(corsOriginAllowed('https://portal.example', 'https://portal.example'), true);
  assert.strictEqual(corsOriginAllowed('https://evil.example', 'https://portal.example'), false);
  assert.strictEqual(corsOriginAllowed('https://portal.example', ''), false);

  const headers = securityHeaders({ secure: true });
  assert.ok(headers['Content-Security-Policy'].includes("default-src 'self'"));
  assert.ok(headers['Content-Security-Policy'].includes("script-src 'self'"));
  assert.ok(!headers['Content-Security-Policy'].includes("script-src 'self' 'unsafe-inline'"));
  assert.ok(headers['Content-Security-Policy'].includes("style-src 'self'"));
  assert.ok(!headers['Content-Security-Policy'].includes("unsafe-inline"));
  assert.ok(headers['Strict-Transport-Security']);
  assert.ok(!securityHeaders({ secure: false })['Strict-Transport-Security']);

  const verified = tlsRequestOptions({ tlsInsecure: false });
  assert.strictEqual(verified.rejectUnauthorized, true);
  const pinned = tlsRequestOptions({
    tlsInsecure: false,
    tlsFingerprint: 'aa'.repeat(32)
  });
  assert.strictEqual(pinned.rejectUnauthorized, false);
  assert.strictEqual(pinned.pinned, 'aa'.repeat(32));
  const pinnedInsecure = tlsRequestOptions({
    tlsInsecure: true,
    tlsFingerprint: 'bb'.repeat(32)
  });
  assert.strictEqual(pinnedInsecure.pinned, 'bb'.repeat(32));
  assert.throws(() => normalizeFingerprint('abcd'), /SHA-256/);

  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'gp-sec-'));
  fs.writeFileSync(path.join(tmp, 'config.json'), '{}', { mode: 0o644 });
  tightenSecretPermissions(tmp);
  assert.strictEqual(fs.statSync(tmp).mode & 0o777, 0o700);
  assert.strictEqual(fs.statSync(path.join(tmp, 'config.json')).mode & 0o777, 0o600);
  const token = ensureSetupToken(tmp);
  assert.ok(token.length >= 32);
  assert.strictEqual(readSetupToken(tmp), token);
  assert.strictEqual(fs.statSync(path.join(tmp, 'setup-token')).mode & 0o777, 0o600);
  deleteSetupToken(tmp);
  assert.strictEqual(readSetupToken(tmp), '');
  fs.rmSync(tmp, { recursive: true, force: true });

  console.log('security helpers ok');
}

main();
