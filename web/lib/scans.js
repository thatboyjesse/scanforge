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

/** This Mac's Wi-Fi address, for links a phone on the same network can open. */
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

/** Change the product name shown in the viewer. The folder (SKU) stays, so links keep working. */
export async function renameScan(source, sku, name) {
  const dir = scanDir(source, sku);
  const file = dir && path.join(dir, 'manifest.json');
  const manifest = file && (await readJson(file));
  if (!manifest) return false;
  manifest.name = name;
  manifest.updatedAt = new Date().toISOString();
  await fs.writeFile(file, JSON.stringify(manifest, null, 2));
  return true;
}

/** Delete a scan's output folder. Only folders with a manifest, so nothing else can be removed. */
export async function deleteScan(source, sku) {
  const dir = scanDir(source, sku);
  if (!dir || dir === sources[source] || !(await readJson(path.join(dir, 'manifest.json')))) return false;
  await fs.rm(dir, { recursive: true, force: true });
  return true;
}
