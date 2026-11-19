import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { after, test } from 'node:test';
import { resolveCapture } from '../src/capture.js';
import { run } from '../src/run.js';

const tmp = await fs.mkdtemp(path.join(os.tmpdir(), 'scanforge-capture-test-'));
after(() => fs.rm(tmp, { recursive: true, force: true }));

/** A capture folder shaped like the iOS app's: Images/ + capture.json. */
async function makeAppCapture(name) {
  const folder = path.join(tmp, name);
  await fs.mkdir(path.join(folder, 'Images'), { recursive: true });
  await fs.writeFile(path.join(folder, 'Images', 'IMG_0001.HEIC'), 'x');
  await fs.writeFile(path.join(folder, 'capture.json'), JSON.stringify({ shots: 1, passes: 2, device: { hasLiDAR: true } }));
  return folder;
}

test('resolveCapture passes a plain photos folder through', async () => {
  const folder = path.join(tmp, 'photos');
  await fs.mkdir(folder);
  assert.deepEqual(await resolveCapture(folder), { imagesDir: folder, metadata: null });
});

test('resolveCapture finds Images/ and capture.json in an app capture folder', async () => {
  const folder = await makeAppCapture('Capture-folder');
  const { imagesDir, metadata } = await resolveCapture(folder);
  assert.equal(imagesDir, path.join(folder, 'Images'));
  assert.equal(metadata.passes, 2);
});

test('resolveCapture unzips an AirDropped app capture', { skip: process.platform !== 'darwin' && 'needs ditto (macOS)' }, async () => {
  const folder = await makeAppCapture('Capture-zip');
  const zip = path.join(tmp, 'Capture-zip.zip');
  // Same layout as NSFileCoordinator's .forUploading zip: one top-level folder.
  await run('ditto', ['-c', '-k', '--keepParent', folder, zip]);
  const { imagesDir, metadata } = await resolveCapture(zip);
  assert.ok(imagesDir.endsWith(path.join('Capture-zip', 'Images')), imagesDir);
  assert.deepEqual(await fs.readdir(imagesDir), ['IMG_0001.HEIC']);
  assert.equal(metadata.device.hasLiDAR, true);
});
