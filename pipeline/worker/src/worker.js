#!/usr/bin/env node
// Queue worker: claims scan jobs from Supabase, runs the pipeline, publishes the results.
// Run one per Mac:  npm run worker
import fs from 'node:fs/promises';
import path from 'node:path';
import { createClient } from '@supabase/supabase-js';
import { config } from './config.js';
import { processScan } from './pipeline.js';
import { buildManifest } from './manifest.js';
import { shouldEscalate } from './routing.js';

const { url, serviceKey, capturesBucket, modelsBucket } = config.supabase;
if (!url || !serviceKey) {
  console.error('Set SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY (see .env.example).');
  process.exit(1);
}
const db = createClient(url, serviceKey, { auth: { persistSession: false } });

// Reconstruction detail per pricing tier.
const DETAIL_BY_TIER = { self_serve: 'medium', standard: 'medium', premium: 'full' };
const CONTENT_TYPES = {
  '.glb': 'model/gltf-binary',
  '.usdz': 'model/vnd.usdz+zip',
  '.webp': 'image/webp',
  '.mp4': 'video/mp4',
  '.json': 'application/json',
};

let stopping = false;
process.on('SIGINT', () => { stopping = true; console.log('Finishing current job, then exiting…'); });
process.on('SIGTERM', () => { stopping = true; });

async function claim() {
  const { data, error } = await db.rpc('claim_next_scan_job', { p_worker: config.worker.id });
  if (error) throw error;
  return data?.[0] ?? null;
}

async function update(id, fields) {
  const { error } = await db.from('scan_jobs').update(fields).eq('id', id);
  if (error) throw error;
}

/** Download every file under a storage prefix into a local folder. Returns file count. */
async function downloadPrefix(prefix, destDir) {
  await fs.mkdir(destDir, { recursive: true });
  const bucket = db.storage.from(capturesBucket);
  let count = 0;
  for (let offset = 0; ; offset += 1000) {
    const { data, error } = await bucket.list(prefix, { limit: 1000, offset });
    if (error) throw error;
    for (const item of data.filter((f) => f.id)) { // folders have no id
      const { data: blob, error: dlError } = await bucket.download(`${prefix}/${item.name}`);
      if (dlError) throw dlError;
      await fs.writeFile(path.join(destDir, item.name), Buffer.from(await blob.arrayBuffer()));
      count++;
    }
    if (data.length < 1000) return count;
  }
}

async function publish(job, outDir, files, report) {
  const bucket = db.storage.from(modelsBucket);
  const outputs = {};
  for (const [kind, name] of Object.entries(files)) {
    const key = `${job.org_id}/${job.id}/${name}`;
    const body = await fs.readFile(path.join(outDir, name));
    const contentType = CONTENT_TYPES[path.extname(name)] ?? 'application/octet-stream';
    const { error } = await bucket.upload(key, body, { contentType, upsert: true });
    if (error) throw error;
    outputs[kind] = bucket.getPublicUrl(key).data.publicUrl;
  }

  // Public manifest the viewer page loads: viewer/?m=<org_id>/<job_id>
  const manifest = buildManifest(job, files, report);
  const manifestKey = `${job.org_id}/${job.id}/manifest.json`;
  const { error } = await bucket.upload(manifestKey, JSON.stringify(manifest), {
    contentType: 'application/json', upsert: true, cacheControl: '60',
  });
  if (error) throw error;
  outputs.manifest = bucket.getPublicUrl(manifestKey).data.publicUrl;
  return outputs;
}

async function handle(job) {
  const jobDir = path.join(config.worker.workDir, job.id);
  const outDir = path.join(jobDir, 'out');
  const base = `${job.org_id}/${job.id}`;
  const log = (msg) => console.log(`[${job.sku}] ${msg}`);

  try {
    let report;
    if (job.route === 'device' && job.device_model_uploaded) {
      const deviceDir = path.join(jobDir, 'device');
      await downloadPrefix(`${base}/device`, deviceDir);
      report = await processScan({ deviceModel: path.join(deviceDir, 'model.usdz'), outDir, log });

      if (shouldEscalate({ route: job.route, qualityPassed: report.quality.pass, photosAvailable: job.photos_uploaded })) {
        log('Device model failed quality check; re-queuing for server reconstruction');
        await update(job.id, {
          route: 'server',
          route_reasons: [...job.route_reasons, `escalated: ${report.quality.failed.join(', ')}`],
          status: 'queued',
          attempts: 0,
          claimed_by: null,
          claimed_at: null,
        });
        return;
      }
    } else {
      if (!job.photos_uploaded) throw new Error('No photos uploaded for server reconstruction');
      const photosDir = path.join(jobDir, 'photos');
      const n = await downloadPrefix(`${base}/photos`, photosDir);
      log(`Downloaded ${n} photos`);
      report = await processScan({
        imagesDir: photosDir,
        outDir,
        detail: DETAIL_BY_TIER[job.tier] ?? 'medium',
        log,
      });
    }

    const outputs = await publish(job, outDir, report.files, report);
    await update(job.id, {
      status: report.quality.pass ? 'ready' : 'needs_review',
      quality: report.quality,
      report,
      outputs,
      error: null,
    });
    log(report.quality.pass ? 'Published' : 'Published for review (quality check failed)');
  } catch (err) {
    log(`Error: ${err.message}`);
    // Retry up to 3 attempts (claim_next_scan_job skips jobs with attempts >= 3).
    await update(job.id, {
      status: job.attempts >= 3 ? 'failed' : 'queued',
      error: err.message.slice(0, 4000),
      claimed_by: null,
      claimed_at: null,
    }).catch((e) => console.error(`Could not record failure: ${e.message}`));
  } finally {
    await fs.rm(jobDir, { recursive: true, force: true });
  }
}

console.log(`Worker ${config.worker.id} polling every ${config.worker.pollSeconds}s`);
while (!stopping) {
  let job = null;
  try {
    job = await claim();
  } catch (err) {
    console.error(`Claim failed: ${err.message}`);
  }
  if (job) await handle(job);
  else await new Promise((r) => setTimeout(r, config.worker.pollSeconds * 1000));
}
