// TEMPORARY: phone -> Mac over Wi-Fi until real uploads (Supabase storage + queue) exist.
// The iOS app POSTs a zip to /api/uploads; we unzip it into uploads/<id>/ and run the normal
// pipeline, which writes output/<id>/ for the bench. Two kinds:
//   kind=model   model.usdz + capture.json, built on the phone -> cleanup only (`--device-model`)
//   kind=photos  the capture folder (Images/ + capture.json), not built -> full Mac reconstruction
// No auth: only run this on a network you trust.
import { execFile, spawn } from 'node:child_process';
import { createWriteStream } from 'node:fs';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { promisify } from 'node:util';
import { cleanLighting, setScanLighting, sources } from './scans.js';

const repo = path.resolve(process.cwd(), '..');
export const uploadsDir = path.join(repo, 'uploads');
const workerDir = path.join(repo, 'pipeline', 'worker');
const MAX_BYTES = 1024 * 1024 * 1024; // a few hundred HEIC photos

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
  const all = await Promise.all(names.filter(validId).map(async (id) => {
    const status = await readStatus(id);
    if (status?.state !== 'processing') return { id, ...status };
    const log = await fs.readFile(path.join(uploadsDir, id, 'process.log'), 'utf8').catch(() => '');
    return { id, ...status, ...progressFromLog(log, status.kind) };
  }));
  return all.filter((u) => u.state).sort((a, b) => b.receivedAt.localeCompare(a.receivedAt));
}

/**
 * Where a running pipeline is, from the lines cli.js prints: { stage, progress (0..1) }.
 * Apple's reconstruction dominates a photo upload; a phone model only runs the later steps.
 */
export function progressFromLog(log, kind) {
  const steps = kind === 'photos'
    ? { reconstruct: [0, 0.75], blender: [0.75, 0.9], optimise: [0.9, 0.98] }
    : { reconstruct: [0, 0], blender: [0.05, 0.75], optimise: [0.75, 0.98] };
  const at = ([from]) => from;
  if (/Quality check/.test(log)) return { stage: 'Checking quality', progress: 0.99 };
  if (/Optimising GLB/.test(log)) return { stage: 'Compressing for the web', progress: at(steps.optimise) };
  if (/Cleaning up in Blender/.test(log)) return { stage: 'Cleaning up in Blender', progress: at(steps.blender) };
  if (kind === 'photos') {
    const pcts = [...log.matchAll(/reconstruction (\d+)%/g)].map((m) => Number(m[1]));
    const pct = pcts.length ? pcts[pcts.length - 1] : 0;
    const [from, to] = steps.reconstruct;
    return { stage: `Building the 3D model (${pct}%)`, progress: from + (to - from) * (pct / 100) };
  }
  return { stage: 'Starting', progress: 0.02 };
}

/** Last lines of the pipeline log, for failed uploads. */
export async function logTail(id, lines = 12) {
  const text = await fs.readFile(path.join(uploadsDir, id, 'process.log'), 'utf8').catch(() => '');
  return text.trimEnd().split('\n').slice(-lines).join('\n');
}

/** Save the zip from the request body, unpack it and start the pipeline. */
export async function receiveUpload(id, kind, request) {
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

  // The app zips a folder named <id>: model.usdz + capture.json, or Images/ + capture.json.
  const unpacked = path.join(dir, 'files');
  try {
    await promisify(execFile)('ditto', ['-x', '-k', zip, unpacked]);
  } catch {
    return { status: 400, body: { error: 'Not a valid zip.' } };
  }
  const options = { ...DEFAULT_OPTIONS };
  const args = await pipelineArgs(id, kind, options);
  if (args.error) return { status: 400, body: { error: args.error } };
  const { input, capture, name } = args;

  // Lighting chosen in the app; applied to the manifest once the pipeline has written it.
  const lighting = cleanLighting(capture?.lighting);

  const status = {
    state: 'processing',
    kind,
    options,
    attempts: 1,
    name: name || null,
    lighting,
    receivedAt: new Date().toISOString(),
    bytes: (await fs.stat(zip)).size,
    device: capture?.device?.model ?? null,
    photos: capture?.shots ?? null,
    onDeviceSeconds: capture?.onDevice?.seconds ?? null,
    // Settings of the phone build being sent (BuildSettings in the app), to compare builds.
    phoneBuild: kind === 'model' ? capture?.builds?.findLast?.((b) => b.result === 'completed') ?? null : null,
  };
  await writeStatus(id, status);
  startPipeline(id, input, status);
  return { status: 202, body: { ok: true, id, state: 'processing' } };
}

async function findEntry(dir, name, test) {
  const entries = await fs.readdir(dir, { recursive: true, withFileTypes: true }).catch(() => []);
  const hit = entries.find((e) => test(e) && e.name === name && !e.parentPath.includes('__MACOSX'));
  return hit ? path.join(hit.parentPath, hit.name) : null;
}

// Retry options. Photo uploads run Apple's reconstruction, so detail and sensitivity apply; phone
// models only go through cleanup, so a retry just runs that again.
export const DETAILS = ['preview', 'reduced', 'medium', 'full', 'raw'];
const DEFAULT_OPTIONS = { detail: 'medium', sensitivity: 'normal' };

/** cli.js arguments for an upload's unpacked files (uploads/<id>/files). */
async function pipelineArgs(id, kind, options) {
  const unpacked = path.join(uploadsDir, id, 'files');
  let input;
  if (kind === 'photos') {
    const images = await findEntry(unpacked, 'Images', (e) => e.isDirectory());
    if (!images) return { error: 'The upload has no Images folder.' };
    input = ['--detail', options.detail, path.dirname(images)]; // the capture folder; cli.js reads Images/ + capture.json
    // "Hard product" mode: more feature points, photos taken in order. Rescued a black headset that
    // failed with CoreOC PhotogrammetrySession error 6 at normal sensitivity.
    if (options.sensitivity === 'high') input.push('--sensitivity', 'high', '--ordering', 'sequential');
  } else {
    const model = await findEntry(unpacked, 'model.usdz', (e) => e.isFile());
    if (!model) return { error: 'The upload has no model.usdz.' };
    input = ['--device-model', model];
  }
  const metaFile = await findEntry(unpacked, 'capture.json', (e) => e.isFile());
  const capture = metaFile ? JSON.parse(await fs.readFile(metaFile, 'utf8').catch(() => 'null')) : null;
  const name = typeof capture?.name === 'string' ? capture.name.trim().slice(0, 120) : '';
  if (name) input.push('--name', name);
  return { input, capture, name };
}

/** Run an upload's pipeline again with other settings (bench and app "Retry on Mac"). */
export async function retryUpload(id, requested = {}) {
  if (!validId(id)) return { status: 400, body: { error: 'Invalid id.' } };
  const current = await readStatus(id);
  if (!current) return { status: 404, body: { error: 'No upload with that id.' } };
  if (current.state === 'processing') return { status: 409, body: { error: 'Already processing this capture.' } };
  const options = {
    detail: DETAILS.includes(requested.detail) ? requested.detail : current.options?.detail ?? DEFAULT_OPTIONS.detail,
    sensitivity: requested.sensitivity === 'high' ? 'high' : 'normal',
  };
  const args = await pipelineArgs(id, current.kind, options);
  if (args.error) return { status: 400, body: { error: args.error } };
  const status = {
    ...current,
    state: 'processing',
    options,
    attempts: (current.attempts ?? 1) + 1,
    error: null,
    exitCode: null,
    finishedAt: null,
    startedAt: new Date().toISOString(),
  };
  await writeStatus(id, status);
  startPipeline(id, args.input, status);
  return { status: 202, body: { ok: true, id, state: 'processing', options } };
}

function startPipeline(id, input, status) {
  const out = path.join(sources.output, id);
  const log = createWriteStream(path.join(uploadsDir, id, 'process.log'));
  const child = spawn(process.execPath, ['src/cli.js', ...input, '--sku', id, '--out', out], {
    cwd: workerDir,
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  child.stdout.pipe(log, { end: false });
  child.stderr.pipe(log, { end: false });
  child.on('close', async (code) => {
    log.end();
    // cli.js exits 3 when the model was built but failed QC.
    const state = code === 0 ? 'done' : code === 3 ? 'qc-failed' : 'failed';
    if (state !== 'failed' && status.lighting) await setScanLighting('output', id, status.lighting).catch(() => {});
    // The reason cli.js printed ("Failed: Reconstruction failed: …"), for the bench and the app.
    const error = state === 'failed'
      ? (await logTail(id, 40)).match(/Failed: (.*)$/m)?.[1]?.trim() ?? `Exited with code ${code}`
      : null;
    await writeStatus(id, { ...status, state, error, exitCode: code, finishedAt: new Date().toISOString() });
  });
}

export const macName = () => os.hostname().replace(/\.local$/, '');

/** Forget an upload's record (the bench deletes it along with the scan it produced). */
export async function deleteUpload(id) {
  if (validId(id)) await fs.rm(path.join(uploadsDir, id), { recursive: true, force: true });
}
