'use strict';

const assert = require('assert');
const fs = require('fs');
const path = require('path');

const root = path.join(__dirname, '..');
const prompts = fs.readFileSync(path.join(root, 'scripts/setup-prompts.sh'), 'utf8');
const setup = fs.readFileSync(path.join(root, 'setup.sh'), 'utf8');
const template = JSON.parse(fs.readFileSync(path.join(root, 'config.template.json'), 'utf8'));

for (const key of ['listenHost', 'trustedProxy', 'requireVerifiedUnifiClient', 'unifiTlsInsecure']) {
  assert.ok(Object.prototype.hasOwnProperty.call(template, key), key);
}
assert.strictEqual(template.listenHost, '127.0.0.1');
assert.strictEqual(template.trustedProxy, 'loopback');
assert.strictEqual(template.requireVerifiedUnifiClient, true);
assert.strictEqual(template.unifiTlsInsecure, false);

assert.match(prompts, /listenHost: '127\.0\.0\.1'/);
assert.match(prompts, /trustedProxy: 'loopback'/);
assert.match(prompts, /requireVerifiedUnifiClient: true/);
assert.match(prompts, /unifiTlsInsecure: false/);
assert.match(prompts, /if \(created\)/);
assert.doesNotMatch(prompts, /if \(!config\.listenHost\) config\.listenHost/);

assert.match(setup, /listenHost:\\"127\.0\.0\.1\\"/);
assert.match(setup, /if\(created\)\{c\.listenHost/);
assert.doesNotMatch(setup, /if\(!c\.listenHost\)c\.listenHost/);
assert.match(fs.readFileSync(path.join(root, 'install.sh'), 'utf8'), /setup\.sh SHA-256 does not match MANIFEST\.md/);
assert.match(fs.readFileSync(path.join(root, 'install.sh'), 'utf8'), /BRANCH="\$\{GUEST_PORTAL_BRANCH:-v1\.5\.0\}"/);
const server = fs.readFileSync(path.join(root, 'server.js'), 'utf8');
assert.match(server, /getGuestSession\(guestTokenFromRequest\(req\)\)/);
assert.doesNotMatch(server, /hasGuestHeader/);
assert.match(server, /Password must be at least 12 characters/);
assert.match(server, /dummyAdminHash/);
assert.match(server, /login-failures\.json/);

console.log('new install config ok');
