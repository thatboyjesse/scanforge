import fs from 'node:fs/promises';
import path from 'node:path';
import { NodeIO } from '@gltf-transform/core';
import { ALL_EXTENSIONS } from '@gltf-transform/extensions';
import { dedup, meshopt, prune, textureCompress, weld } from '@gltf-transform/functions';
import { MeshoptDecoder, MeshoptEncoder } from 'meshoptimizer';
import sharp from 'sharp';
import { config } from './config.js';
import { run, tryJson } from './run.js';

/** Photos -> USDZ via Apple Object Capture. Returns scanforge's `complete` event. */
export async function reconstruct(imagesDir, usdzPath, { detail = 'medium', ordering = 'unordered', sensitivity = 'normal', onProgress } = {}) {
  let result = null;
  let lastError = null;
  let lastPercent = -1;

  await run(config.tools.scanforge, [
    imagesDir, usdzPath, '--detail', detail, '--ordering', ordering, '--sensitivity', sensitivity, '--json',
  ], {
    onLine(line) {
      const msg = tryJson(line);
      if (!msg) return;
      if (msg.event === 'progress') {
        const pct = Math.floor(msg.fraction * 100);
        if (pct !== lastPercent) { lastPercent = pct; onProgress?.(pct); }
      } else if (msg.event === 'complete') {
        result = msg;
      } else if (msg.event === 'error') {
        lastError = msg.message;
      }
    },
  }).catch((err) => { throw new Error(lastError ?? err.message); });

  if (!result?.ok) throw new Error(lastError ?? 'Reconstruction did not complete');
  return result;
}

/** Raw model -> cleaned GLB (+ turntable frames). Returns Blender stats. */
export async function cleanup(inputModel, glbPath, { previewsDir, removeBase = false, sizeM = null } = {}) {
  const statsPath = `${glbPath}.stats.json`;
  const args = [
    '--background', '--factory-startup', '--python', config.tools.cleanupScript, '--',
    '--input', inputModel,
    '--output', glbPath,
    '--target-tris', String(config.output.targetTriangles),
    '--stats', statsPath,
  ];
  if (removeBase) args.push('--remove-base');
  if (sizeM) args.push('--size', String(sizeM));
  if (previewsDir) {
    args.push('--previews', previewsDir,
      '--frames', String(config.output.turntableFrames),
      '--resolution', String(config.output.previewResolution));
  }
  await run(config.tools.blender, args);
  const stats = JSON.parse(await fs.readFile(statsPath, 'utf8'));
  await fs.rm(statsPath, { force: true });
  return stats;
}

/** Shrink a GLB for mobile: dedupe, weld, WebP textures, Meshopt geometry. */
export async function optimize(inputGlb, outputGlb, { textureSize = config.output.textureSize } = {}) {
  await Promise.all([MeshoptEncoder.ready, MeshoptDecoder.ready]);
  const io = new NodeIO()
    .registerExtensions(ALL_EXTENSIONS)
    .registerDependencies({ 'meshopt.encoder': MeshoptEncoder, 'meshopt.decoder': MeshoptDecoder });

  const doc = await io.read(inputGlb);
  await doc.transform(
    dedup(),
    prune(),
    weld(),
    textureCompress({ encoder: sharp, targetFormat: 'webp', resize: [textureSize, textureSize], quality: 85 }),
    meshopt({ encoder: MeshoptEncoder, level: 'medium' }),
  );
  await io.write(outputGlb, doc);
  return (await fs.stat(outputGlb)).size;
}

/**
 * Editing copy of a web GLB for Blender and other tools: Meshopt geometry unpacked and WebP
 * textures turned into PNG (same resolution), so any glTF importer opens it. For scans made before
 * the pipeline kept model-full.glb; texture detail is whatever the web GLB kept.
 */
export async function decompress(inputGlb, outputGlb) {
  await MeshoptDecoder.ready;
  const io = new NodeIO().registerExtensions(ALL_EXTENSIONS).registerDependencies({ 'meshopt.decoder': MeshoptDecoder });
  const doc = await io.read(inputGlb);
  await doc.transform(textureCompress({ encoder: sharp, targetFormat: 'png' }));
  for (const ext of doc.getRoot().listExtensionsUsed()) {
    if (['EXT_meshopt_compression', 'EXT_texture_webp', 'KHR_mesh_quantization'].includes(ext.extensionName)) ext.dispose();
  }
  await io.write(outputGlb, doc);
  return (await fs.stat(outputGlb)).size;
}

/** Turntable PNG frames -> poster.webp + spin.mp4 (white background, for WhatsApp/Instagram). */
export async function makeMedia(framesDir, outDir) {
  const frames = (await fs.readdir(framesDir)).filter((f) => f.endsWith('.png')).sort();
  if (!frames.length) return {};

  const poster = path.join(outDir, 'poster.webp');
  await sharp(path.join(framesDir, frames[0])).webp({ quality: 85 }).toFile(poster);

  const video = path.join(outDir, 'spin.mp4');
  const size = (await sharp(path.join(framesDir, frames[0])).metadata()).width;
  try {
    await run(config.tools.ffmpeg, [
      '-y', '-framerate', '12', '-i', path.join(framesDir, 'frame_%03d.png'),
      '-filter_complex', `color=white:s=${size}x${size}[bg];[bg][0:v]overlay=shortest=1,format=yuv420p`,
      '-c:v', 'libx264', '-movflags', '+faststart', video,
    ]);
  } catch (err) {
    console.warn(`Skipping spin video: ${err.message.split('\n')[0]}`);
    return { poster };
  }
  return { poster, video };
}
