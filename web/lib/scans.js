import { execFileSync } from 'node:child_process';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';

// `npm run dev` runs from web/, so the repo root is one level up. Local-only tool: the
// turbopackIgnore comments stop Next tracing the whole repo into a deploy bundle.
const repo = path.resolve(process.cwd(), '..');

/** Where the pipeline writes scans: `npm run process -- ... --out ../../output/X` and its default. */
export const sources = {
  output: path.join(repo, 'output'),
  worker: path.join(repo, 'pipeline', 'worker', 'output'),
};

export const viewerDir = path.join(repo, 'viewer');

/** Resolve a path inside root, or null if it would escape it (../ in a URL). */
export function safeJoin(root, ...parts) {
  const full = path.resolve(root, ...parts);
  return full === root || full.startsWith(root + path.sep) ? full : null;
}

async function readJson(file) {
  try {
    return JSON.parse(await fs.readFile(file, 'utf8'));
  } catch {
    return null;
  }
}

/** One scan folder: its manifest, QC report and files. Null if it has no manifest. */
export async function getScan(source, sku) {
  const root = sources[source];
  const dir = root && safeJoin(root, sku);
  if (!dir) return null;
  const manifest = await readJson(path.join(dir, 'manifest.json'));
  if (!manifest) return null;
  const report = await readJson(path.join(dir, 'report.json'));

  const entries = await fs.readdir(/*turbopackIgnore: true*/ dir, { withFileTypes: true });
  const files = await Promise.all(
    entries
      .filter((e) => e.isFile() && !e.name.startsWith('.'))
      .map(async (e) => ({ name: e.name, bytes: (await fs.stat(path.join(dir, e.name))).size })),
  );
  files.sort((a, b) => a.name.localeCompare(b.name));
  const glbBytes = files.find((f) => f.name === manifest.glb)?.bytes ?? null;

  return {
    source,
    sku,
    manifest,
    report,
    files,
    glbBytes,
    dir,
    updatedAt: manifest.updatedAt ?? (await fs.stat(/*turbopackIgnore: true*/ dir)).mtime.toISOString(),
    // URL prefix the files route serves this folder under.
    base: `/files/${source}/${encodeURIComponent(sku)}`,
  };
}

export async function listScans() {
  const scans = [];
  for (const [source, root] of Object.entries(sources)) {
    const names = await fs.readdir(root).catch(() => []);
    for (const name of names) {
      const scan = await getScan(source, name);
      if (scan) scans.push(scan);
    }
  }
  return scans.sort((a, b) => b.updatedAt.localeCompare(a.updatedAt));
}

/**
 * The Mac's Bonjour name ("MacBook-Air.local"). Phones on the same Wi-Fi resolve it whatever IP the
 * Mac has, so links and the app's saved address survive the Mac switching networks.
 */
export function localHost() {
  try {
    const name = execFileSync('scutil', ['--get', 'LocalHostName'], { encoding: 'utf8', timeout: 2000 }).trim();
    if (name) return `${name}.local`;
  } catch { /* not macOS */ }
  return lanAddress();
}

/** This Mac's current Wi-Fi IP (changes when the Mac moves between networks). */
export function lanAddress() {
  for (const list of Object.values(os.networkInterfaces())) {
    for (const a of list ?? []) {
      if (a.family === 'IPv4' && !a.internal) return a.address;
    }
  }
  return null;
}

export const MAX_NAME = 120;

function scanDir(source, sku) {
  const root = sources[source];
  return root ? safeJoin(root, sku) : null;
}

async function updateManifest(source, sku, changes) {
  const dir = scanDir(source, sku);
  const file = dir && path.join(dir, 'manifest.json');
  const manifest = file && (await readJson(file));
  if (!manifest) return false;
  Object.assign(manifest, changes, { updatedAt: new Date().toISOString() });
  await fs.writeFile(file, JSON.stringify(manifest, null, 2));
  return true;
}

/** Change the product name shown in the viewer. The folder (SKU) stays, so links keep working. */
export function renameScan(source, sku, name) {
  return updateManifest(source, sku, { name });
}

// Same rules as LIGHTING in viewer/viewer.js.
const LIGHTING_RULES = {
  environment: (v) => ['neutral', 'legacy'].includes(v),
  exposure: (v) => typeof v === 'number' && v >= 0.2 && v <= 3,
  shadowIntensity: (v) => typeof v === 'number' && v >= 0 && v <= 1,
  shadowSoftness: (v) => typeof v === 'number' && v >= 0 && v <= 1,
  toneMapping: (v) => ['neutral', 'aces', 'agx'].includes(v),
};

/** Valid lighting object, or null if anything in it is unknown or out of range. */
export function cleanLighting(input) {
  if (!input || typeof input !== 'object' || Array.isArray(input)) return null;
  const out = {};
  for (const [key, value] of Object.entries(input)) {
    if (!LIGHTING_RULES[key]?.(value)) return null;
    out[key] = typeof value === 'number' ? Math.round(value * 100) / 100 : value;
  }
  return out;
}

/** Save the lighting shoppers see (null goes back to the viewer's defaults). */
export function setScanLighting(source, sku, lighting) {
  return updateManifest(source, sku, { lighting });
}

/** Delete a scan's output folder. Only folders with a manifest, so nothing else can be removed. */
export async function deleteScan(source, sku) {
  const dir = scanDir(source, sku);
  if (!dir || dir === sources[source] || !(await readJson(path.join(dir, 'manifest.json')))) return false;
  await fs.rm(dir, { recursive: true, force: true });
  return true;
}

const PNG_SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
export const MAX_THUMBNAIL_BYTES = 8 * 1024 * 1024;

/**
 * Save the lit product shot (a PNG from the viewer's scanforgeSnapshot) as thumbnail.png. `orbit`
 * remembers a camera angle someone chose, so later lighting changes reshoot from the same angle;
 * undefined keeps the previous one, null clears it.
 */
export async function setThumbnail(source, sku, png, orbit) {
  if (!png.subarray(0, 8).equals(PNG_SIGNATURE)) return 'not-png';
  const dir = scanDir(source, sku);
  if (!dir || !(await readJson(path.join(dir, 'manifest.json')))) return 'not-found';
  await fs.writeFile(path.join(dir, 'thumbnail.png'), png);
  const changes = { thumbnail: 'thumbnail.png' };
  if (orbit !== undefined) changes.thumbnailOrbit = orbit;
  await updateManifest(source, sku, changes);
  return 'ok';
}
