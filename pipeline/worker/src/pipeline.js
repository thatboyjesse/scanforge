import fs from 'node:fs/promises';
import path from 'node:path';
import { evaluateQuality, inspectGlb } from './quality.js';
import { cleanup, makeMedia, optimize, reconstruct } from './steps.js';
import { prepareImages } from './video.js';

/**
 * Full scan pipeline. Give it a capture (`imagesDir` of photos and/or videos, or `videos`)
 * for server reconstruction, or `deviceModel` (a USDZ already built on the iPhone/iPad).
 * Videos are turned into sharp, evenly spaced frames first.
 *
 * Produces in `outDir`:
 *   model.usdz   - for iOS AR Quick Look
 *   model.glb    - optimised, for the web viewer and Android AR
 *   poster.webp  - first turntable frame
 *   spin.mp4     - 360° video for WhatsApp / Instagram (if ffmpeg is available)
 *   report.json  - capture stats, cleanup stats and quality result
 */
export async function processScan({
  imagesDir,
  videos = [],
  deviceModel,
  outDir,
  detail = 'medium',
  ordering,
  sensitivity = 'normal',
  previews = true,
  removeBase = false,
  expectedSizeM = null,
  log = console.log,
}) {
  const hasCapture = Boolean(imagesDir) || videos.length > 0;
  if (hasCapture === Boolean(deviceModel)) {
    throw new Error('Pass photos/videos (imagesDir or videos) or a deviceModel, not both');
  }
  await fs.mkdir(outDir, { recursive: true });
  const scratch = path.join(outDir, '.scratch');
  await fs.mkdir(scratch, { recursive: true });

  const usdz = path.join(outDir, 'model.usdz');
  // Cleaned in Blender but not compressed: kept as the editing/Blender download.
  const rawGlb = path.join(outDir, 'model-full.glb');
  const glb = path.join(outDir, 'model.glb');
  const framesDir = path.join(scratch, 'frames');
  const started = Date.now();

  let capture = null;
  let video = null;
  if (hasCapture) {
    const prepared = await prepareImages({ imagesDir, videos, workDir: scratch, log });
    video = prepared.video;
    log(`Reconstructing (detail: ${detail})`);
    // Apple's session won't overwrite an existing file (invalidOutput), and a re-run (a retry, or
    // photos sent after the phone's model) must not lose the old model if it fails. So build into
    // scratch and replace model.usdz only on success.
    const freshUsdz = path.join(scratch, 'model.usdz');
    await fs.rm(freshUsdz, { force: true });
    capture = await reconstruct(prepared.imagesDir, freshUsdz, {
      detail, ordering: ordering ?? prepared.ordering, sensitivity,
      onProgress: (pct) => { if (pct % 10 === 0) log(`  reconstruction ${pct}%`); },
    });
    await fs.rename(freshUsdz, usdz);
    capture.output = usdz;
    log(`  done in ${capture.seconds}s, ${capture.invalidSamples + capture.skippedSamples}/${capture.images} images rejected`);
  } else {
    log(`Using device-built model ${deviceModel}`);
    await fs.copyFile(deviceModel, usdz);
  }

  log('Cleaning up in Blender');
  const cleanupStats = await cleanup(usdz, rawGlb, {
    previewsDir: previews ? framesDir : undefined, removeBase, sizeM: expectedSizeM,
  });
  log(`  ${cleanupStats.trianglesIn} -> ${cleanupStats.trianglesOut} triangles, ${cleanupStats.islandsRemoved} debris pieces removed`);
  if (cleanupStats.scaleFactor != null) {
    log(`  rescaled x${cleanupStats.scaleFactor} to match the real size`);
  }
  if (cleanupStats.supportRemovedMeters != null) {
    log(`  cut ${cleanupStats.supportRemovedMeters} m of floor/turntable from the base; check the model is whole`);
  }

  log('Optimising GLB');
  const bytes = await optimize(rawGlb, glb);
  log(`  ${(bytes / 1024 / 1024).toFixed(2)} MB`);

  const media = previews ? await makeMedia(framesDir, outDir) : {};

  const facts = await inspectGlb(glb);
  const quality = evaluateQuality(facts, capture, { cleanup: cleanupStats, expectedSizeM });
  log(quality.pass ? 'Quality check passed' : `Quality check FAILED: ${quality.failed.join(', ')}`);

  const report = {
    source: hasCapture ? 'server' : 'device',
    seconds: Math.round((Date.now() - started) / 1000),
    video,
    capture,
    cleanup: cleanupStats,
    model: facts,
    quality,
    files: {
      usdz: 'model.usdz',
      glb: 'model.glb',
      ...(media.poster && { poster: 'poster.webp' }),
      ...(media.video && { video: 'spin.mp4' }),
    },
    // Local downloads, not published to the public models bucket (too heavy for shoppers).
    downloads: { full: 'model-full.glb' },
  };
  await fs.writeFile(path.join(outDir, 'report.json'), JSON.stringify(report, null, 2));
  await fs.rm(scratch, { recursive: true, force: true });
  return report;
}
