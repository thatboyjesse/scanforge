import fs from 'node:fs/promises';
import { NodeIO, getBounds } from '@gltf-transform/core';
import { ALL_EXTENSIONS } from '@gltf-transform/extensions';
import { MeshoptDecoder } from 'meshoptimizer';
import { config } from './config.js';

const TRIANGLES = 4;

/** Read basic facts from a GLB: triangle count, textures, size in metres, file size. */
export async function inspectGlb(glbPath) {
  await MeshoptDecoder.ready;
  const io = new NodeIO()
    .registerExtensions(ALL_EXTENSIONS)
    .registerDependencies({ 'meshopt.decoder': MeshoptDecoder });
  const doc = await io.read(glbPath);
  const root = doc.getRoot();

  let triangles = 0;
  for (const mesh of root.listMeshes()) {
    for (const prim of mesh.listPrimitives()) {
      if (prim.getMode() !== TRIANGLES) continue;
      const count = prim.getIndices()?.getCount() ?? prim.getAttribute('POSITION')?.getCount() ?? 0;
      triangles += Math.floor(count / 3);
    }
  }

  const hasBaseColorTexture = root.listMaterials().some((m) => m.getBaseColorTexture());
  const scene = root.getDefaultScene() ?? root.listScenes()[0];
  const { min, max } = getBounds(scene);
  const size = max.map((v, i) => v - min[i]);
  const bytes = (await fs.stat(glbPath)).size;

  return { triangles, hasBaseColorTexture, sizeMeters: size, bytes };
}

/**
 * Decide whether a model is good enough to deliver.
 * `facts` comes from inspectGlb; `capture` (optional) is scanforge's `complete` event.
 */
export function evaluateQuality(facts, capture = null, limits = config.quality) {
  const checks = [];
  const add = (name, pass, value, limit) => checks.push({ name, pass, value, limit });

  add('enoughTriangles', facts.triangles >= limits.minTriangles, facts.triangles, `>= ${limits.minTriangles}`);
  add('hasTexture', facts.hasBaseColorTexture, facts.hasBaseColorTexture, true);
  add('fileSize', facts.bytes <= limits.maxBytes, facts.bytes, `<= ${limits.maxBytes}`);

  const smallest = Math.min(...facts.sizeMeters);
  const largest = Math.max(...facts.sizeMeters);
  add('notTooSmall', smallest >= limits.minSizeMeters, smallest, `>= ${limits.minSizeMeters} m`);
  add('notTooLarge', largest <= limits.maxSizeMeters, largest, `<= ${limits.maxSizeMeters} m`);

  if (capture) {
    const rejected = (capture.invalidSamples ?? 0) + (capture.skippedSamples ?? 0);
    const ratio = capture.images ? rejected / capture.images : 1;
    add('enoughImages', capture.images >= limits.minImages, capture.images, `>= ${limits.minImages}`);
    add('imagesUsable', ratio <= limits.maxRejectedImageRatio, Number(ratio.toFixed(3)), `<= ${limits.maxRejectedImageRatio}`);
  }

  const passed = checks.filter((c) => c.pass).length;
  return {
    pass: checks.every((c) => c.pass),
    score: Number((passed / checks.length).toFixed(2)),
    failed: checks.filter((c) => !c.pass).map((c) => c.name),
    checks,
  };
}
