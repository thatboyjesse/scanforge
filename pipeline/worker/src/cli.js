#!/usr/bin/env node
// Process one scan locally (studio use, no Supabase needed).
//
//   npm run process -- <photosFolder> --sku SHOE-001
//   npm run process -- ~/Downloads/Capture-2026-11-19-143000.zip --sku SHOE-001   (from the iOS app)
//   npm run process -- --video shoe.mov --sku SHOE-001
//   npm run process -- --video top.mov --video bottom.mov --sku SHOE-001   (second pass flipped over)
//   npm run process -- --device-model scan.usdz --sku SHOE-001
//   options: --detail preview|reduced|medium|full|raw  --ordering sequential|unordered
//            --sensitivity high  --frames 70  --out <folder>  --no-previews
//            --remove-base   (experimental: cut away a floor/turntable scanned with the product)
//            --size-cm 15    (real longest side; the model is rescaled to match)
//            --name "Gold controller"   (product name in the manifest; default: the app capture's name, else the SKU)
import fs from 'node:fs/promises';
import path from 'node:path';
import { parseArgs } from 'node:util';
import { config } from './config.js';
import { resolveCapture } from './capture.js';
import { buildManifest } from './manifest.js';
import { processScan } from './pipeline.js';

const { values, positionals } = parseArgs({
  allowPositionals: true,
  options: {
    sku: { type: 'string' },
    video: { type: 'string', multiple: true, default: [] },
    'device-model': { type: 'string' },
    frames: { type: 'string' },
    detail: { type: 'string', default: 'medium' },
    ordering: { type: 'string' },
    sensitivity: { type: 'string', default: 'normal' },
    out: { type: 'string' },
    'no-previews': { type: 'boolean', default: false },
    'remove-base': { type: 'boolean', default: false },
    'size-cm': { type: 'string' },
    name: { type: 'string' },
  },
});

const input = positionals[0];
const videos = values.video.map((v) => path.resolve(v));
const deviceModel = values['device-model'];
if (!input && !videos.length && !deviceModel) {
  console.error('Usage: npm run process -- <photosFolder | appCapture.zip> --sku <SKU>');
  console.error('       npm run process -- --video <file.mov> [--video <file2.mov>] --sku <SKU>');
  console.error('       npm run process -- --device-model <file.usdz> --sku <SKU>');
  process.exit(1);
}
if (values.frames) config.video.targetFrames = Number(values.frames);

const capture = input ? await resolveCapture(path.resolve(input)) : null;
const imagesDir = capture?.imagesDir;
if (capture?.metadata) {
  const { device, shots, passes } = capture.metadata;
  console.log(`iOS app capture: ${shots} photos, ${passes} pass(es), ${device?.model} iOS ${device?.osVersion}, LiDAR ${device?.hasLiDAR}`);
  if (capture.metadata.interrupted) console.warn('  warning: the app was closed while saving this capture; some photos may be missing');
}

const source = input ?? videos[0] ?? deviceModel;
const sku = values.sku ?? path.basename(source, path.extname(source));
const outDir = path.resolve(values.out ?? path.join('output', sku));

try {
  const report = await processScan({
    imagesDir: imagesDir && path.resolve(imagesDir),
    videos,
    deviceModel: deviceModel && path.resolve(deviceModel),
    outDir,
    detail: values.detail,
    ordering: values.ordering,
    sensitivity: values.sensitivity,
    previews: !values['no-previews'],
    removeBase: values['remove-base'],
    expectedSizeM: values['size-cm'] ? Number(values['size-cm']) / 100 : null,
  });
  // Re-running a product keeps what was set on the bench since (name, lighting).
  const previous = await fs.readFile(path.join(outDir, 'manifest.json'), 'utf8').then(JSON.parse, () => null);
  const name = values.name?.trim() || capture?.metadata?.name?.trim() || previous?.name || sku;
  const manifest = buildManifest({ sku, id: sku, product_name: name }, report.files, report);
  if (previous?.lighting) manifest.lighting = previous.lighting;
  await fs.writeFile(path.join(outDir, 'manifest.json'), JSON.stringify(manifest, null, 2));
  console.log(`\nOutput: ${outDir}`);
  process.exit(report.quality.pass ? 0 : 3);
} catch (err) {
  console.error(`\nFailed: ${err.message}`);
  process.exit(1);
}
