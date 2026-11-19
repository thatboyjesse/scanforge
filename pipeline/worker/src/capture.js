import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { run } from './run.js';

const exists = (p) => fs.stat(p).then(() => true, () => false);

/**
 * Find the photos folder in what the user passed: a plain folder of photos, a capture folder
 * from the iOS app (photos in `Images/`, plus `capture.json`), or that capture zipped for
 * AirDrop. Returns { imagesDir, metadata } where metadata is the app's capture.json, if any.
 */
export async function resolveCapture(input) {
  let folder = input;
  if (input.toLowerCase().endsWith('.zip')) {
    folder = await fs.mkdtemp(path.join(os.tmpdir(), 'scanforge-capture-'));
    await run('ditto', ['-x', '-k', input, folder]);
    // The app zips the capture folder itself, so the zip holds one top-level folder.
    const entries = (await fs.readdir(folder, { withFileTypes: true })).filter((e) => !e.name.startsWith('.') && e.name !== '__MACOSX');
    if (entries.length === 1 && entries[0].isDirectory()) folder = path.join(folder, entries[0].name);
  }

  const images = path.join(folder, 'Images');
  if (!(await exists(images))) return { imagesDir: folder, metadata: null };

  const metaPath = path.join(folder, 'capture.json');
  const metadata = (await exists(metaPath)) ? JSON.parse(await fs.readFile(metaPath, 'utf8')) : null;
  return { imagesDir: images, metadata };
}
