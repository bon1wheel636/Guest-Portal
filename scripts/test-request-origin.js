const assert = require('assert');
const {
  forwardedProto,
  publicBaseUrl,
  browserHandoffPath,
  linkCodePath
} = require('../request-origin');

function mockReq({ protocol = 'http', secure = false, hostname = '', headers = {} } = {}) {
  return {
    protocol,
    secure,
    hostname,
    get(name) {
      const key = Object.keys(headers).find(h => h.toLowerCase() === name.toLowerCase());
      return key ? headers[key] : undefined;
    }
  };
}

function main() {
  assert.strictEqual(forwardedProto(mockReq()), 'http');
  assert.strictEqual(forwardedProto(mockReq({ secure: true, protocol: 'https' })), 'https');
  // Untrusted forwarded headers must not change the scheme by themselves.
  assert.strictEqual(
    forwardedProto(mockReq({ headers: { 'X-Forwarded-Proto': 'https, http' } })),
    'http'
  );

  const httpsProxy = mockReq({
    protocol: 'https',
    secure: true,
    hostname: 'guestportal.example.com',
    headers: {
      Host: 'guestportal.example.com'
    }
  });
  assert.strictEqual(publicBaseUrl(httpsProxy, ''), 'https://guestportal.example.com');

  const upgraded = mockReq({
    protocol: 'https',
    secure: true
  });
  assert.strictEqual(
    publicBaseUrl(upgraded, 'http://192.0.2.50:3000'),
    'https://192.0.2.50:3000'
  );

  assert.strictEqual(
    publicBaseUrl(mockReq({ headers: { Host: '127.0.0.1:3000' } }), 'https://portal.test'),
    'https://portal.test'
  );

  assert.strictEqual(browserHandoffPath('ABCDEF'), '/guest/continue/ABCDEF?c=ABCDEF');
  assert.strictEqual(linkCodePath('12345'), '/?linkCode=12345');

  console.log('request-origin ok');
}

main();
