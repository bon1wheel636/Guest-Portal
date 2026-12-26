'use strict';

const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { ZipArchive } = require('archiver');

async function zipDirectory(sourceDir, entryName, zipPath) {
  await new Promise((resolve, reject) => {
    const out = fs.createWriteStream(zipPath);
    const archive = new ZipArchive({ zlib: { level: 5 } });
    out.on('close', resolve);
    archive.on('error', reject);
    archive.pipe(out);
    archive.directory(sourceDir, entryName);
    archive.finalize();
  });
}

async function main() {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'gp-zip-'));
  const src = path.join(tmp, 'stay');
  fs.mkdirSync(src);
  fs.writeFileSync(path.join(src, 'photo.jpg'), 'fake-jpeg');
  const zipPath = path.join(tmp, 'stay.zip');
  await zipDirectory(src, 'stay', zipPath);
  const buf = fs.readFileSync(zipPath);
  assert.strictEqual(buf.slice(0, 2).toString(), 'PK');
  assert.ok(buf.includes(Buffer.from('stay/photo.jpg')) || buf.includes(Buffer.from('photo.jpg')));
  fs.rmSync(tmp, { recursive: true, force: true });
  console.log('archiver zip ok');
}

main().catch(err => {
  console.error(err);
  process.exit(1);
});
