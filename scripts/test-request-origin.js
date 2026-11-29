const assert = require('assert');
const {
  forwardedProto,
  publicBaseUrl,
  browserHandoffPath,
  linkCodePath
} = require('../request-origin');

function mockReq({ protocol = 'http', headers = {} } = {}) {
  return {
    protocol,
    get(name) {
      const key = Object.keys(headers).find(h => h.toLowerCase() === name.toLowerCase());
      return key ? headers[key] : undefined;
    }
  };
}

function main() {
  assert.strictEqual(forwardedProto(mockReq()), 'http');
  assert.strictEqual(
    forwardedProto(mockReq({ headers: { 'X-Forwarded-Proto': 'https, http' } })),
    'https'
  );

  const httpsProxy = mockReq({
    protocol: 'http',
    headers: {
      Host: 'guestportal.example.com',
      'X-Forwarded-Proto': 'https',
      'X-Forwarded-Host': 'guestportal.example.com'
    }
  });
  assert.strictEqual(publicBaseUrl(httpsProxy, ''), 'https://guestportal.example.com');

  const upgraded = mockReq({
    protocol: 'http',
    headers: { 'X-Forwarded-Proto': 'https' }
  });
  assert.strictEqual(
    publicBaseUrl(upgraded, 'http://192.168.1.50:3000'),
    'https://192.168.1.50:3000'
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