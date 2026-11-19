// TEMPORARY: phone -> Mac over Wi-Fi until real uploads (Supabase storage + queue) exist.
// The iOS app POSTs a zip (model.usdz + capture.json) to /api/uploads; we unzip it into
// uploads/<id>/ and run the normal pipeline on the phone's model (`--device-model`), which writes
// output/<id>/ for the bench. No auth: only run this on a network you trust.
import { execFile, spawn } from 'node:child_process';
import { createWriteStream } from 'node:fs';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { promisify } from 'node:util';
import { sources } from './scans.js';

const repo = path.resolve(process.cwd(), '..');
export const uploadsDir = path.join(repo, 'uploads');
const workerDir = path.join(repo, 'pipeline', 'worker');
const MAX_BYTES = 300 * 1024 * 1024;

export const validId = (id) => typeof id === 'string' && /^[\w-]{1,80}$/.test(id);

async function readStatus(id) {
  try {
    return JSON.parse(await fs.readFile(path.join(uploadsDir, id, 'status.json'), 'utf8'));
  } catch {
    return null;
  }
}

async function writeStatus(id, status) {
  await fs.writeFile(path.join(uploadsDir, id, 'status.json'), JSON.stringify(status, null, 2));
}

export async function listUploads() {
  const names = await fs.readdir(/*turbopackIgnore: true*/ uploadsDir).catch(() => []);
  const all = await Promise.all(names.filter(validId).map(async (id) => ({ id, ...(await readStatus(id)) })));
  return all.filter((u) => u.state).sort((a, b) => b.receivedAt.localeCompare(a.receivedAt));
}

/** Last lines of the pipeline log, for failed uploads. */
export async function logTail(id, lines = 12) {
  const text = await fs.readFile(path.join(uploadsDir, id, 'process.log'), 'utf8').catch(() => '');
  return text.trimEnd().split('\n').slice(-lines).join('\n');
}

/** Save the zip from the request body, unpack it and start the pipeline. */
export async function receiveUpload(id, request) {
  const current = await readStatus(id);
  if (current?.state === 'processing') return { status: 409, body: { error: 'Already processing this capture.' } };

  const length = Number(request.headers.get('content-length') ?? 0);
  if (length > MAX_BYTES) return { status: 413, body: { error: 'Upload too large.' } };
  if (!request.body) return { status: 400, body: { error: 'Empty upload.' } };

  const dir = path.join(uploadsDir, id);
  await fs.rm(dir, { recursive: true, force: true });
  await fs.mkdir(dir, { recursive: true });
  const zip = path.join(dir, 'upload.zip');
  await pipeline(Readable.fromWeb(request.body), createWriteStream(zip));

  // The app zips a folder named <id> holding model.usdz and capture.json.
  const unpacked = path.join(dir, 'files');
  try {
    await promisify(execFile)('ditto', ['-x', '-k', zip, unpacked]);
  } catch {
    return { status: 400, body: { error: 'Not a valid zip.' } };
  }
  const model = await findFile(unpacked, 'model.usdz');
  if (!model) return { status: 400, body: { error: 'The upload has no model.usdz.' } };
  const metaFile = await findFile(unpacked, 'capture.json');
  const capture = metaFile ? JSON.parse(await fs.readFile(metaFile, 'utf8').catch(() => 'null')) : null;

  const status = {
    state: 'processing',
    receivedAt: new Date().toISOString(),
    bytes: (await fs.stat(zip)).size,
    device: capture?.device?.model ?? null,
    photos: capture?.shots ?? null,
    onDeviceSeconds: capture?.onDevice?.seconds ?? null,
  };
  await writeStatus(id, status);
  startPipeline(id, model, status);
  return { status: 202, body: { ok: true, id, state: 'processing' } };
}

async function findFile(dir, name) {
  const entries = await fs.readdir(dir, { recursive: true, withFileTypes: true }).catch(() => []);
  const hit = entries.find((e) => e.isFile() && e.name === name && !e.parentPath.includes('__MACOSX'));
  return hit ? path.join(hit.parentPath, hit.name) : null;
}

function startPipeline(id, model, status) {
  const out = path.join(sources.output, id);
  const log = createWriteStream(path.join(uploadsDir, id, 'process.log'));
  const child = spawn(process.execPath, ['src/cli.js', '--device-model', model, '--sku', id, '--out', out], {
    cwd: workerDir,
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  child.stdout.pipe(log, { end: false });
  child.stderr.pipe(log, { end: false });
  child.on('close', async (code) => {
    log.end();
    // cli.js exits 3 when the model was built but failed QC.
    const state = code === 0 ? 'done' : code === 3 ? 'qc-failed' : 'failed';
    await writeStatus(id, { ...status, state, exitCode: code, finishedAt: new Date().toISOString() });
  });
}

export const macName = () => os.hostname().replace(/\.local$/, '');
